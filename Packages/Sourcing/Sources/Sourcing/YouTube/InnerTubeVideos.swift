import Foundation
import Core

/// Обычные видео YouTube (не каталог YouTube Music) для группы «Видео» под песнями: концерты, каверы, редкие записи.
/// Поиск www.youtube.com клиентом WEB с фильтром «Тип: видео»; выбор и замер — план 06, «Решения», «Видео YouTube».
/// Без cookie и без данных пользователя, как поиск песен.
extension InnerTubeSearch {
    static let videosEndpoint = URL(string: "https://www.youtube.com/youtubei/v1/search?prettyPrint=false")!
    /// Фильтр «Тип: видео»: без него в выдаче ещё каналы, плейлисты и полки Shorts.
    static let videosParams = "EgIQAQ%3D%3D"
    /// Тире между артистом и названием в заголовке: дефис, короткое и длинное тире — с пробелами вокруг.
    static let titleDashes = [" - ", " – ", " — "]

    /// Видео по запросу в порядке выдачи (на странице около 20), без трансляций (у них нет длительности) и повторов.
    /// Нет сети → URLError; не 2xx или не JSON → SourceError.searchFailed. visitorData ответа не берём (мимо `send`):
    /// быстрый поток VISIONOS живёт на music.youtube.com с visitorData поиска песен, хосты не смешиваем.
    public func videos(_ query: String, limit: Int = 20) async throws -> [Candidate] {
        let (data, response) = try await transport(Self.videosRequest(query: query, date: now()))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(status) else { throw SourceError.searchFailed("HTTP \(status)") }
        return try Self.parseVideos(data, limit: limit)
    }

    /// POST веб-клиента YouTube: тот же Safari, что у поиска песен, cookie не храним, в теле — только запрос.
    static func videosRequest(query: String, date: Date) -> URLRequest {
        var request = URLRequest(url: videosEndpoint, timeoutInterval: 8)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false // не копим cookie/идентификатор YouTube между запросами
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
                         forHTTPHeaderField: "User-Agent")
        let client: [String: Any] = ["clientName": "WEB", "clientVersion": webClientVersion(date), "hl": "ru"]
        let body: [String: Any] = ["context": ["client": client], "query": query, "params": videosParams]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return request
    }

    /// "2.YYYYMMDD.00.00" по дате UTC, как у веб-клиента YouTube.
    static func webClientVersion(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "2.%04d%02d%02d.00.00", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// Все `videoRenderer` ответа в порядке выдачи → кандидаты, не больше limit; повторы id пропускаются.
    static func parseVideos(_ data: Data, limit: Int) throws -> [Candidate] {
        var renderers: [[String: Any]] = []
        collect("videoRenderer", in: try json(data), into: &renderers)
        var seen = Set<String>()
        var result: [Candidate] = []
        for renderer in renderers {
            guard let candidate = video(from: renderer), seen.insert(candidate.providerID).inserted else { continue }
            result.append(candidate)
            if result.count == limit { break }
        }
        return result
    }

    /// Строка видео: заголовок «Артист - Название» → артист и название (`splitTitle`), иначе заголовок целиком,
    /// а артист — канал. Без id, заголовка или длительности (трансляция) — nil: файла у трансляции нет.
    static func video(from renderer: [String: Any]) -> Candidate? {
        guard let id = renderer["videoId"] as? String, !id.isEmpty,
              let heading = text(value(renderer, ["title", "runs"]) as? [[String: Any]]),
              let length = value(renderer, ["lengthText", "simpleText"]) as? String
                ?? text(value(renderer, ["lengthText", "runs"]) as? [[String: Any]]),
              let seconds = parseDuration(length) else { return nil }
        let channel = text(value(renderer, ["ownerText", "runs"]) as? [[String: Any]])
            ?? text(value(renderer, ["longBylineText", "runs"]) as? [[String: Any]])
        let parts = splitTitle(heading, channel: channel)
        return Candidate(provider: .youtube, providerID: id, title: parts.title, artist: parts.artist, album: nil,
                         durationSeconds: seconds, thumbnailURL: bestThumbnail(in: renderer))
    }

    /// «Radiohead - Creep (Live)» → название «Creep (Live)», артист «Radiohead»: по самому левому тире из `titleDashes`.
    /// Тире нет или по одну его сторону пусто — заголовок целиком, артист — канал.
    static func splitTitle(_ heading: String, channel: String?) -> (title: String, artist: String?) {
        let dash = titleDashes.compactMap { heading.range(of: $0) }.min { $0.lowerBound < $1.lowerBound }
        if let dash {
            let artist = heading[..<dash.lowerBound].trimmingCharacters(in: .whitespaces)
            let title = heading[dash.upperBound...].trimmingCharacters(in: .whitespaces)
            if !artist.isEmpty && !title.isEmpty { return (title, artist) }
        }
        return (heading, channel)
    }

    /// Самая широкая миниатюра (hq720, иначе hqdefault). Ссылка как есть: её параметры подписаны под размер.
    static func bestThumbnail(in renderer: [String: Any]) -> URL? {
        let thumbnails = value(renderer, ["thumbnail", "thumbnails"]) as? [[String: Any]] ?? []
        let widest = thumbnails.max { ($0["width"] as? Int ?? 0) < ($1["width"] as? Int ?? 0) }
        return (widest?["url"] as? String).flatMap { URL(string: $0) }
    }
}

extension YouTubeSource {
    /// Обычные видео YouTube для группы «Видео» (`VideoSearch`). Поток и сохранение — тем же путём, что у песен
    /// (VISIONOS, YouTubeKit, кэш ссылок).
    public func videos(_ query: String) async throws -> [Candidate] {
        try await searcher.videos(query)
    }
}
