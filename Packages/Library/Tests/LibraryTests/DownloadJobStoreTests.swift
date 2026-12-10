import Foundation
import GRDB
import Testing
import Core
@testable import Library

/// Постоянная очередь загрузок (план 09, решение 4): порядок, повторы, пауза, сироты, продолжение после перезапуска.
@Suite(.serialized, .cleansTemp)
struct DownloadJobStoreTests {
    static let t0 = Date(timeIntervalSince1970: 1_796_493_700)

    func store() throws -> LibraryStore { try LibraryStore(paths: StoragePaths(root: TempFiles.url("jobs"))) }

    func pending(_ id: String) -> PendingTrack {
        PendingTrack(provider: .youtube, providerID: id, title: "Трек \(id)", artistName: "Кино", albumTitle: nil,
                     durationMs: 200_000, thumbnailURL: nil)
    }

    /// Ожидающий лайк с датой t0 + minutes и задача на него.
    func seed(_ store: LibraryStore, _ id: String, minutes: Double) throws {
        let date = Self.t0.addingTimeInterval(minutes * 60)
        try store.place(pending(id), in: .liked, at: date)
        try store.enqueueDownloadJob(provider: .youtube, providerID: id, intent: "test", at: date)
    }

    @Test func freshestLikesGoFirstAndBecomeActive() throws {
        let store = try store()
        try seed(store, "old", minutes: 0)
        try seed(store, "new", minutes: 2)
        try seed(store, "mid", minutes: 1)
        let jobs = try store.takeDownloadJobs(limit: 2, now: Self.t0)
        #expect(jobs.map(\.pending.providerID) == ["new", "mid"])
        #expect(jobs.map(\.attempts) == [1, 1])
        var counts = DownloadJobCounts()
        (counts.queued, counts.active) = (1, 2)
        #expect(try store.downloadJobCounts() == counts)
        #expect(try store.pendingTracksToResume().isEmpty)                    // строки очереди — дело очереди
        try store.requeueActiveDownloadJobs(at: Self.t0)                     // перезапуск
        #expect(try store.downloadJobCounts().queued == 3)
    }

    /// План 05b: отдача в фон смотрит следующих в очереди только чтением — тот же порядок, ждущие повтора тоже,
    /// идущие нет; состояние и попытки не меняются.
    @Test func peekShowsQueuedInOrderWithoutTakingThem() throws {
        let store = try store()
        try seed(store, "old", minutes: 0)
        try seed(store, "new", minutes: 2)
        try seed(store, "mid", minutes: 1)
        try seed(store, "run", minutes: 3)
        _ = try store.takeDownloadJobs(limit: 1, now: Self.t0)                // «run» — идёт
        #expect(try store.peekDownloadJobs(limit: 5).map(\.providerID) == ["new", "mid", "old"])
        _ = try store.takeDownloadJobs(limit: 1, now: Self.t0)                // «new» — идёт, затем сбой сети
        try store.finishDownloadJob(provider: .youtube, providerID: "new",
                                    .failed(reason: "network", retryable: true), at: Self.t0)
        #expect(try store.peekDownloadJobs(limit: 2).map(\.providerID) == ["new", "mid"])
        var counts = DownloadJobCounts()
        (counts.queued, counts.active) = (3, 1)
        #expect(try store.downloadJobCounts() == counts)
        #expect(try store.takeDownloadJobs(limit: 3, now: Self.t0).map(\.attempts) == [1, 1])   // «new» ждёт повтора
    }

    /// План 05b: байты докачались в фоне — ждущая повтора берётся сразу, упавшая по сети — заново с нуля;
    /// остановленная пользователем, идущая и чужая — без изменений.
    @Test func bytesArrivedInBackgroundMakeTheJobReady() throws {
        let store = try store()
        for (index, id) in ["wait", "dead", "stop", "run"].enumerated() { try seed(store, id, minutes: Double(index)) }
        _ = try store.takeDownloadJobs(limit: 4, now: Self.t0)
        let network = DownloadJobOutcome.failed(reason: "network", retryable: true)
        try store.finishDownloadJob(provider: .youtube, providerID: "wait", network, at: Self.t0)
        try store.finishDownloadJob(provider: .youtube, providerID: "dead",
                                    .failed(reason: "network", retryable: false), at: Self.t0)
        try store.finishDownloadJob(provider: .youtube, providerID: "stop", .stopped, at: Self.t0)
        #expect(try store.takeDownloadJobs(limit: 4, now: Self.t0).isEmpty)        // «wait» ждёт 30 с

        #expect(try store.readyDownloadJob(provider: .youtube, providerID: "wait", at: Self.t0) == .queued)
        #expect(try store.readyDownloadJob(provider: .youtube, providerID: "dead", at: Self.t0) == .queued)
        #expect(try store.readyDownloadJob(provider: .youtube, providerID: "stop", at: Self.t0) == .failed)
        #expect(try store.readyDownloadJob(provider: .youtube, providerID: "run", at: Self.t0) == .active)
        #expect(try store.readyDownloadJob(provider: .youtube, providerID: "none", at: Self.t0) == nil)
        let taken = try store.takeDownloadJobs(limit: 4, now: Self.t0)
        #expect(Set(taken.map(\.pending.providerID)) == ["wait", "dead"])
        #expect(taken.first { $0.pending.providerID == "dead" }?.attempts == 1)    // с нуля
        #expect(taken.first { $0.pending.providerID == "wait" }?.attempts == 2)
        #expect(try store.downloadJobCounts().failed == 1)                         // «stop» ждёт «Продолжить»
    }

    /// Стена сети YouTube: задача откладывается надолго (не лесенка 30/120 с) и попытку не тратит.
    @Test func deferredOutcomeWaitsLongAndKeepsAttempts() throws {
        let store = try store()
        try seed(store, "a", minutes: 0)
        let delay: TimeInterval = 30 * 60
        for round in 1...5 {                                                   // дольше, чем 3 попытки лесенки
            let now = Self.t0.addingTimeInterval(Double(round) * delay)
            #expect(try store.takeDownloadJobs(limit: 1, now: now).map(\.attempts) == [1])
            #expect(try store.finishDownloadJob(provider: .youtube, providerID: "a",
                                                .deferred(reason: "youtube_blocked", delay: delay), at: now) == .queued)
            #expect(try store.nextDownloadJobRetry(after: now) == now.addingTimeInterval(delay))
            #expect(try store.takeDownloadJobs(limit: 1, now: now.addingTimeInterval(delay - 1)).isEmpty)
        }
        #expect(try store.downloadJobCounts().queued == 1)
    }

    /// Пауза сети YouTube: задачи YouTube не берутся, остальные источники идут.
    @Test func excludedProvidersAreNotTaken() throws {
        let store = try store()
        try seed(store, "yt", minutes: 1)
        let other = PendingTrack(provider: .archive, providerID: "ia", title: "T", artistName: "A", albumTitle: nil,
                                 durationMs: 1000, thumbnailURL: nil)
        try store.place(other, in: .liked, at: Self.t0)
        try store.enqueueDownloadJob(provider: .archive, providerID: "ia", intent: "test", at: Self.t0)
        #expect(try store.takeDownloadJobs(limit: 5, now: Self.t0, excluding: [.youtube]).map(\.pending.providerID) == ["ia"])
        #expect(try store.downloadJobCounts().queued == 1)
        #expect(try store.takeDownloadJobs(limit: 5, now: Self.t0).map(\.pending.providerID) == ["yt"])
    }

    @Test func networkFailureRetriesAfter30And120ThenFails() throws {
        let store = try store()
        try seed(store, "a", minutes: 0)
        let network = DownloadJobOutcome.failed(reason: "network", retryable: true)
        var now = Self.t0
        _ = try store.takeDownloadJobs(limit: 3, now: now)
        #expect(try store.finishDownloadJob(provider: .youtube, providerID: "a", network, at: now) == .queued)
        #expect(try store.nextDownloadJobRetry(after: now) == now.addingTimeInterval(30))
        #expect(try store.takeDownloadJobs(limit: 3, now: now.addingTimeInterval(29)).isEmpty)
        now = now.addingTimeInterval(30)
        #expect(try store.takeDownloadJobs(limit: 3, now: now).map(\.attempts) == [2])
        #expect(try store.finishDownloadJob(provider: .youtube, providerID: "a", network, at: now) == .queued)
        #expect(try store.nextDownloadJobRetry(after: now) == now.addingTimeInterval(120))
        now = now.addingTimeInterval(120)
        #expect(try store.takeDownloadJobs(limit: 3, now: now).map(\.attempts) == [3])
        #expect(try store.finishDownloadJob(provider: .youtube, providerID: "a", network, at: now) == .failed)
        #expect(try store.nextDownloadJobRetry(after: now) == nil)
        #expect(try store.requeueDownloadJobs(at: now) == 1)                  // «Повторить несохранённые»
        #expect(try store.takeDownloadJobs(limit: 3, now: now).map(\.attempts) == [1])
    }

    @Test func notRetryableFailsAtOnceAndStoppedWaitsForResume() throws {
        let store = try store()
        try seed(store, "a", minutes: 0)
        try seed(store, "b", minutes: 1)
        _ = try store.takeDownloadJobs(limit: 3, now: Self.t0)
        #expect(try store.finishDownloadJob(provider: .youtube, providerID: "a",
                                            .failed(reason: "unsupported_codec", retryable: false), at: Self.t0) == .failed)
        #expect(try store.finishDownloadJob(provider: .youtube, providerID: "b", .stopped, at: Self.t0) == .failed)
        #expect(try store.requeueDownloadJobs(reasons: ["stopped"], at: Self.t0) == 1)
        #expect(try store.takeDownloadJobs(limit: 3, now: Self.t0).map(\.pending.providerID) == ["b"])
    }

    @Test func orphanJobsCloseThemselves() throws {
        let store = try store()
        try seed(store, "gone", minutes: 0)
        try seed(store, "kept", minutes: 1)
        let gone = try #require(try store.shelf().liked.first { $0.title == "Трек gone" })
        try store.unlike(trackID: gone.id, at: Self.t0)                       // ожидающий удалён — задача тоже
        #expect(try store.takeDownloadJobs(limit: 3, now: Self.t0).map(\.pending.providerID) == ["kept"])
        #expect(try store.downloadJobCounts().total == 1)
        #expect(try store.finishDownloadJob(provider: .youtube, providerID: "kept", .done, at: Self.t0) == .done)
        #expect(try store.downloadJobCounts().done == 1)
    }
}
