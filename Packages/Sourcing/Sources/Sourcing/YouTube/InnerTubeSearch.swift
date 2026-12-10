import Foundation
import Core

/// Минимальный клиент InnerTube YouTube Music (клиент WEB_REMIX), §3.2 спеки:
/// поиск /youtubei/v1/search с фильтром «Песни», подсказки-треки /youtubei/v1/music/get_search_suggestions,
/// альбомы (поиск с фильтром «Альбомы» и /youtubei/v1/browse) — в InnerTubeAlbums.swift.
/// Разбор поиска устойчив к обёрткам: собирает все musicResponsiveListItemRenderer в порядке ответа.
public struct InnerTubeSearch: Sendable {
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    static let endpoint = URL(string: "https://music.youtube.com/youtubei/v1/search?prettyPrint=false")!
    static let suggestionsEndpoint =
        URL(string: "https://music.youtube.com/youtubei/v1/music/get_search_suggestions?prettyPrint=false")!
    /// Фильтр «Песни» (как в ytmusicapi: "EgWKAQ" + "II" + "AWoKEAMQBBAJEAoQBQ%3D%3D").
    static let songsParams = "EgWKAQIIAWoKEAMQBBAJEAoQBQ%3D%3D"
    static let separator = " • "

    let transport: Transport
    let now: @Sendable () -> Date
    /// visitorData из ответов (только в памяти): его берёт быстрый поток (InnerTubePlayer) того же источника.
    public let visitor: VisitorData

    public init(transport: @escaping Transport = { try await URLSession.shared.data(for: $0) },
                now: @escaping @Sendable () -> Date = { Date() }, visitor: VisitorData = VisitorData()) {
        self.transport = transport
        self.now = now
        self.visitor = visitor
    }

    /// Не больше limit песен. Нет сети → URLError; не 2xx или не JSON → SourceError.searchFailed.
    public func songs(_ query: String, limit: Int = 10) async throws -> [Candidate] {
        try Self.parseSongs(try await raw(query), limit: limit)
    }

    /// Сырой ответ (для диагностики живым тестом).
    public func raw(_ query: String) async throws -> Data {
        try await send(Self.request(query: query, date: now()))
    }

    /// «Лучшие совпадения» к началу запроса. Начало уходит как есть: пробел в конце значит «слово закончено»
    /// («кино» → «Кинолента», «кино » → песни «Кино»). Пустое начало — .empty без запроса.
    /// Нет сети → URLError; не 2xx или не JSON → SourceError.searchFailed.
    public func suggestions(for prefix: String) async throws -> TrackSuggestions {
        guard !prefix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .empty }
        return try Self.parseTrackSuggestions(try await send(Self.suggestionsRequest(prefix: prefix, date: now())))
    }

    /// Запрос через transport; не 2xx → SourceError.searchFailed("HTTP …"). Единая точка для поиска, подсказок,
    /// альбомов и ссылок: здесь же ловится `responseContext.visitorData` для быстрого потока.
    func send(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await transport(request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(status) else { throw SourceError.searchFailed("HTTP \(status)") }
        if let visitorData = VisitorData.find(in: data) { visitor.update(visitorData) }
        return data
    }

    static func request(query: String, date: Date) -> URLRequest {
        post(endpoint, body: ["query": query, "params": songsParams], date: date)
    }

    static func suggestionsRequest(prefix: String, date: Date) -> URLRequest {
        post(suggestionsEndpoint, body: ["input": prefix], date: date)
    }

    /// Общий POST к InnerTube: заголовки веб-клиента, контекст WEB_REMIX и поля запроса.
    static func post(_ url: URL, body fields: [String: Any], date: Date) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false // не копим cookie/идентификатор YouTube между запросами
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("https://music.youtube.com", forHTTPHeaderField: "Origin")
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
                         forHTTPHeaderField: "User-Agent")
        var body = fields
        body["context"] = ["client": ["clientName": "WEB_REMIX", "clientVersion": clientVersion(date), "hl": "ru"]]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return request
    }

    /// "1.YYYYMMDD.01.00" по дате UTC, как у веб-клиента YouTube Music.
    static func clientVersion(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "1.%04d%02d%02d.01.00", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    static func parseSongs(_ data: Data, limit: Int) throws -> [Candidate] {
        let items = try listItems(in: json(data))
        var seen = Set<String>()
        var result: [Candidate] = []
        for item in items {
            guard let candidate = candidate(from: item), seen.insert(candidate.providerID).inserted else { continue }
            result.append(candidate)
            if result.count == limit { break }
        }
        return result
    }

    /// Вторая секция подсказок: musicResponsiveListItemRenderer. Со ссылкой на канал (UC…) — артист, на альбом
    /// (MPREb_…) — альбом, с videoId — трек: композиции (MUSIC_VIDEO_TYPE_ATV) раньше клипов, повторы по videoId
    /// выкинуты. Текстовые подсказки (первая секция) не нужны.
    static func parseTrackSuggestions(_ data: Data) throws -> TrackSuggestions {
        var result = TrackSuggestions.empty
        var songs: [Candidate] = []
        var videos: [Candidate] = []
        var seen = Set<String>()
        for item in try listItems(in: json(data)) {
            if let videoID = videoID(in: item) {
                guard seen.insert(videoID).inserted, let track = suggestedTrack(item, videoID: videoID) else { continue }
                if musicVideoType(in: item) == "MUSIC_VIDEO_TYPE_ATV" { songs.append(track) } else { videos.append(track) }
            } else if let album = albumRef(from: item) {
                result.albums.append(album)
            } else if result.artist == nil, let artist = suggestedArtist(item) {
                result.artist = artist
            }
        }
        result.tracks = songs + videos
        return result
    }

    /// Трек подсказки. Колонки: название; «Композиция • <артист> • <N прослушиваний>»; альбом (ссылка MPREb_…).
    static func suggestedTrack(_ item: [String: Any], videoID: String) -> Candidate? {
        let columns = flexColumns(item)
        guard let title = text(columns.first), !title.isEmpty else { return nil }
        let groups = detailGroups(columns.count > 1 ? columns[1] : [])
        // Артист — группа со ссылкой на канал; без ссылки — средняя из «тип • артист • прослушивания».
        let artistGroup = groups.first { group in group.contains { browseID(in: $0)?.hasPrefix("UC") == true } }
            ?? (groups.count >= 3 ? groups[1] : nil)
        let albumRuns = columns.count > 2 ? columns[2] : []
        let albumID = albumRuns.lazy.compactMap { browseID(in: $0) }.first { $0.hasPrefix("MPRE") }
        return Candidate(provider: .youtube, providerID: videoID, title: title, artist: artistGroup.flatMap { text($0) },
                         album: albumID == nil ? nil : text(albumRuns), durationSeconds: nil,
                         thumbnailURL: thumbnail(in: item), albumBrowseID: albumID, artists: artistCredits(artistGroup ?? []))
    }

    /// Артист подсказки: ссылка на канал (UC…) у самой строки, имя — первая колонка.
    static func suggestedArtist(_ item: [String: Any]) -> SuggestedArtist? {
        guard let id = value(item, ["navigationEndpoint", "browseEndpoint", "browseId"]) as? String, id.hasPrefix("UC"),
              let name = text(flexColumns(item).first), !name.isEmpty else { return nil }
        return SuggestedArtist(name: name, browseID: id, thumbnailURL: thumbnail(in: item))
    }

    /// Все словари под ключом key в порядке ответа (ключи соседних словарей обходятся по алфавиту).
    static func collect(_ key: String, in node: Any, into result: inout [[String: Any]]) {
        if let dict = node as? [String: Any] {
            if let found = dict[key] as? [String: Any] {
                result.append(found)
                return
            }
            for k in dict.keys.sorted() {
                collect(key, in: dict[k]!, into: &result)
            }
        } else if let array = node as? [Any] {
            for element in array {
                collect(key, in: element, into: &result)
            }
        }
    }

    /// Строка песни поиска «Песни». Без videoId — не песня.
    static func candidate(from item: [String: Any]) -> Candidate? {
        let columns = flexColumns(item)
        guard let title = columns.first?.first?["text"] as? String, !title.isEmpty, let videoID = videoID(in: item) else {
            return nil
        }
        let details = parseDetails(columns.count > 1 ? columns[1] : [])
        return Candidate(provider: .youtube, providerID: videoID, title: title, artist: details.artist,
                         album: details.album, durationSeconds: details.duration, thumbnailURL: thumbnail(in: item),
                         albumBrowseID: details.albumBrowseID, artists: details.artists,
                         contentMark: isExplicit(item) ? .explicit : nil)
    }

    /// Значок «E» строки песни: `badges[].musicInlineBadgeRenderer.icon.iconType == MUSIC_EXPLICIT_BADGE`.
    static func isExplicit(_ item: [String: Any]) -> Bool {
        let badges = item["badges"] as? [[String: Any]] ?? []
        return badges.contains { badge in
            let icon = (badge["musicInlineBadgeRenderer"] as? [String: Any])?["icon"] as? [String: Any]
            return (icon?["iconType"] as? String) == "MUSIC_EXPLICIT_BADGE"
        }
    }

    /// Слова между именами в группе исполнителей (hl=ru: «, » и « и »; бывают « & », « x », « feat. »).
    static let creditSeparators: Set<String> = [",", "&", "и", "x", "feat.", "ft."]

    /// Исполнители группы по кускам: каждый кусок, кроме разделителей, — свой исполнитель со своим каналом (UC…).
    /// Хоть у одного есть канал — список; ни у кого — пусто («неизвестно»: делить будут строку).
    /// Кусок со ссылкой — целое имя даже с запятой внутри («Sweet Dreams, Sleep Tight»).
    static func artistCredits(_ runs: [[String: Any]]) -> [ArtistCredit] {
        var credits: [ArtistCredit] = []
        for run in runs {
            guard let text = run["text"] as? String else { continue }
            let name = text.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, !creditSeparators.contains(name.lowercased()) else { continue }
            let channel = browseID(in: run).flatMap { $0.hasPrefix("UC") ? $0 : nil }
            credits.append(ArtistCredit(name: name, browseID: channel))
        }
        return credits.contains { $0.browseID != nil } ? credits : []
    }

    /// Вторая колонка: группы через « • ». Первая группа — артисты целиком («A & B») и по кускам (`artistCredits`),
    /// группа со ссылкой MPRE… — альбом, «м:сс» или «ч:мм:сс» — длительность. Год и прочее пропускаем.
    static func parseDetails(_ runs: [[String: Any]])
        -> (artist: String?, artists: [ArtistCredit], album: String?, albumBrowseID: String?, duration: Int?) {
        var artist: String?
        var artists: [ArtistCredit] = []
        var album: String?
        var albumBrowseID: String?
        var duration: Int?
        for (index, group) in detailGroups(runs).enumerated() {
            guard let label = text(group) else { continue }
            let link = group.lazy.compactMap { browseID(in: $0) }.first
            if let seconds = parseDuration(label) {
                duration = seconds
            } else if link?.hasPrefix("MPRE") == true {
                album = label
                albumBrowseID = link
            } else if index == 0 {
                artist = label
                artists = artistCredits(group)
            }
        }
        return (artist, artists, album, albumBrowseID, duration)
    }

    // MARK: - Общий разбор строк

    static func json(_ data: Data) throws -> Any {
        guard let root = try? JSONSerialization.jsonObject(with: data) else {
            throw SourceError.searchFailed("ответ не JSON")
        }
        return root
    }

    /// Все musicResponsiveListItemRenderer под node в порядке ответа.
    static func listItems(in node: Any) -> [[String: Any]] {
        var items: [[String: Any]] = []
        collect("musicResponsiveListItemRenderer", in: node, into: &items)
        return items
    }

    /// Куски (runs) каждой flexColumn строки.
    static func flexColumns(_ item: [String: Any]) -> [[[String: Any]]] {
        (item["flexColumns"] as? [[String: Any]] ?? []).map { column in
            value(column, ["musicResponsiveListItemFlexColumnRenderer", "text", "runs"]) as? [[String: Any]] ?? []
        }
    }

    /// Куски колонки, разбитые на группы по « • ».
    static func detailGroups(_ runs: [[String: Any]]) -> [[[String: Any]]] {
        var groups: [[[String: Any]]] = [[]]
        for run in runs {
            if (run["text"] as? String) == separator {
                groups.append([])
            } else {
                groups[groups.count - 1].append(run)
            }
        }
        return groups
    }

    /// Текст кусков целиком, без пробелов по краям; пусто → nil.
    static func text(_ runs: [[String: Any]]?) -> String? {
        let joined = (runs ?? []).compactMap { $0["text"] as? String }.joined().trimmingCharacters(in: .whitespaces)
        return joined.isEmpty ? nil : joined
    }

    static func browseID(in run: [String: Any]) -> String? {
        value(run, ["navigationEndpoint", "browseEndpoint", "browseId"]) as? String
    }

    static let overlayWatchPath = ["overlay", "musicItemThumbnailOverlayRenderer", "content", "musicPlayButtonRenderer",
                                   "playNavigationEndpoint", "watchEndpoint"]

    /// videoId строки: playlistItemData, кнопка «играть» или ссылка названия. Нет — nil.
    static func videoID(in item: [String: Any]) -> String? {
        let titleRun = flexColumns(item).first?.first
        let id = value(item, ["playlistItemData", "videoId"]) as? String
            ?? value(item, overlayWatchPath + ["videoId"]) as? String
            ?? value(titleRun, ["navigationEndpoint", "watchEndpoint", "videoId"]) as? String
        return id?.isEmpty == false ? id : nil
    }

    /// MUSIC_VIDEO_TYPE_ATV — композиция (официальное аудио), остальное — клипы и прочее.
    static func musicVideoType(in item: [String: Any]) -> String? {
        let typePath = ["watchEndpointMusicSupportedConfigs", "watchEndpointMusicConfig", "musicVideoType"]
        let titleRun = flexColumns(item).first?.first
        return value(item, overlayWatchPath + typePath) as? String
            ?? value(titleRun, ["navigationEndpoint", "watchEndpoint"] + typePath) as? String
            ?? value(item, ["navigationEndpoint", "watchEndpoint"] + typePath) as? String
    }

    /// Самая крупная миниатюра строки, увеличенная до 544 px.
    static func thumbnail(in item: [String: Any]) -> URL? {
        let thumbnails = value(item, ["thumbnail", "musicThumbnailRenderer", "thumbnail", "thumbnails"]) as? [[String: Any]]
        return (thumbnails?.last?["url"] as? String).flatMap(upgradeThumbnail)
    }

    /// "3:45" → 225, "1:02:03" → 3723; иначе nil.
    static func parseDuration(_ text: String) -> Int? {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count) else { return nil }
        var total = 0
        for (index, part) in parts.enumerated() {
            guard let v = Int(part), v >= 0, index == 0 || (part.count == 2 && v < 60) else { return nil }
            total = total * 60 + v
        }
        return total
    }

    /// Миниатюра lh3 нужного размера: "=w120-h120-…" → "=w544-h544-…" (её берём обложкой, см. CoverStore).
    static func upgradeThumbnail(_ url: String) -> URL? {
        resizeThumbnail(url, pixels: 544)
    }

    /// "=w<N>-h<N>" → "=w<pixels>-h<pixels>", остальные параметры ссылки как были.
    static func resizeThumbnail(_ url: String, pixels: Int) -> URL? {
        URL(string: url.replacing(#/=w\d+-h\d+/#, with: "=w\(pixels)-h\(pixels)"))
    }

    static func value(_ node: Any?, _ path: [String]) -> Any? {
        var current = node
        for key in path {
            current = (current as? [String: Any])?[key]
        }
        return current
    }
}
