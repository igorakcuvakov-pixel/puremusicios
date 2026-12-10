import Foundation
import Synchronization
import Core

/// Что источник Яндекса узнал об аккаунте по ходу работы (план 29, решение 3): приложение по этому выключает Яндекс
/// без Плюса и снимает отозванный вход.
public enum YandexAudioEvent: Equatable, Sendable {
    /// true — Яндекс отдал полный файл; false — только отрывок: Плюса нет.
    case plus(Bool)
    /// 401 на запросе с токеном: вход истёк или отозван.
    case unauthorized
}

/// Яндекс Музыка как `OfferSource` (план 29). Поиск и карточки каталога — без токена; файл — по токену импорта
/// (план 09) через `download-info` → XML → подписанная ссылка на MP3, лучший незашифрованный вариант (MP3 320).
/// Отрывок (без Плюса) не отдаётся никогда; длительность каталога уходит в `ResolvedStream.durationSeconds`, и
/// `DownloadQueue` сверяет с ней упакованный файл. Cookie нет; токен — только в `Authorization` к хостам Яндекса
/// и только в запросы файла (download-info, XML); сама ссылка его не несёт. Токен не логируется никогда.
public struct YandexSource: OfferSource {
    public var provider: Provider { .yandex }
    static let maxOffers = 10

    let token: @Sendable () -> String?
    let transport: HTTPTransport
    let events: @Sendable (YandexAudioEvent) -> Void
    let durations = YandexDurations()
    let substitutes = YandexSubstitutes()

    /// token — OAuth-токен импорта (в приложении — Keychain), читается при каждой загрузке; nil — вход не выполнен.
    public init(token: @escaping @Sendable () -> String?, transport: @escaping HTTPTransport = HTTPGet.urlSession,
                events: @escaping @Sendable (YandexAudioEvent) -> Void = { _ in }) {
        self.token = token
        self.transport = transport
        self.events = events
    }

    // MARK: - Поиск

    /// Треки каталога по запросу, без токена. Недоступные (`available: false`) пропускаются: их не скачать.
    public func searchOffers(_ query: String) async throws -> [SourceOffer] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }
        let url = Self.url("search", query: [URLQueryItem(name: "text", value: text),
                                            URLQueryItem(name: "type", value: "track"),
                                            URLQueryItem(name: "page", value: "0"),
                                            URLQueryItem(name: "nocorrect", value: "false")])
        let result = try await json(url, token: nil)
        guard let object = result as? [String: Any] else {
            throw SourceAccessError.badResponse(.yandex, "поиск не разобрался")
        }
        let items = (object["tracks"] as? [String: Any])?["results"] as? [[String: Any]] ?? []
        let tracks = items.filter { ($0["available"] as? Bool) != false }.compactMap { item in
            YandexMusicAPI.track(item).map { (track: $0, mark: Self.contentMark(item)) }
        }
        for (track, _) in tracks where track.durationMs > 0 { durations.put(track.id, ms: track.durationMs) }
        return tracks.prefix(Self.maxOffers).map { Self.offer($0.track, mark: $0.mark) }
    }

    static func offer(_ track: YandexTrack, mark: ContentMark? = nil) -> SourceOffer {
        var candidate = Candidate(yandex: track)
        candidate.contentMark = mark
        return SourceOffer(candidate: candidate, saveQuality: .yandexExpected, streamQuality: .yandexExpected)
    }

    /// `contentWarning` карточки: «explicit» — значок «E» в приложении Яндекса, «clean» — чистая версия; иначе nil.
    static func contentMark(_ item: [String: Any]) -> ContentMark? {
        switch JSONField.string(item["contentWarning"])?.lowercased() {
        case "explicit": .explicit
        case "clean": .clean
        default: nil
        }
    }

    // MARK: - Файл

    /// Прямая ссылка на MP3 лучшего незашифрованного варианта; длительность — каталога (сверка целостности).
    /// Нет входа → `signInRequired`; только отрывки → `subscriptionRequired`; 401 → `signInRequired` (и событие).
    public func resolve(providerID: String) async throws -> ResolvedStream {
        guard let token = token(), !token.isEmpty else { throw SourceAccessError.signInRequired(.yandex) }
        var fileID = providerID
        let catalogMs: Int
        do {
            catalogMs = try await catalogDuration(providerID)
        } catch let lost as YandexNoRights {
            // Нет прав в регионе (`available: false`): тот же трек в другом выпуске — сборник, сингл, переиздание.
            guard let other = try await substitute(for: lost.track) else { throw SourceAccessError.gone(.yandex) }
            fileID = other.id
            catalogMs = other.durationMs
        }
        let options = try YandexAudio.options(try await json(Self.url("tracks/\(fileID)/download-info"),
                                                             token: token))
        let best: YandexDownloadOption
        do {
            best = try YandexAudio.best(options)
        } catch SourceAccessError.subscriptionRequired(let provider) {
            events(.plus(false))
            throw SourceAccessError.subscriptionRequired(provider)
        }
        guard YandexAudio.isYandexHost(best.infoURL) else {
            throw SourceAccessError.badResponse(.yandex, "адрес файла не на Яндексе")
        }
        let location = try YandexAudio.location(xml: try await body(best.infoURL, token: token))
        let url = try YandexAudio.directURL(location)
        events(.plus(true))
        // contentLength nil: StreamFetcher режет на куски параметром googlevideo `range=`, Яндекс его не знает.
        var stream = ResolvedStream(url: url, source: SourceInfo(codec: .mp3, container: .mp3, kbps: best.kbps,
                                                                 lossless: false, sampleRate: 0),
                                    formatID: "mp3-\(best.kbps)", contentLength: nil,
                                    durationSeconds: Double(catalogMs) / 1_000, fileExtension: "mp3")
        if fileID != providerID { stream.substitutedProviderID = fileID }
        return stream
    }

    /// Поток для AVPlayer — тот же файл по той же ссылке (решение 5: запасной после YouTube).
    public func playableStream(providerID: String) async throws -> PlayableStream {
        let stream = try await resolve(providerID: providerID)
        return PlayableStream(url: stream.url, durationSeconds: stream.durationSeconds)
    }

    /// Длительность каталога, мс: из поиска или `GET /tracks/{id}` (без токена). Нет трека — `gone`; нет
    /// длительности — сверять не с чем, не берём (решение 2).
    func catalogDuration(_ id: String) async throws -> Int {
        if let known = durations.get(id) { return known }
        guard let items = try await json(Self.url("tracks/\(id)"), token: nil) as? [[String: Any]] else {
            throw SourceAccessError.badResponse(.yandex, "карточка трека не разобралась")
        }
        guard let item = items.first, let track = YandexMusicAPI.track(item) else { throw SourceAccessError.gone(.yandex) }
        if (item["available"] as? Bool) == false { throw YandexNoRights(track: track) }
        guard track.durationMs > 0 else {
            throw SourceAccessError.badResponse(.yandex, "каталог не сообщил длительность — целость не проверить")
        }
        durations.put(id, ms: track.durationMs)
        return track.durationMs
    }

    /// Другой выпуск той же записи у Яндекса: один запрос поиска «исполнитель название», результат (и его отсутствие)
    /// помнится на запуск. Название — как у запрошенного (нормализованное), первый исполнитель — тот же, длительность
    /// ±2 с, `available` не false. Из подходящих — ближайший по длительности.
    func substitute(for lost: YandexTrack) async throws -> YandexTrack? {
        if let known = substitutes.get(lost.id) { return known.track }
        guard lost.durationMs > 0, let primary = lost.artists.first else {
            substitutes.put(lost.id, nil)
            return nil
        }
        let url = Self.url("search", query: [URLQueryItem(name: "text", value: "\(primary) \(lost.displayTitle)"),
                                            URLQueryItem(name: "type", value: "track"),
                                            URLQueryItem(name: "page", value: "0"),
                                            URLQueryItem(name: "nocorrect", value: "false")])
        let result = try await json(url, token: nil)
        let items = ((result as? [String: Any])?["tracks"] as? [String: Any])?["results"] as? [[String: Any]] ?? []
        let found = items.filter { ($0["available"] as? Bool) != false }.compactMap(YandexMusicAPI.track)
            .filter { Self.isSameRecording(lost, $0) }
            .min { abs($0.durationMs - lost.durationMs) < abs($1.durationMs - lost.durationMs) }
        substitutes.put(lost.id, found)
        return found
    }

    static let substituteToleranceMs = 2_000

    static func isSameRecording(_ lost: YandexTrack, _ other: YandexTrack) -> Bool {
        guard other.id != lost.id, other.durationMs > 0, let a = lost.artists.first, let b = other.artists.first,
              abs(other.durationMs - lost.durationMs) <= substituteToleranceMs, AlbumMatching.artistsMatch(a, b)
        else { return false }
        let title = AlbumMatching.normalized(other.displayTitle)
        return title == AlbumMatching.normalized(lost.displayTitle) || title == AlbumMatching.normalized(lost.title)
    }

    // MARK: - Сеть

    static func url(_ path: String, query: [URLQueryItem] = []) -> URL {
        var components = URLComponents(url: YandexMusicAPI.base.appending(path: path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        return components.url!
    }

    /// Без cookie, `User-Agent: Plastinka`, заголовок клиента; токен — только хосту Яндекса и только если дан.
    static func request(_ url: URL, token: String?) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: HTTPGet.timeoutSeconds)
        request.httpShouldHandleCookies = false
        request.setValue("Plastinka", forHTTPHeaderField: "User-Agent")
        request.setValue(YandexMusicAPI.clientHeader, forHTTPHeaderField: "X-Yandex-Music-Client")
        request.setValue("ru", forHTTPHeaderField: "Accept-Language")
        if let token, YandexAudio.isYandexHost(url) {
            request.setValue("OAuth \(token)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    /// Тело ответа 2xx. 401 с токеном → вход истёк (событие); прочие статусы — как у остальных источников.
    func body(_ url: URL, token: String?) async throws -> Data {
        let (data, response) = try await transport(Self.request(url, token: token))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 {
            if token != nil { events(.unauthorized) }
            throw SourceAccessError.signInRequired(.yandex)
        }
        try HTTPGet.check(status, provider: .yandex)
        return data
    }

    /// `result` JSON-ответа API.
    func json(_ url: URL, token: String?) async throws -> Any {
        let data = try await body(url, token: token)
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let result = object["result"]
        else { throw SourceAccessError.badResponse(.yandex, "ответ не разобрался") }
        return result
    }
}

extension Candidate {
    /// Трек каталога Яндекса: название с версией, исполнители по отдельности, альбом, длительность и обложка каталога.
    public init(yandex track: YandexTrack) {
        self.init(provider: .yandex, providerID: track.id, title: track.displayTitle,
                  artist: track.artistLine.isEmpty ? nil : track.artistLine, album: track.albumTitle,
                  durationSeconds: track.durationMs > 0 ? Int((Double(track.durationMs) / 1_000).rounded()) : nil,
                  thumbnailURL: track.coverURL, artists: track.artists.map { ArtistCredit(name: $0) })
    }
}

/// Длительности каталога по id (из поиска): resolve не спрашивает карточку ещё раз.
final class YandexDurations: Sendable {
    static let capacity = 512
    private let values = Mutex<[String: Int]>([:])

    func get(_ id: String) -> Int? { values.withLock { $0[id] } }

    func put(_ id: String, ms: Int) {
        values.withLock { cache in
            if cache.count >= Self.capacity { cache.removeAll() }
            cache[id] = ms
        }
    }
}


/// Карточка есть, но прав на трек нет (`available: false`): повод поискать другой выпуск. Внутренняя; наружу — `gone`.
struct YandexNoRights: Error {
    let track: YandexTrack
}

/// Найденные замены по id запрошенного трека (nil — не нашлось): повторные попытки не ищут снова.
final class YandexSubstitutes: Sendable {
    struct Entry { let track: YandexTrack? }
    private let values = Mutex<[String: Entry]>([:])

    func get(_ id: String) -> Entry? { values.withLock { $0[id] } }

    func put(_ id: String, _ track: YandexTrack?) {
        values.withLock { cache in
            if cache.count >= 256 { cache.removeAll() }
            cache[id] = Entry(track: track)
        }
    }
}
