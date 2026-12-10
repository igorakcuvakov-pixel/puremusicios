import Testing
import Core
import Library
@testable import Repacker

/// Правило 0,8 и прогноз на числах спеки (план 07, задача 2).
struct RepackPlannerTests {
    @Test func opus137ToCompactIsAJobWithSpecEstimate() {
        let plan = RepackPlanner.plan(to: .compact, candidates: [.opus("a")])
        #expect(plan.jobs.count == 1)
        #expect(plan.jobs[0].estimatedBytes == 2_880_000)                // 96 000 / 8 × 240
        #expect(plan.jobs[0].sizeBytes == 4_110_000)                     // 137 000 / 8 × 240
        #expect(plan.savedBytes == 1_230_000)
    }

    @Test func ruleBoundaries() {
        #expect(!RepackPlanner.allows(target: .transparent, currentKbps: 137))   // 640 ≤ 548 — нет
        #expect(RepackPlanner.allows(target: .compact, currentKbps: 120))        // 480 ≤ 480 — граница нестрогая
        #expect(!RepackPlanner.allows(target: .compact, currentKbps: 119))
        #expect(!RepackPlanner.allows(target: .compact, currentKbps: 96))        // уже там
        #expect(RepackPlanner.allows(target: .compact, currentKbps: 129))        // AAC 129 → Opus 96
        #expect(RepackPlanner.allows(target: .economy, currentKbps: 128))        // mp3 128 → 64: 320 ≤ 512
    }

    @Test func skippedAreCountedByReason() {
        let candidates: [RepackCandidate] = [
            .opus("fine", kbps: 96, step: .compact),
            .opus("aac", kbps: 129, codec: .aac, path: "Music/v-aac.m4a"),
            .opus("small", kbps: 137, sizeBytes: 2_000_000),            // VBR вышел мельче номинала Компакта
        ]
        let plan = RepackPlanner.plan(to: .compact, candidates: candidates)
        #expect(plan.jobs.map(\.trackID) == ["aac"])
        #expect(plan.skippedAlreadyFine == 1)
        #expect(plan.skippedNotSmaller == 1)
        #expect(plan.jobs[0].target == .compact)
    }

    @Test func mp3ToEconomy() {
        let plan = RepackPlanner.plan(to: .economy, candidates: [.opus("m", kbps: 128, codec: .mp3, path: "Music/v-m.mp3")])
        #expect(plan.jobs.count == 1)
        #expect(plan.jobs[0].estimatedBytes == 1_920_000)
    }

    /// 340 треков Opus 137 × 240 с → Компакт: 340 × (4 110 000 − 2 880 000) = 418 200 000 Б.
    @Test func libraryOf340Tracks() {
        let candidates = (0..<340).map { RepackCandidate.opus("t\($0)") }
        let plan = RepackPlanner.plan(to: .compact, candidates: candidates)
        #expect(plan.jobs.count == 340)
        #expect(plan.savedBytes == 418_200_000)
        #expect(RepackPlanner.plan(to: .max, candidates: candidates).jobs.isEmpty)    // вверх не перепаковывается
        #expect(RepackPlanner.plan(to: .max, candidates: candidates).skippedAlreadyFine == 340)
    }
}

/// «Мягкая эвакуация» (план 07, задача 3).
struct EvacuationTests {
    let mb4: Int64 = 4_110_000

    @Test func leastListenedGoOneStepDownUntilBudget() {
        let candidates = (1...6).map { RepackCandidate.opus("t\($0)", createdAt: "2026-12-0\($0)T10:00:00Z") }
        let stats: [String: ListenStat] = [
            "t1": ListenStat(listenedMs: 600_000, lastPlayedAt: "2026-12-05T10:00:00.000Z"),
            "t3": ListenStat(listenedMs: 10_000, lastPlayedAt: "2026-12-05T11:00:00.000Z"),
            "t5": ListenStat(listenedMs: 300_000, lastPlayedAt: "2026-12-04T11:00:00.000Z"),
            "t6": ListenStat(listenedMs: 400_000, lastPlayedAt: "2026-12-04T11:00:00.000Z"),
        ]
        let total = 6 * mb4                                             // 24 660 000
        let plan = Evacuation.plan(candidates: candidates, stats: stats, budgetBytes: 20_000_000, totalBytes: total)
        #expect(plan.neededBytes == 4_660_000)
        // t2 и t4 не слушали (t2 добавлен раньше), потом t3 (10 с), потом t5 (300 с)
        #expect(plan.jobs.map(\.trackID) == ["t2", "t4", "t3", "t5"])
        #expect(plan.jobs.allSatisfy { $0.target == .compact })
        #expect(plan.savedBytes == 4 * 1_230_000)
        #expect(plan.reachedBudget)
        #expect(plan.shortfallBytes == 0)
    }

    @Test func nothingBelowEconomyGivesHonestShortfall() {
        let candidates = (1...3).map { RepackCandidate.opus("e\($0)", kbps: 64, step: .economy) }
        let plan = Evacuation.plan(candidates: candidates, stats: [:], budgetBytes: 1_000_000, totalBytes: 5_760_000)
        #expect(plan.jobs.isEmpty)
        #expect(!plan.reachedBudget)
        #expect(plan.shortfallBytes == 4_760_000)
    }

    @Test func withoutJournalOldestFirst() {
        let candidates = [RepackCandidate.opus("new", createdAt: "2026-12-05T10:00:00Z"),
                          RepackCandidate.opus("old", createdAt: "2026-11-01T10:00:00Z")]
        let plan = Evacuation.plan(candidates: candidates, stats: [:], budgetBytes: 7_000_000, totalBytes: 2 * mb4)
        #expect(plan.jobs.map(\.trackID) == ["old"])
    }

    @Test func ruleDecidesTheLowerStep() {
        let candidates = [RepackCandidate.opus("c96", kbps: 96, step: .compact),            // → Эконом: 320 ≤ 384
                          RepackCandidate.opus("aac70", kbps: 70, step: .economy, codec: .aac),   // ниже некуда
                          RepackCandidate.opus("max137", kbps: 137, step: .max)]           // 128 не пускает → 96
        let plan = Evacuation.plan(candidates: candidates, stats: [:], budgetBytes: 0, totalBytes: 100_000_000)
        #expect(Set(plan.jobs.map(\.trackID)) == ["c96", "max137"])
        #expect(plan.jobs.first { $0.trackID == "c96" }?.target == .economy)
        #expect(plan.jobs.first { $0.trackID == "max137" }?.target == .compact)
    }

    @Test func underBudgetNeedsNothing() {
        let plan = Evacuation.plan(candidates: [.opus("a")], stats: [:], budgetBytes: 10_000_000, totalBytes: mb4)
        #expect(plan.jobs.isEmpty && plan.neededBytes == 0 && plan.reachedBudget)
    }
}
