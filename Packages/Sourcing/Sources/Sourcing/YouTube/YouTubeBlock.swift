import Foundation
import Synchronization

/// «YouTube не пускает эту сеть до T» — только память. Ставится, когда player/watch ответил проверкой «не бот» или
/// 429 (`SourceError.youtubeBlocked`), снимается удачным resolve или сроком. Пока стоит, фоновая сеть к YouTube
/// молчит: пре-резолв поиска и радио, фоновые задачи загрузок. Явное действие пользователя (тап) всё равно пробует
/// один раз и получит честную ошибку. Это гигиена сети, а не запрет функции.
public final class YouTubeBlock: Sendable {
    /// На сколько ставится пауза после отказа; она же — задержка повтора фоновой задачи загрузки.
    public static let windowSeconds: TimeInterval = 30 * 60

    private let until = Mutex<Date?>(nil)
    private let now: @Sendable () -> Date

    public init(now: @escaping @Sendable () -> Date = { Date() }) {
        self.now = now
    }

    /// Пауза до этого момента; nil — не стоит (или вышла).
    public var blockedUntil: Date? {
        let moment = now()
        return until.withLock { value in
            guard let end = value, end > moment else {
                value = nil
                return nil
            }
            return end
        }
    }

    public var isBlocked: Bool { blockedUntil != nil }

    /// Отказ: пауза отсчитывается заново.
    public func markBlocked() {
        let end = now().addingTimeInterval(Self.windowSeconds)
        until.withLock { $0 = end }
    }

    /// Удачный resolve — стены нет.
    public func clear() {
        until.withLock { $0 = nil }
    }
}

/// Причина, по которой быстрый путь уступил фолбэку (или всё сорвалось): для строки журнала при сбое, где
/// фолбэк в самом результате уже не доедет.
final class FallbackTrace: Sendable {
    private let value = Mutex<String?>(nil)
    var reason: String? { value.withLock { $0 } }
    func set(_ reason: String?) { value.withLock { $0 = reason } }
}
