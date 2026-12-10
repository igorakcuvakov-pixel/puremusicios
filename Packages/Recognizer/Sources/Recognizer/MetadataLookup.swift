import Foundation
import Core

/// Ответ целиком на запрос (URLSession в приложении, подделка в тестах).
public typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

public enum LookupError: Error, Equatable, Sendable {
    case http(Int)
    case malformed
    case refused
    case timeout
}

/// Итог поиска кандидатов: от всех, кто ответил, и причины тех, кто нет.
public struct Lookup: Sendable, Equatable {
    public var candidates: [MetaCandidate]
    /// «нет сети», «слишком долго», «HTTP 503» — по-русски, для заметки в шторке.
    public var failures: [CoverSource: String]

    public init(candidates: [MetaCandidate], failures: [CoverSource: String]) {
        self.candidates = candidates
        self.failures = failures
    }

    /// Все сервисы упали — «Не нашлось: нет сети» (а не «ничего не найдено»). Хоть один ответил — nil.
    public var failureNote: String? { MetadataLookup.failureNote(failures) }
}

/// Итог поиска вариантов обложки для шторки «Обложка».
public struct CoverLookup: Sendable, Equatable {
    public var options: [CoverOption]
    public var failures: [CoverSource: String]

    public init(options: [CoverOption], failures: [CoverSource: String]) {
        self.options = options
        self.failures = failures
    }

    public var failureNote: String? { MetadataLookup.failureNote(failures) }
}

/// Открытые каталоги без ключей (§3.6 спеки): iTunes Search, MusicBrainz (+ Cover Art Archive), Deezer.
/// Discogs не подключён: его поиск без токена отвечает 401. Запросы без cookie, User-Agent общий — «Plastinka».
public struct MetadataLookup: Sendable {
    public static let userAgent = "Plastinka"
    /// MusicBrainz отвечает 503 на голое «Plastinka»: его правила требуют вид «приложение/версия».
    /// Версия постоянная, без сведений об устройстве — заголовок остаётся общим.
    public static let musicBrainzUserAgent = "Plastinka/1.0"
    /// Порядок — он же порядок причин в заметке и вариантов при равном сходстве.
    public static let services: [CoverSource] = [.itunes, .musicbrainz, .deezer]
    public static let urlSession: Transport = { try await URLSession.shared.data(for: $0) }
    /// Общий на всё приложение: MusicBrainz просит не чаще 1 запроса в секунду.
    public static let musicBrainzLimiter = RateLimiter()
    static let maxOptions = 12

    let transport: Transport
    let limiter: RateLimiter
    let deadline: Duration

    public init(transport: @escaping Transport = MetadataLookup.urlSession,
                limiter: RateLimiter = MetadataLookup.musicBrainzLimiter, deadline: Duration = .seconds(6)) {
        self.transport = transport
        self.limiter = limiter
        self.deadline = deadline
    }

    // MARK: - Кандидаты метаданных

    /// Три каталога параллельно, у каждого свой срок; упавший не обнуляет остальных.
    public func candidates(title: String, artist: String?, seconds: Int?) async -> Lookup {
        let (found, failures) = await gather([
            (.itunes, { @Sendable in try await self.itunesSongs(title: title, artist: artist) }),
            (.musicbrainz, { @Sendable in try await self.musicBrainzRecordings(title: title, artist: artist) }),
            (.deezer, { @Sendable in try await self.deezerTracks(title: title, artist: artist) }),
        ])
        return Lookup(candidates: found, failures: failures)
    }

    func itunesSongs(title: String, artist: String?) async throws -> [MetaCandidate] {
        let term = [artist, title].compactMap { $0 }.joined(separator: " ")
        let url = Self.url("https://itunes.apple.com/search",
                           [("term", term), ("entity", "song"), ("country", "US"), ("limit", "10")])
        return try Self.parseITunesSongs(await within { try await self.get(url) })
    }

    func musicBrainzRecordings(title: String, artist: String?) async throws -> [MetaCandidate] {
        var query = "recording:\(Self.phrase(title))"
        if let artist { query += " AND artist:\(Self.phrase(artist))" }
        let url = Self.url("https://musicbrainz.org/ws/2/recording", [("query", query), ("fmt", "json"), ("limit", "5")])
        return try Self.parseMusicBrainzRecordings(await musicBrainz(url))
    }

    /// Запрос к MusicBrainz через общий лимит. 503 у него — «занят, сбавь темп»: один повтор через тот же лимит.
    func musicBrainz(_ url: URL) async throws -> Data {
        try await limiter.wait()
        do {
            return try await within { try await self.get(url) }
        } catch LookupError.http(503) {
            try await limiter.wait()
            return try await within { try await self.get(url) }
        }
    }

    func deezerTracks(title: String, artist: String?) async throws -> [MetaCandidate] {
        var q = "track:\(Self.quoted(title))"
        if let artist { q = "artist:\(Self.quoted(artist)) " + q }
        let url = Self.url("https://api.deezer.com/search", [("q", q), ("limit", "10")])
        return try Self.parseDeezerTracks(await within { try await self.get(url) })
    }

    // MARK: - Варианты обложки

    /// Есть альбом — ищем альбом; нет — обложки альбомов, где эта песня. По убыванию сходства, без повторов.
    public func coverOptions(artist: String?, album: String?, title: String?) async -> CoverLookup {
        var hits: [AlbumHit] = []
        var failures: [CoverSource: String] = [:]
        let wanted: String
        if let album {
            wanted = album
            (hits, failures) = await gather([
                (.itunes, { @Sendable in try await self.itunesAlbums(album: album, artist: artist) }),
                (.musicbrainz, { @Sendable in try await self.musicBrainzGroups(album: album, artist: artist) }),
                (.deezer, { @Sendable in try await self.deezerAlbums(album: album, artist: artist) }),
            ])
        } else if let title {
            wanted = title
            let found = await candidates(title: title, artist: artist, seconds: nil)
            failures = found.failures
            hits = found.candidates.compactMap { c in
                guard let full = c.coverURL else { return nil }
                return AlbumHit(source: c.source, album: c.album ?? c.title, artist: c.artist,
                                previewURL: c.coverPreviewURL ?? full, fullURL: full)
            }
        } else {
            return CoverLookup(options: [], failures: [:])
        }
        hits = await withoutMissingCoverArt(hits)
        let ranked = hits.enumerated().sorted { a, b in
            let (l, r) = (a.element.similarity(album: wanted, artist: artist), b.element.similarity(album: wanted, artist: artist))
            return abs(l - r) > 1e-9 ? l > r : a.offset < b.offset
        }.map(\.element)
        var seen = Set<URL>()
        let options = ranked.filter { seen.insert($0.fullURL).inserted }.prefix(Self.maxOptions).map(\.option)
        return CoverLookup(options: Array(options), failures: failures)
    }

    func itunesAlbums(album: String, artist: String?) async throws -> [AlbumHit] {
        let term = [artist, album].compactMap { $0 }.joined(separator: " ")
        let url = Self.url("https://itunes.apple.com/search",
                           [("term", term), ("entity", "album"), ("country", "US"), ("limit", "5")])
        return try Self.parseITunesAlbums(await within { try await self.get(url) })
    }

    func musicBrainzGroups(album: String, artist: String?) async throws -> [AlbumHit] {
        var query = "releasegroup:\(Self.phrase(album))"
        if let artist { query += " AND artist:\(Self.phrase(artist))" }
        let url = Self.url("https://musicbrainz.org/ws/2/release-group", [("query", query), ("fmt", "json"), ("limit", "3")])
        return try Self.parseMusicBrainzGroups(await musicBrainz(url))
    }

    func deezerAlbums(album: String, artist: String?) async throws -> [AlbumHit] {
        var q = "album:\(Self.quoted(album))"
        if let artist { q = "artist:\(Self.quoted(artist)) " + q }
        let url = Self.url("https://api.deezer.com/search/album", [("q", q), ("limit", "5")])
        return try Self.parseDeezerAlbums(await within { try await self.get(url) })
    }

    /// У Cover Art Archive обложки бывает нет (404) — такой вариант не показываем. Это не сбой сервиса.
    func withoutMissingCoverArt(_ hits: [AlbumHit]) async -> [AlbumHit] {
        let checked = await withTaskGroup(of: (Int, Bool).self) { group in
            for (i, hit) in hits.enumerated() where hit.source == .musicbrainz {
                group.addTask {
                    let exists = (try? await self.within { try await self.get(hit.previewURL, method: "HEAD") }) != nil
                    return (i, exists)
                }
            }
            var result: [Int: Bool] = [:]
            for await (i, exists) in group { result[i] = exists }
            return result
        }
        return hits.enumerated().filter { checked[$0.offset] ?? true }.map(\.element)
    }

    // MARK: - Картинка

    /// Обложка по ссылке (кандидат, вариант шторки, картинка из веб-поиска): без cookie, общий User-Agent,
    /// срок 20 с. Не 2xx — `LookupError.http`.
    public func image(_ url: URL) async throws -> Data {
        var request = Self.request(url, json: false)
        request.timeoutInterval = 20
        let (data, response) = try await transport(request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(status) else { throw LookupError.http(status) }
        return data
    }

    // MARK: - Сеть

    static func request(_ url: URL, method: String = "GET", json: Bool = true) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: 6)
        request.httpMethod = method
        request.httpShouldHandleCookies = false
        let agent = url.host() == "musicbrainz.org" ? musicBrainzUserAgent : userAgent
        request.setValue(agent, forHTTPHeaderField: "User-Agent")
        if json { request.setValue("application/json", forHTTPHeaderField: "Accept") }
        return request
    }

    func get(_ url: URL, method: String = "GET") async throws -> Data {
        let (data, response) = try await transport(Self.request(url, method: method))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(status) else { throw LookupError.http(status) }
        return data
    }

    /// Срок на запрос: кто первый — ответ или таймер. Проигравший отменяется.
    func within<T: Sendable>(_ operation: @escaping @Sendable () async throws -> T) async throws -> T {
        let deadline = self.deadline
        return try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(for: deadline)
                throw LookupError.timeout
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw LookupError.timeout }
            return first
        }
    }

    /// Параллельно по сервисам; результаты в порядке `services`, сбои — причинами по-русски.
    func gather<T: Sendable>(_ jobs: [(CoverSource, @Sendable () async throws -> [T])]) async -> ([T], [CoverSource: String]) {
        let results = await withTaskGroup(of: (CoverSource, Result<[T], Error>).self) { group in
            for (source, job) in jobs {
                group.addTask {
                    do { return (source, .success(try await job())) } catch { return (source, .failure(error)) }
                }
            }
            var all: [CoverSource: Result<[T], Error>] = [:]
            for await (source, result) in group { all[source] = result }
            return all
        }
        var found: [T] = []
        var failures: [CoverSource: String] = [:]
        for source in Self.services where results[source] != nil {
            switch results[source]! {
            case .success(let items): found += items
            case .failure(let error): failures[source] = Self.describe(error)
            }
        }
        return (found, failures)
    }

    /// Причина сбоя запроса по-русски: «нет сети», «слишком долго», «HTTP 503».
    public static func describe(_ error: Error) -> String {
        switch error {
        case LookupError.timeout: return "слишком долго"
        case LookupError.http(let code): return "HTTP \(code)"
        case LookupError.malformed: return "непонятный ответ"
        case LookupError.refused: return "сервис отказал"
        case is CancellationError: return "отменено"
        case let error as URLError:
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost,
                 .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff, .callIsActive:
                return "нет сети"
            case .timedOut: return "слишком долго"
            case .cancelled: return "отменено"
            default: return "сбой сети"
            }
        default: return "сбой"
        }
    }

    static func failureNote(_ failures: [CoverSource: String]) -> String? {
        guard failures.count >= services.count else { return nil }
        var reasons: [String] = []
        for source in services {
            if let reason = failures[source], !reasons.contains(reason) { reasons.append(reason) }
        }
        if reasons == ["нет сети"] { return "Не нашлось: нет сети" }
        return "Не нашлось: сервисы не ответили (\(reasons.joined(separator: ", ")))"
    }

    /// «+» в значении — буквальный плюс (iTunes читает «+» как пробел).
    static func url(_ base: String, _ items: [(String, String)]) -> URL {
        var components = URLComponents(string: base)!
        components.queryItems = items.map { URLQueryItem(name: $0.0, value: $0.1) }
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url!
    }

    /// Фраза Lucene для MusicBrainz: кавычки и обратная косая экранируются.
    static func phrase(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// Фраза Deezer: экранирования нет, кавычки внутри убираем.
    static func quoted(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\"", with: " ") + "\""
    }
}

/// Найденный альбом с обложкой (внутреннее: из него делается CoverOption).
struct AlbumHit: Sendable {
    var source: CoverSource
    var album: String
    var artist: String
    var previewURL: URL
    var fullURL: URL

    var option: CoverOption {
        CoverOption(source: source, previewURL: previewURL, fullURL: fullURL, caption: "\(album) · \(artist)")
    }

    func similarity(album wanted: String, artist wantedArtist: String?) -> Double {
        Matcher.similarity(album, wanted) + (wantedArtist.map { Matcher.similarity(artist, $0) } ?? 0)
    }
}

// MARK: - Разбор ответов

extension MetadataLookup {
    static func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) } catch { throw LookupError.malformed }
    }

    static func seconds(milliseconds: Int?) -> Int? { milliseconds.map { ($0 + 500) / 1_000 } }

    static func year(_ date: String?) -> Int? {
        guard let date, date.count >= 4 else { return nil }
        return Int(date.prefix(4))
    }

    /// «Альбом - Single» / «- EP» у iTunes — служебная приписка, не часть названия.
    static func cleanAlbum(_ title: String?) -> String? {
        guard var title else { return nil }
        for suffix in [" - Single", " - EP"] where title.hasSuffix(suffix) { title.removeLast(suffix.count) }
        return title.isEmpty ? nil : title
    }

    /// artworkUrl100 «…/100x100bb.jpg» → нужный размер.
    static func artwork(_ raw: String?, size: Int) -> URL? {
        guard let raw else { return nil }
        return URL(string: raw.replacingOccurrences(of: "100x100bb", with: "\(size)x\(size)bb"))
    }

    static func coverArt(group: String, size: Int) -> URL? {
        URL(string: "https://coverartarchive.org/release-group/\(group)/front-\(size)")
    }

    struct ITunes: Decodable {
        var results: [Item]?
        struct Item: Decodable {
            var wrapperType: String?
            var kind: String?
            var trackName: String?
            var artistName: String?
            var collectionName: String?
            var releaseDate: String?
            var trackTimeMillis: Int?
            var artworkUrl100: String?
        }
    }

    static func parseITunesSongs(_ data: Data) throws -> [MetaCandidate] {
        try decode(ITunes.self, data).results.orEmpty.compactMap { r in
            guard r.wrapperType == "track", r.kind == "song", let title = r.trackName, let artist = r.artistName else {
                return nil
            }
            return MetaCandidate(source: .itunes, title: title, artist: artist, album: cleanAlbum(r.collectionName),
                                 year: year(r.releaseDate), durationSeconds: seconds(milliseconds: r.trackTimeMillis),
                                 coverURL: artwork(r.artworkUrl100, size: 3_000),
                                 coverPreviewURL: artwork(r.artworkUrl100, size: 300))
        }
    }

    static func parseITunesAlbums(_ data: Data) throws -> [AlbumHit] {
        try decode(ITunes.self, data).results.orEmpty.compactMap { r in
            guard r.wrapperType == "collection", let album = cleanAlbum(r.collectionName), let artist = r.artistName,
                  let preview = artwork(r.artworkUrl100, size: 300), let full = artwork(r.artworkUrl100, size: 3_000) else {
                return nil
            }
            return AlbumHit(source: .itunes, album: album, artist: artist, previewURL: preview, fullURL: full)
        }
    }

    struct MusicBrainz: Decodable {
        var recordings: [Recording]?
        var releaseGroups: [Group]?

        enum CodingKeys: String, CodingKey {
            case recordings
            case releaseGroups = "release-groups"
        }

        struct Credit: Decodable {
            var name: String?
            var joinphrase: String?
        }

        struct Recording: Decodable {
            var title: String?
            var length: Int?
            var artistCredit: [Credit]?
            var firstReleaseDate: String?
            var releases: [Release]?

            enum CodingKeys: String, CodingKey {
                case title, length, releases
                case artistCredit = "artist-credit"
                case firstReleaseDate = "first-release-date"
            }
        }

        struct Release: Decodable {
            var title: String?
            var status: String?
            var date: String?
            var releaseGroup: Group?

            enum CodingKeys: String, CodingKey {
                case title, status, date
                case releaseGroup = "release-group"
            }
        }

        struct Group: Decodable {
            var id: String?
            var title: String?
            var primaryType: String?
            var secondaryTypes: [String]?
            var artistCredit: [Credit]?

            enum CodingKeys: String, CodingKey {
                case id, title
                case primaryType = "primary-type"
                case secondaryTypes = "secondary-types"
                case artistCredit = "artist-credit"
            }
        }

        static func artist(_ credits: [Credit]?) -> String? {
            let text = credits.orEmpty.map { ($0.name ?? "") + ($0.joinphrase ?? "") }.joined()
            return text.isEmpty ? nil : text
        }

        /// Оригинальный выпуск: официальный, альбом/сингл, не сборник; при равенстве — самый ранний.
        static func preferred(_ releases: [Release]) -> Release? {
            func rank(_ r: Release) -> Int {
                var score = r.status == "Official" ? 4 : 0
                switch r.releaseGroup?.primaryType {
                case "Album": score += 2
                case "Single", "EP": score += 1
                default: break
                }
                if r.releaseGroup?.secondaryTypes.orEmpty.isEmpty ?? true { score += 4 }
                return score
            }
            return releases.enumerated().min { a, b in
                let (ra, rb) = (rank(a.element), rank(b.element))
                if ra != rb { return ra > rb }
                let (da, db) = (a.element.date ?? "9999", b.element.date ?? "9999")
                if da != db { return da < db }
                return a.offset < b.offset
            }?.element
        }
    }

    static func parseMusicBrainzRecordings(_ data: Data) throws -> [MetaCandidate] {
        try decode(MusicBrainz.self, data).recordings.orEmpty.compactMap { r in
            guard let title = r.title, let artist = MusicBrainz.artist(r.artistCredit) else { return nil }
            let release = MusicBrainz.preferred(r.releases.orEmpty)
            let group = release?.releaseGroup?.id
            return MetaCandidate(source: .musicbrainz, title: title, artist: artist, album: release?.title,
                                 year: year(r.firstReleaseDate) ?? year(release?.date),
                                 durationSeconds: seconds(milliseconds: r.length),
                                 coverURL: group.flatMap { coverArt(group: $0, size: 1_200) },
                                 coverPreviewURL: group.flatMap { coverArt(group: $0, size: 250) })
        }
    }

    static func parseMusicBrainzGroups(_ data: Data) throws -> [AlbumHit] {
        try decode(MusicBrainz.self, data).releaseGroups.orEmpty.compactMap { g in
            guard let id = g.id, let album = g.title, let artist = MusicBrainz.artist(g.artistCredit),
                  let preview = coverArt(group: id, size: 250), let full = coverArt(group: id, size: 1_200) else {
                return nil
            }
            return AlbumHit(source: .musicbrainz, album: album, artist: artist, previewURL: preview, fullURL: full)
        }
    }

    struct Deezer<Item: Decodable>: Decodable {
        var data: [Item]?
        var error: Failure?
        struct Failure: Decodable { var message: String? }
    }

    struct DeezerNamed: Decodable { var name: String? }

    struct DeezerAlbum: Decodable {
        var title: String?
        var coverMedium: String?
        var coverXl: String?
        var artist: DeezerNamed?

        enum CodingKeys: String, CodingKey {
            case title, artist
            case coverMedium = "cover_medium"
            case coverXl = "cover_xl"
        }
    }

    struct DeezerTrack: Decodable {
        var title: String?
        var titleShort: String?
        var duration: Int?
        var artist: DeezerNamed?
        var album: DeezerAlbum?

        enum CodingKeys: String, CodingKey {
            case title, duration, artist, album
            case titleShort = "title_short"
        }
    }

    static func deezerItems<Item: Decodable>(_ type: Item.Type, _ data: Data) throws -> [Item] {
        let response = try decode(Deezer<Item>.self, data)
        if response.error != nil { throw LookupError.refused }
        return response.data.orEmpty
    }

    static func parseDeezerTracks(_ data: Data) throws -> [MetaCandidate] {
        try deezerItems(DeezerTrack.self, data).compactMap { t in
            guard let title = t.titleShort ?? t.title, let artist = t.artist?.name else { return nil }
            return MetaCandidate(source: .deezer, title: title, artist: artist, album: t.album?.title, year: nil,
                                 durationSeconds: t.duration, coverURL: t.album?.coverXl.flatMap(URL.init(string:)),
                                 coverPreviewURL: t.album?.coverMedium.flatMap(URL.init(string:)))
        }
    }

    static func parseDeezerAlbums(_ data: Data) throws -> [AlbumHit] {
        try deezerItems(DeezerAlbum.self, data).compactMap { a in
            guard let album = a.title, let artist = a.artist?.name,
                  let preview = a.coverMedium.flatMap(URL.init(string:)), let full = a.coverXl.flatMap(URL.init(string:)) else {
                return nil
            }
            return AlbumHit(source: .deezer, album: album, artist: artist, previewURL: preview, fullURL: full)
        }
    }
}

extension Optional where Wrapped: RangeReplaceableCollection {
    var orEmpty: Wrapped { self ?? Wrapped() }
}
