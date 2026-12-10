import Foundation
import Core

/// Неофициальное API Яндекс Музыки (api.music.yandex.net) — те же запросы, что у Android-приложения; формы ответов —
/// по MarshalX/yandex-music-api и acherkashin/yandex-music-open-api. Только чтение, без cookie. Токен — только в
/// заголовке Authorization: ни в URL, ни в ошибках, ни в логах.
public struct YandexMusicAPI: Sendable {
    public static let base = URL(string: "https://api.music.yandex.net")!
    public static let trackBatch = 100
    /// Так API отвечает как Android-приложению (HEADERS у MarshalX); его же шлёт источник звука (план 29).
    public static let clientHeader = "YandexMusicAndroid/24023621"
    /// kind плейлиста «Мне нравится»: его треки — лайки, плейлистом он не импортируется.
    static let likedKind = 3

    let token: String
    let transport: HTTPTransport

    public init(token: String, transport: @escaping HTTPTransport = HTTPGet.urlSession) {
        self.token = token
        self.transport = transport
    }

    // MARK: - Запросы

    public func account() async throws -> YandexAccount {
        let step = "аккаунт"
        let result: Any
        do {
            result = try await get("account/status", step: step)
        } catch YandexError.http(status: 403, step: _) {
            throw YandexError.unauthorized
        }
        guard let status = result as? [String: Any], let account = status["account"] as? [String: Any] else {
            throw YandexError.badResponse(step: step)
        }
        // Аккаунт без uid — запрос прошёл анонимно: токен не принят.
        guard let uid = JSONField.string(account["uid"]) else { throw YandexError.unauthorized }
        // План 29: Плюс решает, отдаст ли Яндекс полный файл или только отрывок.
        let plus = (status["plus"] as? [String: Any])?["hasPlus"] as? Bool
        return YandexAccount(uid: uid, login: JSONField.string(account["login"]) ?? uid, hasPlus: plus)
    }

    public func likedTracks(uid: String) async throws -> [YandexTrackRef] {
        try await trackList("users/\(uid)/likes/tracks", step: "«Мне нравится»")
    }

    public func dislikedTracks(uid: String) async throws -> [YandexTrackRef] {
        try await trackList("users/\(uid)/dislikes/tracks", step: "дизлайки")
    }

    /// Карточки пачками по 100: `track-ids=<id>:<albumId>` повтором ключа.
    public func tracks(_ refs: [YandexTrackRef]) async throws -> [YandexTrack] {
        let step = "карточки треков"
        var cards: [YandexTrack] = []
        for start in stride(from: 0, to: refs.count, by: Self.trackBatch) {
            let batch = refs[start..<min(start + Self.trackBatch, refs.count)]
            let form = batch.map { ("track-ids", $0.requestID) } + [("with-positions", "true")]
            guard let items = try await post("tracks", form: form, step: step) as? [[String: Any]] else {
                throw YandexError.badResponse(step: step)
            }
            cards += items.compactMap(Self.track)
        }
        return cards
    }

    /// Свои плейлисты без «Мне нравится».
    public func ownPlaylists(uid: String) async throws -> [YandexPlaylistRef] {
        let step = "список плейлистов"
        guard let items = try await get("users/\(uid)/playlists/list", step: step) as? [[String: Any]] else {
            throw YandexError.badResponse(step: step)
        }
        return items.compactMap { Self.playlistRef($0, own: true) }.filter { $0.kind != Self.likedKind }
    }

    public func likedPlaylists(uid: String) async throws -> [YandexPlaylistRef] {
        let step = "лайкнутые плейлисты"
        guard let items = try await get("users/\(uid)/likes/playlists", step: step) as? [[String: Any]] else {
            throw YandexError.badResponse(step: step)
        }
        return items.compactMap { ($0["playlist"] as? [String: Any]).flatMap { Self.playlistRef($0, own: false) } }
    }

    /// Плейлист с треками по порядку и карточками, которые пришли внутри.
    public func playlist(_ ref: YandexPlaylistRef) async throws -> (YandexPlaylist, [YandexTrack]) {
        let step = "плейлист «\(ref.title)»"
        guard let object = try await get("users/\(ref.ownerUID)/playlists/\(ref.kind)", step: step)
                as? [String: Any] else { throw YandexError.badResponse(step: step) }
        var items: [YandexTrackRef] = []
        var cards: [YandexTrack] = []
        for item in object["tracks"] as? [[String: Any]] ?? [] {
            let card = (item["track"] as? [String: Any]).flatMap(Self.track)
            guard let id = JSONField.string(item["id"]) ?? card?.id else { continue }
            items.append(YandexTrackRef(id: id, albumID: JSONField.string(item["albumId"]) ?? card?.albumID,
                                        addedAt: Self.date(item["timestamp"])))
            if let card { cards.append(card) }
        }
        return (YandexPlaylist(ref: ref, items: items), cards)
    }

    public func likedAlbums(uid: String) async throws -> [YandexMark] {
        try await marks("users/\(uid)/likes/albums", query: [URLQueryItem(name: "rich", value: "true")],
                        key: "album", kind: .album, step: "лайкнутые альбомы")
    }

    public func likedArtists(uid: String) async throws -> [YandexMark] {
        try await marks("users/\(uid)/likes/artists", query: [URLQueryItem(name: "with-timestamps", value: "true")],
                        key: "artist", kind: .artist, step: "лайкнутые исполнители")
    }

    /// Всё для импорта. progress — шаг по-русски для экрана.
    public func library(progress: @Sendable (String) -> Void = { _ in }) async throws -> YandexLibrary {
        progress("Проверяю вход")
        let owner = try await self.account()
        progress("Забираю «Мне нравится»")
        let liked = try await likedTracks(uid: owner.uid)
        progress("Забираю дизлайки")
        let disliked = try await dislikedTracks(uid: owner.uid)
        progress("Забираю плейлисты")
        let own = try await ownPlaylists(uid: owner.uid)
        let ownKeys = Set(own.map(\.key))
        let foreign = try await likedPlaylists(uid: owner.uid).filter { !ownKeys.contains($0.key) }
        let refs = own + foreign
        var lists: [YandexPlaylist] = []
        var cards: [String: YandexTrack] = [:]
        var skipped: [String] = []
        for (index, ref) in refs.enumerated() {
            progress("Плейлист \(index + 1) из \(refs.count): «\(ref.title)»")
            do {
                let (list, embedded) = try await self.playlist(ref)
                lists.append(list)
                for card in embedded { cards[card.id] = card }
            } catch let error as YandexError where error != .unauthorized {
                skipped.append(ref.title)                      // чужой приватный, удалённый — назовём в итоге
            }
        }
        progress("Забираю карточки треков")
        var order: [YandexTrackRef] = []
        var seen = Set<String>()
        for ref in liked + lists.flatMap(\.items) + disliked where seen.insert(ref.id).inserted { order.append(ref) }
        for card in try await tracks(order.filter { cards[$0.id] == nil }) { cards[card.id] = card }
        progress("Забираю лайкнутые альбомы и исполнителей")
        let albums = try await likedAlbums(uid: owner.uid)
        let artists = try await likedArtists(uid: owner.uid)
        let listed = Set((liked + lists.flatMap(\.items)).map(\.id))
        let kept = order.compactMap { listed.contains($0.id) ? cards[$0.id] : nil }
        let known = Set(kept.map(\.id))
        let dislikes = disliked.compactMap { ref -> YandexMark? in
            guard let card = cards[ref.id] else { return nil }
            return YandexMark(kind: .dislike, yandexID: ref.id, title: card.displayTitle,
                              artist: card.artistLine.isEmpty ? nil : card.artistLine, coverURL: card.coverURL,
                              at: ref.addedAt)
        }
        return YandexLibrary(
            account: owner, tracks: kept, liked: liked.filter { known.contains($0.id) },
            playlists: lists.map { YandexPlaylist(ref: $0.ref, items: $0.items.filter { known.contains($0.id) }) },
            marks: albums + artists + dislikes, skippedPlaylists: skipped)
    }

    // MARK: - Сеть

    func get(_ path: String, query: [URLQueryItem] = [], step: String) async throws -> Any {
        var components = URLComponents(url: Self.base.appending(path: path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        return try await call(URLRequest(url: components.url!, timeoutInterval: HTTPGet.timeoutSeconds), step: step)
    }

    func post(_ path: String, form: [(String, String)], step: String) async throws -> Any {
        var request = URLRequest(url: Self.base.appending(path: path), timeoutInterval: HTTPGet.timeoutSeconds)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.formBody(form)
        return try await call(request, step: step)
    }

    /// Заголовки, без cookie → `result`. 401 → unauthorized; прочие не-2xx → http; без result → badResponse.
    func call(_ request: URLRequest, step: String) async throws -> Any {
        var request = request
        request.httpShouldHandleCookies = false
        request.setValue("OAuth \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(Self.clientHeader, forHTTPHeaderField: "X-Yandex-Music-Client")
        request.setValue("ru", forHTTPHeaderField: "Accept-Language")
        request.setValue("Plastinka", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await transport(request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { throw YandexError.unauthorized }
        guard (200...299).contains(status) else { throw YandexError.http(status: status, step: step) }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = object["result"] else { throw YandexError.badResponse(step: step) }
        return result
    }

    // MARK: - Разбор

    func trackList(_ path: String, step: String) async throws -> [YandexTrackRef] {
        guard let library = (try await get(path, step: step) as? [String: Any])?["library"] as? [String: Any],
              let items = library["tracks"] as? [[String: Any]] else { throw YandexError.badResponse(step: step) }
        let refs = items.compactMap { item -> YandexTrackRef? in
            guard let id = JSONField.string(item["id"]) else { return nil }
            return YandexTrackRef(id: id, albumID: JSONField.string(item["albumId"]), addedAt: Self.date(item["timestamp"]))
        }
        // Свежие первыми; без даты — в конце, порядок сервера.
        return refs.enumerated().sorted { a, b in
            switch (a.element.addedAt, b.element.addedAt) {
            case let (x?, y?) where x != y: x > y
            case (_?, nil): true
            case (nil, _?): false
            default: a.offset < b.offset
            }
        }.map(\.element)
    }

    func marks(_ path: String, query: [URLQueryItem], key: String, kind: YandexMark.Kind,
               step: String) async throws -> [YandexMark] {
        guard let items = try await get(path, query: query, step: step) as? [[String: Any]] else {
            throw YandexError.badResponse(step: step)
        }
        return items.compactMap { item in
            let object = item[key] as? [String: Any] ?? item
            guard let id = JSONField.string(object["id"]),
                  let title = JSONField.string(object["title"]) ?? JSONField.string(object["name"]) else { return nil }
            let artist = (object["artists"] as? [[String: Any]])?.compactMap { JSONField.string($0["name"]) }
                .joined(separator: ", ")
            return YandexMark(kind: kind, yandexID: id, title: title, artist: artist?.isEmpty == false ? artist : nil,
                              coverURL: Self.cover(object["coverUri"]) ?? Self.cover((object["cover"] as? [String: Any])?["uri"]),
                              at: Self.date(item["timestamp"]))
        }
    }

    static func track(_ item: [String: Any]) -> YandexTrack? {
        guard let id = JSONField.string(item["id"]), let title = JSONField.string(item["title"]) else { return nil }
        let album = (item["albums"] as? [[String: Any]])?.first
        return YandexTrack(
            id: id, albumID: album.flatMap { JSONField.string($0["id"]) }, title: title,
            version: JSONField.string(item["version"]),
            artists: (item["artists"] as? [[String: Any]] ?? []).compactMap { JSONField.string($0["name"]) },
            albumTitle: album.flatMap { JSONField.string($0["title"]) }, year: album.flatMap { JSONField.int($0["year"]) },
            durationMs: JSONField.int(item["durationMs"]) ?? 0,
            coverURL: cover(item["coverUri"]) ?? album.flatMap { cover($0["coverUri"]) })
    }

    static func playlistRef(_ item: [String: Any], own: Bool) -> YandexPlaylistRef? {
        guard let kind = JSONField.int(item["kind"]), let title = JSONField.string(item["title"]),
              let owner = JSONField.string(item["uid"]) ?? JSONField.string((item["owner"] as? [String: Any])?["uid"])
        else { return nil }
        return YandexPlaylistRef(ownerUID: owner, kind: kind, title: title, isOwn: own)
    }

    /// "avatars.yandex.net/…/%%" → https://…/400x400.
    static func cover(_ value: Any?) -> URL? {
        guard let uri = value as? String, !uri.isEmpty else { return nil }
        return URL(string: "https://" + uri.replacingOccurrences(of: "%%", with: "400x400"))
    }

    private static let isoPlain = Date.ISO8601FormatStyle()
    private static let isoFractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    /// "2026-11-30T20:15:03+00:00", с долями секунды или без.
    static func date(_ value: Any?) -> Date? {
        guard let text = value as? String else { return nil }
        return (try? isoPlain.parse(text)) ?? (try? isoFractional.parse(text))
    }

    static func formBody(_ fields: [(String, String)]) -> Data {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        return Data(fields.map { key, value in
            "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value)"
        }.joined(separator: "&").utf8)
    }
}
