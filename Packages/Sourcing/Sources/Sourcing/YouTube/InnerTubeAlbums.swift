import Foundation

/// Альбомы YouTube Music через InnerTube: поиск с фильтром «Альбомы» и страница альбома /youtubei/v1/browse.
extension InnerTubeSearch {
    static let browseEndpoint = URL(string: "https://music.youtube.com/youtubei/v1/browse?prettyPrint=false")!
    /// Фильтр «Альбомы» (как в ytmusicapi: "EgWKAQ" + "IY" + "AWoKEAMQBBAJEAoQBQ%3D%3D").
    static let albumsParams = "EgWKAQIYAWoKEAMQBBAJEAoQBQ%3D%3D"
    static let greyedOut = "MUSIC_ITEM_RENDERER_DISPLAY_POLICY_GREY_OUT"

    /// Альбомы, синглы и EP по запросу, в порядке ответа.
    public func albums(_ query: String) async throws -> [AlbumRef] {
        try Self.parseAlbums(try await send(Self.albumsRequest(query: query, date: now())))
    }

    /// Страница альбома по правилу 1: трек с videoId — кандидат этот videoId (официальное аудио альбома).
    /// Серый трек (GREY_OUT) или трек без videoId — candidate nil: его ищет YouTubeSource (правило 2).
    public func album(browseID: String) async throws -> AlbumDetails {
        try await albumPage(browseID: browseID).details
    }

    /// Страница альбома и свои videoId серых строк (индекс в tracks → id): правило 2 их обратно не берёт.
    func albumPage(browseID: String) async throws -> AlbumPage {
        try Self.parseAlbumPage(try await send(Self.browseRequest(browseID: browseID, date: now())), browseID: browseID)
    }

    static func albumsRequest(query: String, date: Date) -> URLRequest {
        post(endpoint, body: ["query": query, "params": albumsParams], date: date)
    }

    static func browseRequest(browseID: String, date: Date) -> URLRequest {
        post(browseEndpoint, body: ["browseId": browseID], date: date)
    }

    static func parseAlbums(_ data: Data) throws -> [AlbumRef] {
        try listItems(in: json(data)).compactMap(albumRef(from:))
    }

    /// Строка альбома (поиск и подсказки): ссылка MPREb_… у строки; колонки: название; «Альбом • <артист> • 1997».
    static func albumRef(from item: [String: Any]) -> AlbumRef? {
        guard let browseID = value(item, ["navigationEndpoint", "browseEndpoint", "browseId"]) as? String,
              browseID.hasPrefix("MPRE") else { return nil }
        let columns = flexColumns(item)
        guard let title = text(columns.first) else { return nil }
        let release = parseRelease(columns.count > 1 ? columns[1] : [])
        return AlbumRef(browseID: browseID, title: title, artist: release.artist, year: release.year,
                        kind: release.kind, thumbnailURL: thumbnail(in: item))
    }

    /// «Альбом • Radiohead • 1997» или «Альбом • 1997»: вид (незнакомый — альбом), артист, год.
    static func parseRelease(_ runs: [[String: Any]]) -> (kind: AlbumKind, artist: String?, year: Int?) {
        var labels = detailGroups(runs).compactMap { text($0) }
        let kind = labels.first.flatMap(AlbumKind.init(label:))
        if kind != nil { labels.removeFirst() }
        let year = labels.lazy.compactMap(parseYear).first
        let artist = labels.first { parseYear($0) == nil }
        return (kind ?? .album, artist, year)
    }

    static func parseYear(_ text: String) -> Int? {
        text.wholeMatch(of: #/\d{4}/#) == nil ? nil : Int(text)
    }

    struct AlbumPage {
        var details: AlbumDetails
        /// Индекс трека в details.tracks → свой videoId серой строки (он не играет).
        var greyVideoIDs: [Int: String]
    }

    static func parseAlbum(_ data: Data, browseID: String) throws -> AlbumDetails {
        try parseAlbumPage(data, browseID: browseID).details
    }

    /// Шапка musicResponsiveHeaderRenderer (название, артист, «Альбом • 1997», обложка) и треклист — строки
    /// первой musicShelfRenderer (карусели «Другие версии» и т. п. не трогаем). Артиста в шапке нет — nil, не "".
    static func parseAlbumPage(_ data: Data, browseID: String) throws -> AlbumPage {
        let root = try json(data)
        var headers: [[String: Any]] = []
        collect("musicResponsiveHeaderRenderer", in: root, into: &headers)
        guard let header = headers.first, let title = runsText(header["title"]) else {
            throw SourceError.searchFailed("в ответе нет альбома")
        }
        let artist = runsText(header["straplineTextOne"])
        let release = parseRelease(value(header, ["subtitle", "runs"]) as? [[String: Any]] ?? [])
        let thumbnails = value(header, ["thumbnail", "musicThumbnailRenderer", "thumbnail", "thumbnails"]) as? [[String: Any]]
        let cover = thumbnails?.last?["url"] as? String
        let ref = AlbumRef(browseID: browseID, title: title, artist: artist, year: release.year, kind: release.kind,
                           thumbnailURL: cover.flatMap(upgradeThumbnail))
        let artistChannel = (value(header, ["straplineTextOne", "runs"]) as? [[String: Any]])?.lazy
            .compactMap { Self.browseID(in: $0) }.first { $0.hasPrefix("UC") }
        var details = AlbumDetails(ref: ref, artist: artist, year: release.year, trackCount: 0, totalSeconds: nil,
                                   coverURL: cover.flatMap { resizeThumbnail($0, pixels: 1200) }, tracks: [],
                                   artistBrowseID: artistChannel)
        var greyVideoIDs: [Int: String] = [:]
        var shelves: [[String: Any]] = []
        collect("musicShelfRenderer", in: root, into: &shelves)
        for (position, item) in (shelves.first.map(listItems) ?? []).enumerated() {
            guard let row = albumTrack(item, position: position, album: details) else { continue }
            if let grey = row.greyVideoID { greyVideoIDs[details.tracks.count] = grey }
            details.tracks.append(row.track)
        }
        details.trackCount = details.tracks.count
        let durations = details.tracks.compactMap(\.durationSeconds)
        details.totalSeconds = durations.isEmpty || durations.count < details.tracks.count ? nil : durations.reduce(0, +)
        return AlbumPage(details: details, greyVideoIDs: greyVideoIDs)
    }

    /// Строка треклиста: номер, название, свой артист (колонка 2 — у сборников; у альбома одного артиста пуста),
    /// прослушивания (колонка 3: «20 млн прослушиваний»), длительность (fixedColumns), videoId. Серый трек — без
    /// кандидата; его собственный videoId — отдельно.
    static func albumTrack(_ item: [String: Any], position: Int, album: AlbumDetails)
        -> (track: AlbumTrack, greyVideoID: String?)? {
        let columns = flexColumns(item)
        guard let title = text(columns.first) else { return nil }
        let artist = columns.count > 1 ? text(columns[1]).flatMap { parsePlays($0) == nil ? $0 : nil } : nil
        let number = runsText(item["index"]).flatMap { Int($0) } ?? position + 1
        let fixed = (item["fixedColumns"] as? [[String: Any]])?.first
        let duration = runsText(value(fixed, ["musicResponsiveListItemFixedColumnRenderer", "text"])).flatMap(parseDuration)
        let playable = item["musicItemRendererDisplayPolicy"] as? String != greyedOut
        let ownVideoID = videoID(in: item)
        var track = AlbumTrack(number: number, title: title, artist: artist, durationSeconds: duration, candidate: nil,
                               matchedBySearch: false, plays: plays(in: columns.dropFirst()))
        if playable, let ownVideoID {
            track.candidate = albumCandidate(providerID: ownVideoID, track: track, durationSeconds: duration, album: album)
        }
        return (track, playable ? nil : ownVideoID)
    }

    /// Кандидат трека альбома: альбом, обложка 1200 px и browseID — от альбома; артист — свой у трека сборника,
    /// иначе артист альбома.
    static func albumCandidate(providerID: String, track: AlbumTrack, durationSeconds: Int?,
                               album: AlbumDetails) -> Candidate {
        Candidate(provider: .youtube, providerID: providerID, title: track.title,
                  artist: AlbumMatching.trackArtist(track, in: album), album: album.ref.title,
                  durationSeconds: durationSeconds, thumbnailURL: album.coverURL, albumBrowseID: album.ref.browseID)
    }

    /// Прослушивания строки: первая колонка, которая читается как счётчик (`parsePlays`); нет такой — nil.
    static func plays(in columns: ArraySlice<[[String: Any]]>) -> Int? {
        columns.lazy.compactMap { text($0).flatMap(parsePlays) }.first
    }

    /// «2,4 млрд прослушиваний» → 2 400 000 000, «8,2 тыс. прослушиваний» → 8 200, «955 прослушиваний» → 955,
    /// «1,6 млрд просмотров» (клип) → 1 600 000 000; ответ по-английски — «2.4B plays», «955 views». Число — с тем же
    /// округлением, что у YouTube. Без слова «прослушиван…» / «просмотр…» / «plays» / «views» — не счётчик (nil):
    /// год, длительность и название альбома так не спутать.
    static func parsePlays(_ text: String) -> Int? {
        let spaced = text.replacing(/[\u{00A0}\u{202F}\s]+/, with: " ").trimmingCharacters(in: .whitespaces)
        guard let match = spaced.wholeMatch(of: playsPattern),
              let number = Double(match.output.1.replacingOccurrences(of: ",", with: ".")) else { return nil }
        let scale: Double = switch match.output.2.map({ String($0).lowercased() }) {
        case nil: 1
        case "тыс", "тыс.", "k": 1_000
        case "млн", "m": 1_000_000
        case "млрд", "b": 1_000_000_000
        default: 0
        }
        guard scale > 0 else { return nil }
        return Int((number * scale).rounded())
    }

    nonisolated(unsafe) static let playsPattern =
        /(\d+(?:[.,]\d+)?) ?(тыс\.?|млн|млрд|[KkMmBb])? (?:прослушиван\w*|просмотр\w*|plays?|views?)/

    /// {"runs":[…]} → текст целиком.
    static func runsText(_ node: Any?) -> String? {
        text(value(node, ["runs"]) as? [[String: Any]])
    }
}
