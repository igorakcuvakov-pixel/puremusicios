import Foundation
import Core
import Library

/// План «мягкой эвакуации»: что перепаковать ступенью ниже, чтобы уложиться в бюджет места.
public struct EvacuationPlan: Equatable, Sendable {
    public var jobs: [RepackJob]
    /// Сколько надо освободить: занято − бюджет (0 — бюджет не превышен).
    public var neededBytes: Int64
    public var savedBytes: Int64 { jobs.reduce(0) { $0 + $1.savedBytes } }
    /// Ожидаемая экономия покрывает превышение.
    public var reachedBudget: Bool { savedBytes >= neededBytes }
    /// Сколько ещё не хватает после всех возможных перепаковок (освободить — только удалением, решает пользователь).
    public var shortfallBytes: Int64 { max(0, neededBytes - savedBytes) }

    public init(jobs: [RepackJob], neededBytes: Int64) {
        self.jobs = jobs
        self.neededBytes = neededBytes
    }
}

/// «Мягкая эвакуация» (план 07, решение 7): бюджет превышен — редко слушаемые треки перепаковываются ступенью ниже,
/// а не удаляются. Запускает только пользователь («Освободить место»), автоматически — никогда.
public enum Evacuation {
    /// Порядок: меньше прослушано → давно не слушали (никогда — первыми) → старше добавлены. Цель трека — самая высокая
    /// ступень ниже записанной в `file_version.step`, которую пускает правило 0,8 (Opus 137 на «Максимуме» после remux
    /// уйдёт в «Компакт»: «Прозрачно» 128 правило не пускает). Набирается, пока экономия не покроет превышение.
    public static func plan(candidates: [RepackCandidate], stats: [String: ListenStat], budgetBytes: Int64,
                            totalBytes: Int64) -> EvacuationPlan {
        let needed = max(0, totalBytes - budgetBytes)
        guard needed > 0 else { return EvacuationPlan(jobs: [], neededBytes: 0) }
        let ordered = candidates.sorted { a, b in
            let sa = stats[a.trackID], sb = stats[b.trackID]
            let la = sa?.listenedMs ?? 0, lb = sb?.listenedMs ?? 0
            if la != lb { return la < lb }
            let pa = sa?.lastPlayedAt ?? "", pb = sb?.lastPlayedAt ?? ""       // никогда — "" — раньше любой даты
            if pa != pb { return pa < pb }
            if a.createdAt != b.createdAt { return a.createdAt < b.createdAt }
            return a.trackID < b.trackID
        }
        var jobs: [RepackJob] = []
        var saved: Int64 = 0
        for candidate in ordered {
            if saved >= needed { break }
            guard let target = lowerTarget(for: candidate) else { continue }
            let job = RepackJob(candidate, target: target)
            guard job.savedBytes > 0 else { continue }
            jobs.append(job)
            saved += job.savedBytes
        }
        return EvacuationPlan(jobs: jobs, neededBytes: needed)
    }

    /// Самая высокая ступень ниже записанной, которую пускает правило 0,8; ниже некуда — nil.
    static func lowerTarget(for candidate: RepackCandidate) -> QualityStep? {
        var next = (candidate.step ?? .max).lower
        while let step = next {
            if RepackPlanner.allows(target: step, currentKbps: candidate.kbps) { return step }
            next = step.lower
        }
        return nil
    }
}
