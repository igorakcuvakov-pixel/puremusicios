import Foundation

/// Не даёт слать запросы чаще, чем раз в `interval` (MusicBrainz просит не чаще 1 в секунду; берём 1,1 с с запасом).
/// Слот бронируется до сна: параллельные ожидающие выстраиваются в очередь, а не срываются разом.
public actor RateLimiter {
    private let interval: Duration
    private var next = ContinuousClock.now

    public init(interval: Duration = .milliseconds(1_100)) {
        self.interval = interval
    }

    public func wait() async throws {
        let slot = max(next, .now)
        next = slot + interval
        try await Task.sleep(until: slot, clock: .continuous)
    }
}
