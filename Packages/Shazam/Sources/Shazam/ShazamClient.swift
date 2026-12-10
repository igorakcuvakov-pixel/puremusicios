import Foundation

/// Почему не узнали — по-русски, честно: не совпало, нет сети, сервис не ответил, микрофон.
public enum ShazamError: Error, Equatable, Sendable {
    /// Все попытки без совпадения.
    case noMatch
    /// Нет сети (авиарежим, нет связи).
    case offline
    /// Сервис ответил не так (не 2xx, не JSON) или не ответил вовремя. Строка — для лога, не для экрана.
    case service(String)
    /// Микрофон запрещён в «Настройках».
    case micDenied
    /// Микрофон не запустился или прервался (звонок, другой звук).
    case micFailed(String)

    public var message: String {
        switch self {
        case .noMatch: "Не узнал — попробуй ближе к звуку"
        case .offline: "Нет сети"
        case .service: "Сервис распознавания не ответил"
        case .micDenied: "Нет доступа к микрофону — разреши его в «Настройках»"
        case .micFailed: "Микрофон не включился — попробуй ещё раз"
        }
    }

    /// Ошибка сети URLSession → offline или service.
    public static func from(_ error: Error) -> Error {
        if error is CancellationError { return error }
        if let shazam = error as? ShazamError { return shazam }
        guard let url = error as? URLError else { return ShazamError.service("\(error)") }
        switch url.code {
        case .cancelled: return CancellationError()
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff,
             .callIsActive:
            return ShazamError.offline
        default:
            return ShazamError.service("URLError \(url.code.rawValue)")
        }
    }
}

/// Клиент распознавания: отпечаток → запрос → разбор. Сеть — шов `transport` (тесты подставляют свой ответ).
public struct ShazamClient: Sendable {
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    /// Общий, без сведений об устройстве — как у остальных запросов приложения.
    public static let userAgent = "Plastinka"

    /// Своя сессия без cookie, без кэша и без хранилища учётных данных.
    public static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 15
        return URLSession(configuration: config)
    }()

    public static let urlSession: Transport = { try await ShazamClient.session.data(for: $0) }

    let transport: Transport
    let userAgent: String
    let timezone: String?
    let now: @Sendable () -> Date

    public init(transport: @escaping Transport = ShazamClient.urlSession, userAgent: String = ShazamClient.userAgent,
                timezone: String? = nil, now: @escaping @Sendable () -> Date = { .now }) {
        self.transport = transport
        self.userAgent = userAgent
        self.timezone = timezone
        self.now = now
    }

    /// Один запрос. Совпадение или «нет совпадения»; сеть и сервис — `ShazamError.offline` / `.service`.
    public func recognize(_ signature: ShazamSignature) async throws -> ShazamOutcome {
        let request = ShazamRequest.urlRequest(signature, now: now(), userAgent: userAgent, timezone: timezone)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await transport(request)
        } catch {
            throw ShazamError.from(error)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(status) else { throw ShazamError.service("HTTP \(status)") }
        return try ShazamResponse.parse(data)
    }
}
