import Foundation

/// Релиз исполнителя в каталоге Deezer: точная дата выхода (у YouTube Music — только год).
public struct DeezerRelease: Equatable, Sendable {
    public var title: String
    /// «yyyy-MM-dd».
    public var releaseDate: String
    /// "album" / "single" / "ep" / "compile".
    public var recordType: String?

    public init(title: String, releaseDate: String, recordType: String?) {
        self.title = title
        self.releaseDate = releaseDate
        self.recordType = recordType
    }
}

/// План 20: точные даты новых релизов из Deezer (`search/artist` → `artist/{id}/albums`). Тот же транспорт и срок,
/// что у поиска метаданных: без cookie, User-Agent «Plastinka».
extension MetadataLookup {
    /// Релизы исполнителя по имени. Исполнитель — нормализованное имя целиком; не нашёлся — пусто (дат не будет).
    public func deezerReleases(artist: String) async throws -> [DeezerRelease] {
        let search = Self.url("https://api.deezer.com/search/artist", [("q", artist), ("limit", "10")])
        let artists = try Self.parseDeezerArtists(await within { try await self.get(search) })
        let wanted = Matcher.normalize(artist)
        guard !wanted.isEmpty, let id = artists.first(where: { Matcher.normalize($0.name) == wanted })?.id else {
            return []
        }
        let albums = Self.url("https://api.deezer.com/artist/\(id)/albums", [("limit", "100")])
        return try Self.parseDeezerReleases(await within { try await self.get(albums) })
    }

    static func parseDeezerArtists(_ data: Data) throws -> [(id: Int, name: String)] {
        try deezerData(data).compactMap { item in
            guard let id = item["id"] as? Int, let name = item["name"] as? String else { return nil }
            return (id, name)
        }
    }

    static func parseDeezerReleases(_ data: Data) throws -> [DeezerRelease] {
        try deezerData(data).compactMap { item in
            guard let title = item["title"] as? String, let date = item["release_date"] as? String,
                  ReleaseDateMatch.isDate(date) else { return nil }
            return DeezerRelease(title: title, releaseDate: date, recordType: item["record_type"] as? String)
        }
    }

    /// `{"data": [...]}`; ответ-ошибка Deezer (`{"error": …}` со статусом 200) — сбой разбора.
    private static func deezerData(_ data: Data) throws -> [[String: Any]] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = object["data"] as? [[String: Any]] else { throw LookupError.malformed }
        return items
    }
}

/// Сопоставление релиза YouTube Music с датой Deezer: нормализованное название целиком и тот же год.
public enum ReleaseDateMatch {
    /// Точная дата релиза или nil (тогда честно показываем год). Год YouTube известен — год даты обязан совпасть:
    /// переиздание с тем же названием не выдаёт свою дату за дату нового релиза.
    public static func date(title: String, year: Int?, in releases: [DeezerRelease]) -> String? {
        let wanted = normalized(title)
        guard !wanted.isEmpty else { return nil }
        let matches = releases.filter { normalized($0.title) == wanted }
        let fitting = matches.filter { release in
            guard let year else { return true }
            return Int(release.releaseDate.prefix(4)) == year
        }
        // Несколько изданий одного года — самое раннее (дата выхода, а не переиздания).
        return fitting.map(\.releaseDate).min()
    }

    /// Регистр, ё/е, пунктуация; хвосты « - Single» / « - EP» каталогов отброшены.
    public static func normalized(_ title: String) -> String {
        var text = title
        for suffix in [" - single", " - ep", " (single)", " [single]"] where text.lowercased().hasSuffix(suffix) {
            text = String(text.dropLast(suffix.count))
        }
        return Matcher.normalize(text)
    }

    /// «yyyy-MM-dd» с ненулевыми месяцем и днём (у Deezer бывает «0000-00-00»).
    static func isDate(_ text: String) -> Bool {
        let parts = text.split(separator: "-")
        guard parts.count == 3, parts[0].count == 4, let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2])
        else { return false }
        return y > 1900 && (1...12).contains(m) && (1...31).contains(d)
    }
}
