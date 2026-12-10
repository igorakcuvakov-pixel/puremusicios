import Foundation
import Core
import Library

/// Один трек перепаковки: текущая версия → Opus на ступени `target`.
public struct RepackJob: Equatable, Sendable {
    public var trackID: String
    public var versionID: String
    public var relativePath: String
    public var codec: Codec
    public var kbps: Int
    public var durationMs: Int
    public var sizeBytes: Int64
    public var target: QualityStep
    /// Оценка нового размера: `QualityLadder.payloadBytes(kbps: target.nominalKbps, seconds:)`.
    public var estimatedBytes: Int64
    public var savedBytes: Int64 { max(0, sizeBytes - estimatedBytes) }

    public init(trackID: String, versionID: String, relativePath: String, codec: Codec, kbps: Int, durationMs: Int,
                sizeBytes: Int64, target: QualityStep, estimatedBytes: Int64) {
        self.trackID = trackID
        self.versionID = versionID
        self.relativePath = relativePath
        self.codec = codec
        self.kbps = kbps
        self.durationMs = durationMs
        self.sizeBytes = sizeBytes
        self.target = target
        self.estimatedBytes = estimatedBytes
    }

    /// Задача для кандидата на ступень `target`; оценка — номинал ступени × длительность.
    public init(_ candidate: RepackCandidate, target: QualityStep) {
        self.init(trackID: candidate.trackID, versionID: candidate.versionID, relativePath: candidate.relativePath,
                  codec: candidate.codec, kbps: candidate.kbps, durationMs: candidate.durationMs,
                  sizeBytes: candidate.sizeBytes, target: target,
                  estimatedBytes: QualityLadder.payloadBytes(kbps: target.nominalKbps,
                                                             seconds: Double(candidate.durationMs) / 1_000))
    }
}

/// План перепаковки и прогноз для экрана.
public struct RepackPlan: Equatable, Sendable {
    public var target: QualityStep
    public var jobs: [RepackJob]
    /// Правило 0,8 не разрешает: уже на этой ступени или ниже.
    public var skippedAlreadyFine: Int
    /// Оценка не меньше текущего файла (VBR вышел мельче номинала) — выигрыша нет.
    public var skippedNotSmaller: Int
    public var savedBytes: Int64 { jobs.reduce(0) { $0 + $1.savedBytes } }

    public init(target: QualityStep, jobs: [RepackJob], skippedAlreadyFine: Int, skippedNotSmaller: Int) {
        self.target = target
        self.jobs = jobs
        self.skippedAlreadyFine = skippedAlreadyFine
        self.skippedNotSmaller = skippedNotSmaller
    }
}

/// Чистое планирование перепаковки (план 07, решение 1): только вниз и только локально. Идемпотентно: перекодированный
/// трек правилу больше не подходит, поэтому повторный план из базы — это и есть «возобновление».
public enum RepackPlanner {
    /// Правило §4.3 «не пережимать хуже»: перекодируем, только если nominal × 5 ≤ kbps × 4 (граница нестрогая).
    public static func allows(target: QualityStep, currentKbps: Int) -> Bool {
        target.nominalKbps * QualityLadder.reencodeDenominator <= currentKbps * QualityLadder.reencodeNumerator
    }

    public static func plan(to target: QualityStep, candidates: [RepackCandidate]) -> RepackPlan {
        var jobs: [RepackJob] = []
        var alreadyFine = 0, notSmaller = 0
        for candidate in candidates {
            guard allows(target: target, currentKbps: candidate.kbps) else {
                alreadyFine += 1
                continue
            }
            let job = RepackJob(candidate, target: target)
            guard job.estimatedBytes < candidate.sizeBytes else {
                notSmaller += 1
                continue
            }
            jobs.append(job)
        }
        return RepackPlan(target: target, jobs: jobs, skippedAlreadyFine: alreadyFine, skippedNotSmaller: notSmaller)
    }
}
