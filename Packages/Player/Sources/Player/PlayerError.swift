import Foundation

/// Ошибка воспроизведения трека. Пользователь видит причину по-русски (`message`).
public enum PlayerError: Error, Equatable, Sendable {
    /// Файла трека нет на диске.
    case missingFile(trackID: String)
    /// Файл есть, но AVFoundation не может его проиграть (битый, нет аудиодорожки, обрыв чтения).
    case unplayable(trackID: String)
    /// Поток для прослушки не играет. network — сетевой сбой (YouTube недоступен: сеть или VPN),
    /// иначе — сам поток (ссылка устарела, формат и т. п.). id — StreamItem.id.
    case streamFailed(id: String, network: Bool)
    /// Ссылку потока очереди добыть не вышло; reason — причина по-русски от приложения (слова прослушки).
    case streamUnavailable(id: String, reason: String)

    public var trackID: String {
        switch self {
        case .missingFile(let id), .unplayable(let id), .streamFailed(let id, _), .streamUnavailable(let id, _): id
        }
    }

    public var message: String {
        switch self {
        case .missingFile: "Файл трека не найден"
        case .unplayable: "Трек не воспроизводится"
        case .streamFailed(_, network: true): "YouTube не отвечает — проверь сеть или VPN"
        case .streamFailed(_, network: false): "Поток не воспроизводится"
        case .streamUnavailable(_, let reason): reason
        }
    }

    /// Сбой потока: сетевой, если в цепочке NSUnderlyingErrorKey есть ошибка NSURLErrorDomain
    /// (AVFoundation заворачивает сетевые сбои в свои -11800 и т. п.).
    static func stream(id: String, error: Error?) -> PlayerError {
        var current = error.map { $0 as NSError }
        var depth = 0
        while let e = current, depth < 8 {
            if e.domain == NSURLErrorDomain { return .streamFailed(id: id, network: true) }
            current = e.userInfo[NSUnderlyingErrorKey] as? NSError
            depth += 1
        }
        return .streamFailed(id: id, network: false)
    }
}
