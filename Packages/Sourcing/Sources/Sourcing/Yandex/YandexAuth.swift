import Foundation

/// Почему Яндекс не отдал библиотеку — одной фразой по-русски. Токена в тексте нет никогда.
public enum YandexError: Error, Equatable, Sendable {
    /// Токена нет: не входили или вышли.
    case signedOut
    /// 401 (или 403 на аккаунте, или аккаунт без uid): токен истёк или отозван.
    case unauthorized
    /// Прочий не-2xx; step — что забиралось («плейлист «Дорога»»).
    case http(status: Int, step: String)
    /// Не JSON или не та форма — API, похоже, изменилось.
    case badResponse(step: String)

    public var messageRU: String {
        switch self {
        case .signedOut: "Сначала войди в Яндекс"
        case .unauthorized: "Вход в Яндекс истёк или отозван — войди снова"
        case .http(let status, let step): "Яндекс Музыка ответила ошибкой \(status) (\(step)) — попробуй позже"
        case .badResponse(let step): "Яндекс Музыка ответила непонятно (\(step)) — похоже, API изменилось"
        }
    }
}

/// Вход implicit flow с client_id официального Android-приложения Яндекс Музыки (публичный; тот же адрес у
/// MarshalX/yandex-music-token и сторонних клиентов). Яндекс перенаправляет на music.yandex.ru с токеном во фрагменте —
/// окно входа перехватывает этот адрес и не открывает его.
public enum YandexOAuth {
    public static let clientID = "23cabbbdc6cd418abb4b39c32c41195d"
    public static let authorizeURL = URL(string: "https://oauth.yandex.ru/authorize?response_type=token&client_id=\(clientID)")!

    /// Редирект → токен: только https на music.yandex.* или oauth.yandex.*, access_token во фрагменте или запросе.
    public static func token(fromRedirect url: URL) -> String? {
        guard isYandex(url), let token = fields(url)["access_token"], !token.isEmpty else { return nil }
        return token
    }

    /// Пользователь отказал на странице Яндекса (`error=access_denied`).
    public static func isDenied(_ url: URL) -> Bool {
        isYandex(url) && fields(url)["error"] != nil
    }

    static func isYandex(_ url: URL) -> Bool {
        let host = url.host() ?? ""
        return url.scheme == "https" && (host.hasPrefix("music.yandex.") || host.hasPrefix("oauth.yandex."))
    }

    /// "a=1&b=2" из фрагмента и запроса.
    static func fields(_ url: URL) -> [String: String] {
        let raw = [url.fragment(percentEncoded: true), url.query(percentEncoded: true)].compactMap { $0 }
            .joined(separator: "&")
        var result: [String: String] = [:]
        for pair in raw.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            result[parts[0]] = parts[1].removingPercentEncoding ?? parts[1]
        }
        return result
    }
}
