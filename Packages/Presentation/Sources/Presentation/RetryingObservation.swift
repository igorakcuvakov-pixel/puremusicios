import Foundation

/// Наблюдение, которое не кончается на первой ошибке (библиотека: сбой чтения базы не должен навсегда заморозить
/// «Моё» и отметки ✓). Ошибка — `onError(error)` и через паузу подписка заново (паузы растут по `delays`, дальше —
/// последняя); первое значение после ошибки — `onError(nil)`. Обычный конец потока или отмена задачи — конец.
public enum RetryingObservation {
    public static let defaultDelays: [Duration] = [.seconds(1), .seconds(2), .seconds(5), .seconds(10), .seconds(30)]

    @MainActor
    public static func run<Value: Sendable>(_ subscribe: () -> AsyncThrowingStream<Value, Error>,
                                            delays: [Duration] = defaultDelays,
                                            onValue: (Value) -> Void,
                                            onError: (Error?) -> Void) async {
        var attempt = 0
        var failing = false
        while !Task.isCancelled {
            do {
                for try await value in subscribe() {
                    if failing {
                        failing = false
                        attempt = 0
                        onError(nil)
                    }
                    onValue(value)
                }
                return
            } catch {
                if Task.isCancelled || error is CancellationError { return }
                failing = true
                onError(error)
                do { try await Task.sleep(for: delay(attempt: attempt, delays)) } catch { return }
                attempt += 1
            }
        }
    }

    static func delay(attempt: Int, _ delays: [Duration]) -> Duration {
        delays.isEmpty ? .seconds(1) : delays[min(attempt, delays.count - 1)]
    }
}
