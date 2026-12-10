import Foundation

/// Файл потока в хранилище: видео YouTube и формат (itag 251/250).
public struct ByteKey: Hashable, Sendable, Codable {
    public let videoID: String
    public let itag: String

    public init(videoID: String, itag: String) {
        self.videoID = videoID
        self.itag = itag
    }

    /// Имя файла без расширения: id видео YouTube — [A-Za-z0-9_-], в имени безопасен.
    public var baseName: String { "\(videoID)-\(itag)" }
}

/// Ссылка на файл: основной хост, зеркала (тот же путь на другом хосте), точный размер (clen), срок (expire).
public struct ByteLink: Sendable, Equatable {
    public let url: URL
    public let mirrors: [URL]
    public let contentLength: Int64
    public let expires: Date?

    public init(url: URL, mirrors: [URL] = [], contentLength: Int64, expires: Date? = nil) {
        self.url = url
        self.mirrors = mirrors
        self.contentLength = contentLength
        self.expires = expires
    }
}

/// Что качать: ключ, ссылка и длительность по источнику (dur).
public struct ByteSource: Sendable, Equatable {
    public let key: ByteKey
    public let link: ByteLink
    public let durationSeconds: Double?

    public init(key: ByteKey, link: ByteLink, durationSeconds: Double?) {
        self.key = key
        self.link = link
        self.durationSeconds = durationSeconds
    }
}

/// Кто просит байты; важнее — раньше (решение 6).
public enum BytePriority: Int, Sendable, Comparable {
    case prefetch = 0
    case save = 1
    case playback = 2

    public static func < (a: BytePriority, b: BytePriority) -> Bool { a.rawValue < b.rawValue }
}

public enum ByteFetchError: Error, Equatable, Sendable {
    case http(Int)
    /// Ответ не 206 с нашим началом и clen.
    case badRange
    /// Транспорт (URLError.Code.rawValue) или обрыв тела (−1).
    case network(Int)
    /// Не записалось на диск (место, права).
    case disk
    /// Нет ссылки и нечем её добыть.
    case noLink
}

/// Ответ по частям: статус до тела, тело — порциями по мере прихода.
public typealias ByteTransport = @Sendable (URLRequest) async throws -> (AsyncThrowingStream<Data, Error>, URLResponse)
/// Свежая ссылка взамен протухшей (403, expire).
public typealias ByteRefresh = @Sendable () async throws -> ByteLink

/// Список кусков рядом с файлом (`<videoId>-<itag>.json`).
struct ByteSidecar: Codable {
    var key: ByteKey
    var length: Int64
    var ranges: ByteRanges
    var durationSeconds: Double?
    var lastUsed: Date
}
