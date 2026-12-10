import Foundation
import Synchronization

/// Жёсткий срок на операцию источника: YouTubeKit на устройстве бывал молча зависшим.
public enum Deadline {
    /// Гонка операции, таймера и отмены вызывающего на неструктурных задачах. Кто первый, тот и ответил:
    /// операция — её результатом, таймер — URLError.timedOut (дальше это «проверь сеть или VPN»),
    /// отмена вызывающего — CancellationError. Проигравшую операцию отменяем и бросаем; таймер гасится,
    /// чтобы не спать до конца срока. Зависшую операцию, которая отмену не слышит, освободить нельзя:
    /// она остаётся висеть, это принято — вызывающего она уже не держит.
    public static func run<T: Sendable>(seconds: Double,
                                        _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
        let gate = Gate<T>()
        let work = Task {
            do { gate.resume(.success(try await operation())) } catch { gate.resume(.failure(error)) }
        }
        let timer = Task {
            try? await Task.sleep(for: .seconds(seconds))
            if gate.resume(.failure(URLError(.timedOut))) { work.cancel() }
        }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { gate.arm($0) }
        } onCancel: {
            if gate.resume(.failure(CancellationError())) { work.cancel() }
        }
    }

    /// Одноразовый ключ к continuation. Ответ может прийти раньше, чем continuation создан
    /// (быстрая операция или уже отменённый вызывающий): тогда он ждёт в `early` и отдаётся при `arm`.
    final class Gate<T: Sendable>: Sendable {
        private struct State {
            var continuation: CheckedContinuation<T, Error>?
            var early: Result<T, Error>?
            var settled = false
        }

        private enum Outcome {
            case lost
            case stored
            case deliver(CheckedContinuation<T, Error>)
        }

        private let state = Mutex(State())

        func arm(_ continuation: CheckedContinuation<T, Error>) {
            let early: Result<T, Error>? = state.withLock { s in
                guard let early = s.early else {
                    s.continuation = continuation
                    return nil
                }
                s.early = nil
                return early
            }
            if let early { continuation.resume(with: early) }
        }

        /// true — этот ответ первый и принят; false — ответ уже был, этот выброшен.
        @discardableResult
        func resume(_ result: Result<T, Error>) -> Bool {
            let outcome: Outcome = state.withLock { s in
                guard !s.settled else { return .lost }
                s.settled = true
                guard let continuation = s.continuation else {
                    s.early = result
                    return .stored
                }
                s.continuation = nil
                return .deliver(continuation)
            }
            switch outcome {
            case .lost: return false
            case .stored: return true
            case .deliver(let continuation):
                continuation.resume(with: result)
                return true
            }
        }
    }
}
