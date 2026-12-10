import Dispatch
import Synchronization

/// Синхронная тяжёлая работа (Packer.pack, CoverStore.ingest) — не на главном потоке и не на пуле Swift Concurrency.
/// Очередь последовательная: две упаковки одновременно не идут.
enum Offload {
    static let queue = DispatchQueue(label: "plastinka.work", qos: .userInitiated)

    static func run<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result { try work() }) }
        }
    }
}

/// Флаг отмены для синхронной работы на `Offload.queue`: Task.isCancelled там не виден.
final class CancelFlag: Sendable {
    private let value = Mutex(false)
    func set() { value.withLock { $0 = true } }
    var isSet: Bool { value.withLock { $0 } }
}
