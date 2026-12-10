import Foundation
import Synchronization
import Testing
@testable import Presentation

/// Наблюдение библиотеки не кончается на первой ошибке: ошибка видна, через паузу — подписка заново;
/// первое значение после ошибки её снимает.
@MainActor
struct RetryingObservationTests {
    struct Broken: Error, Equatable {}

    /// Подписки по очереди: каждая — список значений и, может быть, ошибка в конце.
    final class Feeds: Sendable {
        let plan: Mutex<[(values: [Int], fails: Bool)]>
        let subscriptions = Mutex(0)
        init(_ plan: [(values: [Int], fails: Bool)]) { self.plan = Mutex(plan) }

        func subscribe() -> AsyncThrowingStream<Int, Error> {
            subscriptions.withLock { $0 += 1 }
            let next = plan.withLock { $0.isEmpty ? (values: [], fails: true) : $0.removeFirst() }
            return AsyncThrowingStream { continuation in
                for value in next.values { continuation.yield(value) }
                if next.fails { continuation.finish(throwing: Broken()) } else { continuation.finish() }
            }
        }
    }

    @Test func errorIsShownThenClearedByTheNextValue() async {
        let feeds = Feeds([(values: [1], fails: true), (values: [], fails: true), (values: [2, 3], fails: false)])
        var values: [Int] = []
        var errors: [Bool] = []   // true — ошибка показана, false — снята
        await RetryingObservation.run(feeds.subscribe, delays: [.milliseconds(5)],
                                      onValue: { values.append($0) },
                                      onError: { errors.append($0 != nil) })
        #expect(values == [1, 2, 3])
        #expect(errors == [true, true, false])
        #expect(feeds.subscriptions.withLock { $0 } == 3)
    }

    /// Паузы растут по списку и дальше держатся на последней.
    @Test func delaysGrowAndStayAtTheLast() {
        let delays: [Duration] = [.seconds(1), .seconds(5)]
        #expect(RetryingObservation.delay(attempt: 0, delays) == .seconds(1))
        #expect(RetryingObservation.delay(attempt: 1, delays) == .seconds(5))
        #expect(RetryingObservation.delay(attempt: 7, delays) == .seconds(5))
        #expect(RetryingObservation.defaultDelays.last == .seconds(30))
    }

    @Test func cancellationStopsRetrying() async throws {
        let feeds = Feeds([])   // всегда ошибка
        let task = Task { @MainActor in
            await RetryingObservation.run(feeds.subscribe, delays: [.milliseconds(20)], onValue: { _ in },
                                          onError: { _ in })
        }
        try await Task.sleep(for: .milliseconds(70))
        task.cancel()
        let started = ContinuousClock.now
        await task.value
        #expect(ContinuousClock.now - started < .seconds(1))
        let count = feeds.subscriptions.withLock { $0 }
        try await Task.sleep(for: .milliseconds(80))
        #expect(feeds.subscriptions.withLock { $0 } == count)
    }
}
