import Foundation
import Core

/// Ответ целиком на запрос (URLSession в приложении, фейк в тестах).
public typealias HTTPTransport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

/// GET для новых источников: без cookie, со сроком; статус → честная ошибка.
public enum HTTPGet {
    public static let urlSession: HTTPTransport = { try await URLSession.shared.data(for: $0) }
    public static let timeoutSeconds: TimeInterval = 15

    /// userAgent — имя приложения для сервисов, которые просят представиться (LRCLIB); nil — заголовок системы.
    public static func request(_ url: URL, userAgent: String? = nil) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: timeoutSeconds)
        request.httpShouldHandleCookies = false
        if let userAgent { request.setValue(userAgent, forHTTPHeaderField: "User-Agent") }
        return request
    }

    /// Тело и статус как есть (Bandcamp сначала смотрит в тело: страница проверки на робота).
    public static func fetch(_ url: URL, userAgent: String? = nil, transport: HTTPTransport) async throws -> (Data, Int) {
        let (data, response) = try await transport(request(url, userAgent: userAgent))
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    /// 2xx — ничего; 404/410 → gone; 401/403/429 → rejected; прочее → badResponse.
    public static func check(_ status: Int, provider: Provider) throws {
        switch status {
        case 200...299: return
        case 404, 410: throw SourceAccessError.gone(provider)
        case 401, 403: throw SourceAccessError.rejected(provider, "доступ запрещён (HTTP \(status))")
        case 429: throw SourceAccessError.rejected(provider, "слишком много запросов — попробуй позже")
        default: throw SourceAccessError.badResponse(provider, "HTTP \(status)")
        }
    }

    /// Тело ответа 2xx. Транспортные ошибки (URLError) — как есть.
    public static func data(_ url: URL, provider: Provider, transport: HTTPTransport) async throws -> Data {
        let (data, status) = try await fetch(url, transport: transport)
        try check(status, provider: provider)
        return data
    }
}

/// Поля JSON новых источников: у Archive строка бывает списком, номер трека — «01» или «3/11».
enum JSONField {
    static func string(_ value: Any?) -> String? {
        if let text = value as? String { return text.isEmpty ? nil : text }
        if let list = value as? [String] { return list.first { !$0.isEmpty } }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }

    static func int(_ value: Any?) -> Int? {
        if let number = value as? Int { return number }
        if let text = value as? String { return Int(text.prefix(while: \.isNumber)) }
        return nil
    }

    /// «//host/…» (Bandcamp) → https.
    static func url(_ value: Any?) -> URL? {
        guard let text = string(value) else { return nil }
        return URL(string: text.hasPrefix("//") ? "https:" + text : text)
    }
}
