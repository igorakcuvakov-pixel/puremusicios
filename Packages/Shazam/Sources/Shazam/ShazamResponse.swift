import Foundation

/// Узнанная песня: что сказал сервис распознавания.
public struct ShazamMatch: Equatable, Hashable, Sendable {
    public var title: String
    /// Исполнитель как его пишет каталог (`subtitle`): бывает «A & B» или «A feat. B».
    public var artist: String
    public var album: String?
    public var year: Int?
    /// Обложка (большая, если есть: `coverarthq`).
    public var coverURL: URL?
    public var isrc: String?
    public var appleMusicURL: URL?
    /// Страница трека на shazam.com.
    public var shazamURL: URL?
    /// Ключ трека в каталоге Shazam.
    public var key: String?
    public var genre: String?
    /// С какой секунды трека совпал отпечаток.
    public var offsetSeconds: Double?

    public init(title: String, artist: String, album: String? = nil, year: Int? = nil, coverURL: URL? = nil,
                isrc: String? = nil, appleMusicURL: URL? = nil, shazamURL: URL? = nil, key: String? = nil,
                genre: String? = nil, offsetSeconds: Double? = nil) {
        self.title = title
        self.artist = artist
        self.album = album
        self.year = year
        self.coverURL = coverURL
        self.isrc = isrc
        self.appleMusicURL = appleMusicURL
        self.shazamURL = shazamURL
        self.key = key
        self.genre = genre
        self.offsetSeconds = offsetSeconds
    }
}

/// Итог одного запроса.
public enum ShazamOutcome: Equatable, Sendable {
    /// Совпадение. doubtful — первое совпадение стоит особняком: у остальных (≥ 3) одно общее смещение, а у него другое.
    /// Так бывает на коротком куске, когда первым выходит микс или ремикс с этим же фрагментом (живая проверка: 4 с
    /// «Never Gonna Give You Up» → DJ-трек со смещением 420 с, остальные шесть — оригинал на 39 с).
    case match(ShazamMatch, doubtful: Bool = false)
    /// Совпадений нет (`matches: []`). retryMs — через сколько сервис советует спросить ещё (если сказал).
    case noMatch(retryMs: Int?)
}

/// Разбор ответа `discovery/v5/…/tag`: `matches[0].offset`, трек — `track` (title, subtitle, images, isrc, hub,
/// sections[type=SONG].metadata «Album» / «Released», genres.primary, url, key).
public enum ShazamResponse {
    public static func parse(_ data: Data) throws -> ShazamOutcome {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw ShazamError.service("ответ не JSON")
        }
        guard let matches = root["matches"] as? [[String: Any]] else {
            throw ShazamError.service("в ответе нет matches")
        }
        guard !matches.isEmpty, let track = root["track"] as? [String: Any],
              let title = (track["title"] as? String)?.trimmed, !title.isEmpty else {
            return .noMatch(retryMs: root["retryms"] as? Int)
        }
        var match = ShazamMatch(title: title, artist: (track["subtitle"] as? String)?.trimmed ?? "")
        let offsets = matches.map { ($0["offset"] as? NSNumber)?.doubleValue }
        match.offsetSeconds = offsets[0]
        match.key = track["key"] as? String
        match.isrc = (track["isrc"] as? String)?.trimmed.nonEmpty
        match.shazamURL = url(track["url"])
        if let images = track["images"] as? [String: Any] {
            match.coverURL = url(images["coverarthq"]) ?? url(images["coverart"])
        }
        if let genres = track["genres"] as? [String: Any] {
            match.genre = (genres["primary"] as? String)?.trimmed.nonEmpty
        }
        let sections = track["sections"] as? [[String: Any]] ?? []
        let song = sections.first { ($0["type"] as? String) == "SONG" }
        for item in song?["metadata"] as? [[String: Any]] ?? [] {
            guard let text = (item["text"] as? String)?.trimmed.nonEmpty else { continue }
            switch item["title"] as? String {
            case "Album": match.album = text
            case "Released": match.year = year(text)
            default: break
            }
        }
        match.appleMusicURL = appleMusic(track["hub"] as? [String: Any])
        return .match(match, doubtful: isDoubtful(offsets))
    }

    /// Первое совпадение особняком: среди остальных есть группа ≥ 3 с одним смещением (±1 с), а первое от неё дальше 2 с.
    static func isDoubtful(_ offsets: [Double?]) -> Bool {
        guard let top = offsets.first ?? nil else { return false }
        let others = offsets.dropFirst().compactMap { $0 }
        var best: (count: Int, center: Double) = (0, 0)
        for o in others {
            let group = others.filter { abs($0 - o) <= 1 }
            if group.count > best.count { best = (group.count, group.reduce(0, +) / Double(group.count)) }
        }
        return best.count >= 3 && abs(top - best.center) > 2
    }

    /// Ссылка Apple Music: действия хаба и его вариантов, первая на music.apple.com.
    static func appleMusic(_ hub: [String: Any]?) -> URL? {
        guard let hub else { return nil }
        var actions = hub["actions"] as? [[String: Any]] ?? []
        for option in hub["options"] as? [[String: Any]] ?? [] {
            actions += option["actions"] as? [[String: Any]] ?? []
        }
        for provider in hub["providers"] as? [[String: Any]] ?? [] {
            actions += provider["actions"] as? [[String: Any]] ?? []
        }
        guard let link = actions.lazy.compactMap({ url($0["uri"]) })
            .first(where: { $0.host()?.hasSuffix("music.apple.com") == true }),
              var components = URLComponents(url: link, resolvingAgainstBaseURL: false) else { return nil }
        // Метки партнёрской программы и id сессии Shazam (mttn…, itsct, app) не храним: только трек (`i`).
        components.queryItems = components.queryItems?.filter { $0.name == "i" }
        if components.queryItems?.isEmpty == true { components.queryItems = nil }
        return components.url
    }

    static func url(_ value: Any?) -> URL? {
        guard let text = (value as? String)?.trimmed, !text.isEmpty, let url = URL(string: text),
              url.scheme == "https" || url.scheme == "http" else { return nil }
        return url
    }

    /// «2011», «1997-05-21» → год.
    static func year(_ text: String) -> Int? {
        let digits = text.prefix(4)
        guard digits.count == 4, let year = Int(digits), (1800...2200).contains(year) else { return nil }
        return year
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var nonEmpty: String? { isEmpty ? nil : self }
}
