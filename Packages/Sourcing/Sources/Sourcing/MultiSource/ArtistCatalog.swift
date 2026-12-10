import Foundation
import Core

/// Исполнитель каталога источника (подсказка поля «Исполнитель» при правке трека руками).
public struct CatalogArtist: Equatable, Hashable, Sendable {
    public var provider: Provider
    /// id исполнителя в каталоге: у YouTube Music — канал UC…, у Яндекса — число, у SoundCloud — id пользователя.
    public var id: String
    public var name: String
    public var pictureURL: URL?

    public init(provider: Provider, id: String, name: String, pictureURL: URL?) {
        self.provider = provider
        self.id = id
        self.name = name
        self.pictureURL = pictureURL
    }

    /// Канал YouTube Music: по нему открывается страница исполнителя («Популярное», «Все треки», «Следить»).
    public var browseID: String? { provider == .youtube ? id : nil }
}

/// Что ответили каталоги на один запрос.
public struct ArtistCatalogResult: Equatable, Sendable {
    /// По источникам в их порядке, внутри — в порядке ответа источника; у каждого — не больше `ArtistCatalog.perSource`.
    public var artists: [CatalogArtist]
    /// Кого спрашивали.
    public var asked: [Provider]
    /// Кто не ответил (сеть, срок, отказ) — по порядку `asked`.
    public var failed: [Provider]
    /// Все сбои — «нет сети».
    public var offline: Bool

    public init(artists: [CatalogArtist], asked: [Provider], failed: [Provider], offline: Bool) {
        self.artists = artists
        self.asked = asked
        self.failed = failed
        self.offline = offline
    }

    public static let empty = ArtistCatalogResult(artists: [], asked: [], failed: [], offline: false)

    /// Спрашивали, и не ответил никто.
    public var allFailed: Bool { !asked.isEmpty && failed.count == asked.count }
}

/// Поиск исполнителей по каталогам источников — параллельно, у каждого свой срок; сбой одного не прячет остальных.
/// Какие источники спрашивать, решает вызывающий (`sources` читается на каждый запрос: настройки могли смениться).
/// Подделок нет: не ответил — так и сказано в `failed`.
public struct ArtistCatalog: Sendable {
    public struct Source: Sendable {
        public var provider: Provider
        public var search: @Sendable (String) async throws -> [CatalogArtist]

        public init(provider: Provider, search: @escaping @Sendable (String) async throws -> [CatalogArtist]) {
            self.provider = provider
            self.search = search
        }
    }

    /// Сколько исполнителей берётся у одного источника.
    public static let perSource = 5

    let sources: @Sendable () -> [Source]
    let seconds: Double

    public init(seconds: Double = 6, sources: @escaping @Sendable () -> [Source]) {
        self.seconds = seconds
        self.sources = sources
    }

    public func search(_ query: String) async -> ArtistCatalogResult {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let active = sources()
        guard !text.isEmpty, !active.isEmpty else { return .empty }
        let seconds = self.seconds
        let answers = await withTaskGroup(of: (Int, Result<[CatalogArtist], Error>).self) { group in
            for (index, source) in active.enumerated() {
                group.addTask {
                    do {
                        return (index, .success(try await Deadline.run(seconds: seconds) { try await source.search(text) }))
                    } catch {
                        return (index, .failure(error))
                    }
                }
            }
            var out: [Int: Result<[CatalogArtist], Error>] = [:]
            for await (index, result) in group { out[index] = result }
            return out
        }
        var artists: [CatalogArtist] = []
        var failed: [Provider] = []
        var offline = true
        for (index, source) in active.enumerated() {
            switch answers[index] {
            case .success(let found)?:
                var seen = Set<String>()
                artists += found.filter { !$0.name.isEmpty && seen.insert($0.id).inserted }.prefix(Self.perSource)
            case .failure(let error)?:
                failed.append(source.provider)
                offline = offline && Self.isOffline(error)
            case nil:
                failed.append(source.provider)
                offline = false
            }
        }
        return ArtistCatalogResult(artists: artists, asked: active.map(\.provider), failed: failed,
                                   offline: !failed.isEmpty && offline)
    }

    /// Сбой — «нет сети», а не отказ каталога.
    static func isOffline(_ error: Error) -> Bool {
        guard let url = error as? URLError else { return false }
        return [.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff]
            .contains(url.code)
    }
}

// MARK: - Источники

extension YouTubeSource {
    /// Исполнители YouTube Music по запросу (поиск с фильтром «Исполнители»), в порядке ответа.
    public func searchArtists(_ query: String) async throws -> [CatalogArtist] {
        try await searcher.artists(query).map {
            CatalogArtist(provider: .youtube, id: $0.browseID, name: $0.name, pictureURL: $0.thumbnailURL)
        }
    }
}

extension YandexSource {
    /// Исполнители каталога Яндекса по запросу (`/search?type=artist`), без токена, как поиск треков.
    public func searchArtists(_ query: String) async throws -> [CatalogArtist] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }
        let url = Self.url("search", query: [URLQueryItem(name: "text", value: text),
                                            URLQueryItem(name: "type", value: "artist"),
                                            URLQueryItem(name: "page", value: "0"),
                                            URLQueryItem(name: "nocorrect", value: "false")])
        return try Self.parseArtists(try await json(url, token: nil))
    }

    /// `result.artists.results`: id (число), name, cover.uri («…/%%» → 400×400). Без имени или id — пропуск.
    static func parseArtists(_ result: Any) throws -> [CatalogArtist] {
        guard let object = result as? [String: Any] else {
            throw SourceAccessError.badResponse(.yandex, "поиск не разобрался")
        }
        let items = (object["artists"] as? [String: Any])?["results"] as? [[String: Any]] ?? []
        return items.compactMap { item in
            guard let id = JSONField.string(item["id"]), let name = JSONField.string(item["name"]), !name.isEmpty
            else { return nil }
            let cover = (item["cover"] as? [String: Any])?["uri"] ?? item["ogImage"]
            return CatalogArtist(provider: .yandex, id: id, name: name, pictureURL: YandexMusicAPI.cover(cover))
        }
    }
}

extension SoundCloudSource {
    /// Авторы SoundCloud по запросу (`/search/users`), в порядке ответа; аватар — 500×500.
    public func searchArtists(_ query: String) async throws -> [CatalogArtist] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }
        return try await withKey { key in
            try Self.parseUsers(try await self.json(path: "search/users", query: [
                URLQueryItem(name: "q", value: text),
                URLQueryItem(name: "limit", value: String(ArtistCatalog.perSource * 2)),
                URLQueryItem(name: "offset", value: "0"),
                URLQueryItem(name: "linked_partitioning", value: "1"),
            ], key: key))
        }
    }

    /// `collection`: id, username, avatar_url. Не пользователь (kind ≠ user), без имени или id — пропуск.
    static func parseUsers(_ object: Any) throws -> [CatalogArtist] {
        guard let object = object as? [String: Any] else {
            throw SourceAccessError.badResponse(.soundcloud, "поиск не разобрался")
        }
        let items = object["collection"] as? [[String: Any]] ?? []
        return items.compactMap { item in
            guard (JSONField.string(item["kind"]) ?? "user") == "user", let id = JSONField.string(item["id"]),
                  let name = JSONField.string(item["username"]), !name.isEmpty else { return nil }
            let avatar = JSONField.string(item["avatar_url"]).flatMap(URL.init(string:))
            return CatalogArtist(provider: .soundcloud, id: id, name: name,
                                 pictureURL: avatar.map { SoundCloudTrack.sized($0, "t500x500") })
        }
    }
}
