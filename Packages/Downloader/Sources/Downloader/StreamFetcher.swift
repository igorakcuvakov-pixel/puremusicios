import Core
import Foundation
import Sourcing

public enum FetchError: Error, Equatable, Sendable {
    case http(Int)
    /// Получено не столько байт, сколько обещал источник (обрыв или лишнее).
    /// При лишнем приём останавливается сразу: actual — сколько пришло к этому моменту (не больше порции сверх).
    case lengthMismatch(expected: Int64, actual: Int64)
}

/// Качает поток в файл. Если размер известен, качает кусками через параметр `range=a-b`
/// (так googlevideo не режет скорость) и сверяет итоговый размер с обещанным.
/// Тело куска приходит порциями и сразу пишется в файл; прогресс — не реже, чем каждые `progressStepBytes`.
public struct StreamFetcher: Sendable {
    /// Ответ целиком (тесты, простые транспорты; DownloadQueue качает так обложку).
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    /// Ответ по частям: статус — до тела, тело — порциями по мере прихода из сети.
    public typealias StreamingTransport = @Sendable (URLRequest) async throws -> (AsyncThrowingStream<Data, Error>, URLResponse)
    public static let defaultChunkBytes: Int64 = 10 * 1024 * 1024
    /// Шаг прогресса внутри куска.
    public static let progressStepBytes: Int64 = 128 * 1024
    /// Порция, которой байты URLSession.AsyncBytes собираются в Data.
    static let pieceBytes = 64 * 1024

    let chunkBytes: Int64
    let transport: StreamingTransport

    public init(chunkBytes: Int64 = StreamFetcher.defaultChunkBytes,
                streamingTransport: @escaping StreamingTransport = StreamFetcher.urlSessionStreaming) {
        self.chunkBytes = chunkBytes
        self.transport = streamingTransport
    }

    /// Транспорт, отдающий тело целиком: оно идёт одной порцией, прогресс внутри куска не дробится.
    public init(chunkBytes: Int64 = StreamFetcher.defaultChunkBytes, transport: @escaping Transport) {
        self.init(chunkBytes: chunkBytes, streamingTransport: { request in
            let (data, response) = try await transport(request)
            return (AsyncThrowingStream { continuation in
                if !data.isEmpty { continuation.yield(data) }
                continuation.finish()
            }, response)
        })
    }

    /// Рабочий транспорт: чанки Data напрямую из `URLSessionDataDelegate` (без побайтового цикла `AsyncBytes`).
    /// Перестали читать (ошибка длины, отмена) — запрос отменяется.
    public static let urlSessionStreaming: StreamingTransport = { request in
        try await streamingSession.stream(request)
    }

    private static let streamingSession = ChunkedURLSession(configuration: .default)

    /// progress(получено, всего?) вызывается до первого запроса, внутри куска не реже чем каждые
    /// progressStepBytes и в конце каждого куска. Значения растут строго.
    @discardableResult
    public func fetch(_ stream: ResolvedStream, to destination: URL,
                      progress: @Sendable (Int64, Int64?) -> Void = { _, _ in }) async throws -> Int64 {
        let fm = FileManager.default
        try? fm.removeItem(at: destination)
        guard fm.createFile(atPath: destination.path(percentEncoded: false), contents: nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: destination.path(percentEncoded: false)])
        }
        let handle = try FileHandle(forWritingTo: destination)
        defer { try? handle.close() }
        var meter = Meter(total: stream.contentLength)
        progress(0, stream.contentLength)

        if let parts = stream.parts, !parts.isEmpty {
            try await fetchParts(parts, into: handle, meter: &meter, progress: progress)
            return meter.offset
        }
        guard let total = stream.contentLength else {
            let body = try await open(Self.request(stream.url)) { (200...299).contains($0) }
            _ = try await pump(body, into: handle, limit: nil, meter: &meter, progress: progress)
            meter.finish(progress)
            return meter.offset
        }
        while meter.offset < total {
            try Task.checkCancellation()
            let from = meter.offset
            let end = min(from + chunkBytes, total) - 1
            let received = try await getRange(stream.url, from: from, to: end, into: handle, meter: &meter,
                                              progress: progress)
            if received == 0 { break }
            meter.finish(progress)
        }
        guard meter.offset == total else { throw FetchError.lengthMismatch(expected: total, actual: meter.offset) }
        return meter.offset
    }

    /// План 30: части HLS (init.mp4 и сегменты SoundCloud) — по одной, подряд в один файл: склейка fMP4 (MP3, Ogg)
    /// читается как обычный файл. Размер заранее неизвестен — прогресс по сумме байт; отмена — между частями
    /// и внутри части; не 2xx на любой части — `FetchError.http`, недокачанный файл бросает вызывающий.
    func fetchParts(_ parts: [URL], into handle: FileHandle, meter: inout Meter,
                    progress: (Int64, Int64?) -> Void) async throws {
        for part in parts {
            try Task.checkCancellation()
            let body = try await open(Self.request(part)) { (200...299).contains($0) }
            _ = try await pump(body, into: handle, limit: nil, meter: &meter, progress: progress)
            meter.finish(progress)
        }
    }

    /// Кусок [from, to] включительно. Диапазон идёт параметром `&range=`, а не заголовком Range, и какой статус
    /// на него отвечает googlevideo (200 или 206), не подтверждено, поэтому принимаем оба. Страж один: тело ровно
    /// запрошенной длины. 200 с полным файлом больше куска (или лишние байты) не пройдёт по длине: приём
    /// останавливается на первой лишней порции, лишнее в файл не пишется.
    /// Пустое тело отдаём как есть (0): цикл в fetch сочтёт это обрывом и сверит итоговый размер.
    func getRange(_ url: URL, from: Int64, to: Int64, into handle: FileHandle, meter: inout Meter,
                  progress: (Int64, Int64?) -> Void) async throws -> Int64 {
        let body = try await open(Self.request(Self.ranged(url, from: from, to: to))) { $0 == 200 || $0 == 206 }
        let wanted = to - from + 1
        let received = try await pump(body, into: handle, limit: wanted, meter: &meter, progress: progress)
        if received != 0, received != wanted {
            throw FetchError.lengthMismatch(expected: wanted, actual: received)
        }
        return received
    }

    /// Запрос и проверка статуса до чтения тела.
    func open(_ request: URLRequest, accept: (Int) -> Bool) async throws -> AsyncThrowingStream<Data, Error> {
        let (body, response) = try await transport(request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard accept(status) else { throw FetchError.http(status) }
        return body
    }

    /// Порции тела — в файл по мере прихода; limit — сколько байт ждём от этого ответа. Возвращает, сколько пришло.
    func pump(_ body: AsyncThrowingStream<Data, Error>, into handle: FileHandle, limit: Int64?, meter: inout Meter,
              progress: (Int64, Int64?) -> Void) async throws -> Int64 {
        var received: Int64 = 0
        for try await piece in body where !piece.isEmpty {
            received += Int64(piece.count)
            if let limit, received > limit { throw FetchError.lengthMismatch(expected: limit, actual: received) }
            try handle.write(contentsOf: piece)
            meter.advance(by: Int64(piece.count), progress)
        }
        // Отменённое чтение заканчивает поток тела раньше времени: это отмена, а не «скачалось короче».
        try Task.checkCancellation()
        return received
    }

    /// Счётчик полученного: шлёт прогресс, когда с прошлого сообщения набралось progressStepBytes,
    /// и в конце куска (`finish`), если с тех пор что-то пришло.
    struct Meter {
        let total: Int64?
        private(set) var offset: Int64 = 0
        private var reported: Int64 = 0

        init(total: Int64?) { self.total = total }

        mutating func advance(by count: Int64, _ progress: (Int64, Int64?) -> Void) {
            offset += count
            if offset - reported >= StreamFetcher.progressStepBytes { report(progress) }
        }

        mutating func finish(_ progress: (Int64, Int64?) -> Void) {
            if offset != reported { report(progress) }
        }

        private mutating func report(_ progress: (Int64, Int64?) -> Void) {
            reported = offset
            progress(offset, total)
        }
    }

    /// Куки не отправляем и не принимаем: общий cookie jar не должен переносить куки YouTube (приватность).
    static func request(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpShouldHandleCookies = false
        return request
    }

    /// Добавляет range=a-b, не перекодируя остальные параметры (подпись sig/n должна остаться байт в байт).
    static func ranged(_ url: URL, from: Int64, to: Int64) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        let kept = (components.percentEncodedQueryItems ?? []).filter { $0.name != "range" }
        components.percentEncodedQueryItems = kept + [URLQueryItem(name: "range", value: "\(from)-\(to)")]
        return components.url ?? url
    }
}
