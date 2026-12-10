import Foundation

/// Запрос распознавания: POST отпечатка на неофициальный адрес приложения Shazam (`amp.shazam.com/discovery/v5/…/tag`),
/// как его зовут открытые реализации. Приватность: в теле только отпечаток, его длительность и время запроса — без
/// геолокации и часового пояса; в пути — два случайных UUID на каждый запрос (у Shazam это id тега и сессии);
/// без cookie; User-Agent общий («Plastinka»), без сведений об устройстве.
public enum ShazamRequest {
    public static let host = "amp.shazam.com"
    /// Параметры, с которыми ответ содержит трек целиком (как у SongRec и shazamio).
    static let query: [URLQueryItem] = [
        URLQueryItem(name: "sync", value: "true"),
        URLQueryItem(name: "webv3", value: "true"),
        URLQueryItem(name: "sampling", value: "true"),
        URLQueryItem(name: "connected", value: ""),
        URLQueryItem(name: "shazamapiversion", value: "v3"),
        URLQueryItem(name: "sharehub", value: "true"),
        URLQueryItem(name: "hubv5minorversion", value: "v5.1"),
        URLQueryItem(name: "hidelb", value: "true"),
        URLQueryItem(name: "video", value: "v3"),
    ]

    /// `…/discovery/v5/en/US/iphone/-/tag/<UUID В ВЕРХНЕМ>/<uuid в нижнем>?…`. Язык ответа — английский: по нему
    /// разбираются подписи разделов («Album», «Released»); названия и исполнители приходят как в каталоге.
    public static func url(tag: UUID, session: UUID) -> URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.path = "/discovery/v5/en/US/iphone/-/tag/\(tag.uuidString.uppercased())/\(session.uuidString.lowercased())"
        components.queryItems = query
        return components.url!
    }

    /// Тело: `{"signature": {"uri", "samplems"}, "timestamp", "context": {}}`. Часовой пояс — только если его
    /// передали (`timezone`): сервис отвечает и без него.
    public static func body(_ signature: ShazamSignature, now: Date, timezone: String? = nil) -> Data {
        let timestamp = Int(now.timeIntervalSince1970 * 1000)
        var body: [String: Any] = [
            "signature": ["uri": signature.dataURI(), "samplems": signature.durationMs] as [String: Any],
            "timestamp": timestamp,
            "context": [String: Any](),
        ]
        if let timezone { body["timezone"] = timezone }
        // Ключи по алфавиту: тело одного отпечатка в одно время — одинаковые байты (тесты, отладка).
        return (try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])) ?? Data()
    }

    /// Готовый запрос: POST JSON, без cookie и кэша, срок 15 с.
    public static func urlRequest(_ signature: ShazamSignature, now: Date, tag: UUID = UUID(), session: UUID = UUID(),
                                  userAgent: String, timezone: String? = nil) -> URLRequest {
        var request = URLRequest(url: url(tag: tag, session: session), cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: 15)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("en_US", forHTTPHeaderField: "Content-Language")
        request.httpBody = body(signature, now: now, timezone: timezone)
        return request
    }
}
