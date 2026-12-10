import Foundation
import Synchronization
import Testing
@testable import Core

/// Фейковый googlevideo: отдаёт `data` по заголовку Range (206 + Content-Range) порциями `piece` с паузой `delay`;
/// пишет запросы (хост, диапазон) и сколько байт отдал. status(хост, номер запроса к нему) — иной код вместо 206.
final class FakeNet: Sendable {
    struct Request: Sendable, Equatable {
        let host: String
        let range: Range<Int64>
    }

    let data: Data
    let piece: Int
    let delay: Duration
    let status: @Sendable (String, Int) -> Int?
    private let state = Mutex<(requests: [Request], served: Int)>(([], 0))

    init(_ data: Data, piece: Int = 16_384, delay: Duration = .zero,
         status: @escaping @Sendable (String, Int) -> Int? = { _, _ in nil }) {
        self.data = data
        self.piece = piece
        self.delay = delay
        self.status = status
    }

    var requests: [Request] { state.withLock { $0.requests } }
    var served: Int { state.withLock { $0.served } }

    var transport: ByteTransport {
        { [self] request in
            let header = request.value(forHTTPHeaderField: "Range") ?? ""
            let bounds = header.dropFirst("bytes=".count).split(separator: "-").compactMap { Int64($0) }
            precondition(bounds.count == 2, "запрос без Range: \(header)")
            let range = bounds[0]..<(bounds[1] + 1)
            let host = request.url?.host() ?? ""
            let nth = state.withLock { s in
                let n = s.requests.filter { $0.host == host }.count
                s.requests.append(Request(host: host, range: range))
                return n
            }
            let total = Int64(data.count)
            let end = min(range.upperBound, total)
            let code = status(host, nth) ?? 206
            let response = HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Range": "bytes \(range.lowerBound)-\(end - 1)/\(total)"])!
            let body = code == 206 ? data.subdata(in: Int(range.lowerBound)..<Int(end)) : Data()
            let (piece, delay) = (self.piece, self.delay)
            let stream = AsyncThrowingStream<Data, Error> { continuation in
                let task = Task {
                    var i = 0
                    while i < body.count {
                        if delay > .zero { try? await Task.sleep(for: delay) }
                        if Task.isCancelled {
                            continuation.finish(throwing: CancellationError())
                            return
                        }
                        let part = body.subdata(in: i..<min(i + piece, body.count))
                        self.state.withLock { $0.served += part.count }
                        continuation.yield(part)
                        i += piece
                    }
                    continuation.finish()
                }
                continuation.onTermination = { _ in task.cancel() }
            }
            return (stream, response)
        }
    }
}

/// Счётчик для @Sendable-замыканий тестов.
final class Count: Sendable {
    private let value = Mutex(0)
    func bump() { value.withLock { $0 += 1 } }
    var current: Int { value.withLock { $0 } }
}

/// Часы, которые на каждый вызов уходят на секунду вперёд (порядок lastUsed в тестах LRU).
final class StepClock: Sendable {
    private let t = Mutex(0.0)
    func now() -> Date { t.withLock { $0 += 1; return Date(timeIntervalSince1970: $0) } }
}

/// Ждать условия не дольше 5 с.
func waitUntil(_ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while !condition() {
        guard ContinuousClock.now < deadline else {
            Issue.record("не дождались")
            return
        }
        try await Task.sleep(for: .milliseconds(5))
    }
}
