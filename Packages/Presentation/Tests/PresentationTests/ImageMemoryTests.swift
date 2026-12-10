import Foundation
import Observation
import Synchronization
import Testing
@testable import Presentation

/// Картинки экранов в памяти: кэш с ценой в байтах, закрепление обложки того, что играет, и вытеснение, о котором
/// узнаёт ровно тот вид, что её показывал (он перезапросит), — без общего счётчика на все обложки.
@MainActor
struct ImageMemoryTests {
    final class Picture: Sendable {
        let name: String
        init(_ name: String) { self.name = name }
    }

    final class Flag: Sendable {
        private let value = Mutex(false)
        var isSet: Bool { value.withLock { $0 } }
        func set() { value.withLock { $0 = true } }
    }

    final class Counter: Sendable {
        private let value = Mutex(0)
        var count: Int { value.withLock { $0 } }
        func tick() { value.withLock { $0 += 1 } }
    }

    func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition() {
            guard ContinuousClock.now < deadline else { Issue.record("не дождались"); return }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    func picture(_ name: String, cost: Int = 100) -> @Sendable () async -> (image: Picture, cost: Int)? {
        { (Picture(name), cost) }
    }

    @Test func loadStoresTheImage() async {
        let memory = ImageMemory<Picture>(totalCostLimit: 10_000)
        #expect(memory.image("a") == nil)
        let loaded = await memory.load("a", picture("a"))
        #expect(loaded?.name == "a")
        #expect(memory.image("a") === loaded)
        // Второй раз — из памяти, без загрузки.
        let again = await memory.load("a") { Issue.record("загрузка не нужна"); return nil }
        #expect(again === loaded)
    }

    /// Файл переписан: картинка в памяти подменяется на месте (и закреплённая тоже), без вытеснения; той, что в памяти
    /// нет, — ничего не грузим.
    @Test func reloadReplacesOnlyWhatIsInMemory() async {
        let memory = ImageMemory<Picture>(totalCostLimit: 10_000)
        _ = await memory.load("a", picture("a-old"))
        _ = await memory.load("p", picture("p-old"))
        memory.pin(["p"])
        let changes = Counter()
        withObservationTracking { _ = memory.image("a") } onChange: { changes.tick() }
        await memory.reload("a", picture("a-new"))
        await memory.reload("p", picture("p-new"))
        await memory.reload("missing") { Issue.record("нет в памяти — не грузим"); return nil }
        #expect(memory.image("a")?.name == "a-new")
        #expect(memory.image("p")?.name == "p-new")
        #expect(memory.image("missing") == nil)
        #expect(changes.count == 1)
        #expect(memory.evictions("a") == 0 && memory.evictions("p") == 0)
        await memory.reload("a") { nil }                 // не прочиталось — остаётся прежняя
        #expect(memory.image("a")?.name == "a-new")
    }

    @Test func concurrentLoadsOfOneKeyFetchOnce() async {
        let memory = ImageMemory<Picture>(totalCostLimit: 10_000)
        let fetches = Counter()
        let fetch: @Sendable () async -> (image: Picture, cost: Int)? = {
            fetches.tick()
            try? await Task.sleep(for: .milliseconds(50))
            return (Picture("a"), 100)
        }
        async let first = memory.load("a", fetch)
        async let second = memory.load("a", fetch)
        let (one, two) = await (first, second)
        #expect(one != nil && one === two)
        #expect(fetches.count == 1)
    }

    /// Нет файла, сеть, битая картинка — nil, и это не запоминается: следующий раз грузит заново.
    @Test func failedLoadIsRetriedNextTime() async {
        let memory = ImageMemory<Picture>(totalCostLimit: 10_000)
        #expect(await memory.load("a") { nil } == nil)
        #expect(memory.image("a") == nil)
        #expect(await memory.load("a", picture("a"))?.name == "a")
    }

    /// Нехватка памяти: незакреплённые уходят и получают «вытеснение» (вид перезапросит); закреплённая — обложка того,
    /// что играет, — остаётся и вытеснением не считается.
    @Test func purgeKeepsThePinnedImage() async throws {
        let memory = ImageMemory<Picture>(totalCostLimit: 10_000)
        await memory.load("playing", picture("playing"))
        await memory.load("row", picture("row"))
        memory.pin(["playing"])
        memory.purge()
        try await waitUntil { memory.evictions("row") == 1 }
        #expect(memory.image("row") == nil)
        #expect(memory.image("playing")?.name == "playing")
        try await Task.sleep(for: .milliseconds(30))
        #expect(memory.evictions("playing") == 0)
    }

    /// Закрепить можно до загрузки: картинка закрепится, как только ляжет.
    @Test func pinBeforeTheLoad() async throws {
        let memory = ImageMemory<Picture>(totalCostLimit: 10_000)
        memory.pin(["next"])
        await memory.load("next", picture("next"))
        memory.purge()
        try await Task.sleep(for: .milliseconds(30))
        #expect(memory.image("next")?.name == "next")
    }

    /// Открепили, а в кэше её уже нет — вытеснение: вид не должен остаться с нотой навсегда.
    @Test func unpinningAnImageTheCacheLostCountsAsEviction() async throws {
        let memory = ImageMemory<Picture>(totalCostLimit: 10_000)
        memory.pin(["old"])
        await memory.load("old", picture("old"))
        memory.purge()
        try await Task.sleep(for: .milliseconds(30))
        #expect(memory.evictions("old") == 0)
        memory.pin(["new"])
        #expect(memory.image("old") == nil)
        #expect(memory.evictions("old") == 1)
    }

    /// Объём ограничен ценой (байты картинки), а не числом: третья большая картинка вытесняет раньшие.
    @Test func costLimitEvictsAndTellsTheKey() async throws {
        let memory = ImageMemory<Picture>(totalCostLimit: 1_000)
        await memory.load("a", picture("a", cost: 450))
        await memory.load("b", picture("b", cost: 450))
        await memory.load("c", picture("c", cost: 450))
        try await waitUntil { memory.evictions("a") + memory.evictions("b") >= 1 }
        let kept = ["a", "b", "c"].filter { memory.image($0) != nil }
        #expect(kept.count <= 2)
        #expect(kept.contains("c"))
        for key in ["a", "b"] where !kept.contains(key) {
            #expect(memory.evictions(key) == 1)
        }
    }

    /// Наблюдение по ключу: новая миниатюра «b» не перерисовывает вид, который показывает «a».
    @Test func observationIsPerKey() async throws {
        let memory = ImageMemory<Picture>(totalCostLimit: 10_000)
        let changed = Flag()
        withObservationTracking { _ = memory.image("a") } onChange: { changed.set() }
        await memory.load("b", picture("b"))
        #expect(!changed.isSet)
        await memory.load("a", picture("a"))
        #expect(changed.isSet)
    }

    /// Вытеснение тоже доходит до вида — и только до своего.
    @Test func evictionWakesOnlyItsView() async throws {
        let memory = ImageMemory<Picture>(totalCostLimit: 10_000)
        await memory.load("a", picture("a"))
        await memory.load("b", picture("b"))
        memory.pin(["b"])
        let aChanged = Flag()
        let bChanged = Flag()
        withObservationTracking { _ = memory.image("a"); _ = memory.evictions("a") } onChange: { aChanged.set() }
        withObservationTracking { _ = memory.image("b"); _ = memory.evictions("b") } onChange: { bChanged.set() }
        memory.purge()
        try await waitUntil { aChanged.isSet }
        try await Task.sleep(for: .milliseconds(30))
        #expect(!bChanged.isSet)
    }

    /// Быстрый скролл: если единственный ожидающий отменён, фоновая загрузка тоже отменяется;
    /// если ждут двое и первый ушёл — второй дождётся картинки.
    @Test func cancellingLastWaiterCancelsFetchButKeepsWhenAnotherWaits() async throws {
        let memory = ImageMemory<Picture>(totalCostLimit: 10_000)
        let started = Flag()
        let cancelled = Flag()
        let t1 = Task {
            await memory.load("solo") {
                started.set()
                try? await Task.sleep(for: .seconds(5))
                if Task.isCancelled { cancelled.set(); return nil }
                return (Picture("solo"), 100)
            }
        }
        try await waitUntil { started.isSet }
        t1.cancel()
        _ = await t1.value
        try await waitUntil { cancelled.isSet }
        #expect(memory.image("solo") == nil)

        let startedShared = Flag()
        let sharedFetch: @Sendable () async -> (image: Picture, cost: Int)? = {
            startedShared.set()
            try? await Task.sleep(for: .milliseconds(60))
            return Task.isCancelled ? nil : (Picture("shared"), 100)
        }
        let w1 = Task { await memory.load("shared", sharedFetch) }
        try await waitUntil { startedShared.isSet }
        let w2 = Task { await memory.load("shared", sharedFetch) }
        try await Task.sleep(for: .milliseconds(10))
        w1.cancel()
        _ = await w1.value
        let second = await w2.value
        #expect(second?.name == "shared")
        #expect(memory.image("shared")?.name == "shared")
    }
}
