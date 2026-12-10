import Foundation
import Testing
import Core
import Library
@testable import Repacker

/// Подставной исполнитель: ждёт отпускания, отдаёт заранее заданный итог.
actor FakeRunner: RepackRunning {
    var received: [[RepackJob]] = []
    var report: RepackRunner.Report
    var release: CheckedContinuation<Void, Never>?
    let holds: Bool

    init(report: RepackRunner.Report = RepackRunner.Report(), holds: Bool = false) {
        self.report = report
        self.holds = holds
    }

    func run(_ jobs: [RepackJob], snapshotFirst: Bool,
             progress: @escaping @Sendable (Int, Int) -> Void) async -> RepackRunner.Report {
        received.append(jobs)
        if holds { await withCheckedContinuation { release = $0 } }
        var result = report
        result.total = jobs.count
        result.cancelled = Task.isCancelled || result.cancelled
        if !result.cancelled { result.done = jobs.count }
        progress(jobs.count, jobs.count)
        return result
    }

    func letGo() {
        release?.resume()
        release = nil
    }

    var isHolding: Bool { release != nil }
    var runs: Int { received.count }
}

@MainActor @Suite(.serialized, .cleansTemp)
struct RepackBoardTests {
    func defaults() -> (UserDefaults, String) {
        let name = "repack-board-\(UUID().uuidString)"
        return (UserDefaults(suiteName: name)!, name)
    }

    func waitUntilHolding(_ runner: FakeRunner) async {
        while !(await runner.isHolding) { await Task.yield() }
    }

    @Test func statesGoPlanningRunningFinishedAndClearTheIntent() async throws {
        let store = try makeStore()
        try addOpusTrack(store, name: "1")
        let (defaults, name) = defaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let runner = FakeRunner(holds: true)
        let board = RepackBoard(store: store, runner: runner, defaults: defaults, budgetBytes: { 0 })
        let task = board.start(step: .compact)
        #expect(board.state == .planning)
        #expect(defaults.string(forKey: RepackBoard.targetKey) == "compact")
        await waitUntilHolding(runner)
        #expect(board.state == .running(done: 0, total: 1))
        #expect(board.start(step: .economy) == nil)                          // во время работы — игнор
        await runner.letGo()
        let report = await task?.value
        #expect(report?.done == 1)
        guard case .finished(let finished) = board.state else { Issue.record("ждали finished"); return }
        #expect(finished.done == 1)
        #expect(defaults.string(forKey: RepackBoard.targetKey) == nil)
        #expect(await runner.runs == 1)
    }

    @Test func cancelKeepsTheIntentAndResumeReplans() async throws {
        let store = try makeStore()
        try addOpusTrack(store, name: "1")
        let (defaults, name) = defaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let runner = FakeRunner(holds: true)
        let board = RepackBoard(store: store, runner: runner, defaults: defaults, budgetBytes: { 0 })
        let task = board.start(step: .compact)
        await waitUntilHolding(runner)
        board.cancel()
        await runner.letGo()
        _ = await task?.value
        guard case .finished(let report) = board.state else { Issue.record("ждали finished"); return }
        #expect(report.cancelled)
        #expect(board.pendingGoal == .step(.compact))
        #expect(board.stoppedByUser)

        await board.refresh(step: .compact)
        #expect(board.interrupted?.goal == .step(.compact) && board.interrupted?.remaining == 1)

        let again = board.resume()
        await waitUntilHolding(runner)
        #expect(!board.stoppedByUser)
        await runner.letGo()
        _ = await again?.value
        #expect(await runner.runs == 2)
        #expect(board.pendingGoal == nil)
    }

    @Test func forecastAndEvacuationFromTheLibrary() async throws {
        let store = try makeStore()
        try addOpusTrack(store, name: "1")
        try addOpusTrack(store, name: "2")
        let (defaults, name) = defaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let used = try store.totalCurrentBytes()
        let board = RepackBoard(store: store, runner: FakeRunner(), defaults: defaults, budgetBytes: { used - 1 })
        await board.refresh(step: .compact)
        #expect(board.forecast?.jobs.count == 2)
        #expect(board.usedBytes == used)
        #expect(board.evacuation?.jobs.count == 1)                           // одного трека хватает на 1 байт
        #expect(board.evacuation?.reachedBudget == true)
        #expect(board.interrupted == nil)

        let task = board.startEvacuation()
        #expect(defaults.string(forKey: RepackBoard.targetKey) == "evacuate")
        _ = await task?.value
        #expect(board.pendingGoal == nil)
    }
}
