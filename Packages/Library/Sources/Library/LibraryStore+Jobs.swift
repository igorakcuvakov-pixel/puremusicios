import Foundation
import GRDB
import Core

public enum DownloadJobState: String, Sendable {
    case queued, active, failed, done
}

/// Задача, взятая в работу: что качать и какая это попытка.
public struct DownloadJob: Equatable, Sendable {
    public var pending: PendingTrack
    public var attempts: Int
    /// Откуда задача: «backup» (копия), «yandex» (переезд), прочее — ⤓ пользователя. Перекачка не распознаётся заново.
    public var intent: String = ""

    public var isRestore: Bool { LibraryStore.isRestoreIntent(intent) }
}

public enum DownloadJobOutcome: Equatable, Sendable {
    case done
    /// Остановлено пользователем или паузой — ждёт «Продолжить».
    case stopped
    /// reason — `DownloadFailure.rawValue` или «interrupted»; retryable — сеть и подобное (решение 4).
    case failed(reason: String, retryable: Bool)
    /// Стена сети (YouTube не пускает): снова в очередь не раньше чем через `delay` секунд, попытка не тратится —
    /// это не сбой задачи, а пауза (3 попытки лесенки 30/120 с на такое не рассчитаны). reason — `DownloadFailure.rawValue`.
    case deferred(reason: String, delay: TimeInterval)
}

public struct DownloadJobCounts: Equatable, Sendable {
    public var queued = 0, active = 0, failed = 0, done = 0

    public init() {}

    public var total: Int { queued + active + failed + done }
    /// Ещё в пути: в очереди (в том числе ждут повтора) и качаются.
    public var left: Int { queued + active }
}

/// Постоянная очередь загрузок (план 09, решение 4): `download_job` из v1 + v7 `retry_at`. Одна задача на источник.
/// Строку списков (ожидающий трек) держит `track_pending`; задача — только порядок, попытки и повтор.
extension LibraryStore {
    /// Повтор после 1-го и 2-го повторяемого сбоя; 3-й — окончательный.
    public static let jobRetryDelays: [TimeInterval] = [30, 120]
    public static var jobMaxAttempts: Int { jobRetryDelays.count + 1 }

    /// Поставить ожидающий трек источника в очередь (нет ожидающего — ничего). Уже в очереди — без изменений;
    /// упавшая или закрытая задача — заново с нуля.
    public func enqueueDownloadJob(provider: Provider, providerID: String, intent: String, at date: Date = .now) throws {
        try db.write { db in
            guard let trackID = try Self.pendingID(db, provider: provider, providerID: providerID) else { return }
            try Self.insertDownloadJob(db, provider: provider, providerID: providerID, trackID: trackID, intent: intent,
                                       stamp: Self.likeStamp(date))
        }
    }

    /// Запуск приложения: «качались», когда его убили, — снова в очереди.
    public func requeueActiveDownloadJobs(at date: Date = .now) throws {
        try db.write { db in
            try db.execute(sql: "UPDATE download_job SET state = 'queued', updated_at = ? WHERE state = 'active'",
                           arguments: [Self.likeStamp(date)])
        }
    }

    /// Взять до `limit` задач, которым пора: свежие лайки первыми. Взятые — 'active', попытка +1, причина у строки
    /// снята. Сироты закрываются: трек уже скачан — 'done', убран из списков — задача удаляется.
    /// `excluding` — источники, которые сейчас ждут (пауза сети YouTube): их задачи остаются в очереди нетронутыми.
    public func takeDownloadJobs(limit: Int, now date: Date = .now, excluding: Set<Provider> = []) throws -> [DownloadJob] {
        let stamp = Self.likeStamp(date)
        let excluded = excluding.map(\.rawValue).sorted()
        return try db.write { db in
            try Self.closeOrphanJobs(db, stamp: stamp)
            let rows = try Row.fetchAll(db, sql: """
                SELECT j.id, j.provider, j.provider_id, j.attempts, j.intent FROM download_job j
                JOIN track_pending tp ON tp.provider = j.provider AND tp.provider_id = j.provider_id
                JOIN track t ON t.id = tp.track_id
                WHERE j.state = 'queued' AND (j.retry_at IS NULL OR j.retry_at <= ?)
                \(excluded.isEmpty ? "" : "AND j.provider NOT IN (\(excluded.map { _ in "?" }.joined(separator: ", ")))")
                ORDER BY t.liked_at IS NULL, t.liked_at DESC, j.rowid
                LIMIT ?
                """, arguments: StatementArguments([stamp] + excluded + [limit])!)
            var jobs: [DownloadJob] = []
            for row in rows {
                let provider: String = row["provider"]
                let providerID: String = row["provider_id"]
                let attempts: Int = row["attempts"]
                let id: String = row["id"]
                try db.execute(sql: """
                    UPDATE download_job SET state = 'active', attempts = attempts + 1, retry_at = NULL, updated_at = ?
                    WHERE id = ?
                    """, arguments: [stamp, id])
                try db.execute(sql: "UPDATE track_pending SET fail_reason = NULL WHERE provider = ? AND provider_id = ?",
                               arguments: [provider, providerID])
                guard let pending = try Row.fetchOne(db, sql: Self.pendingSelect + " WHERE tp.provider = ? AND tp.provider_id = ?",
                                                     arguments: [provider, providerID]).map(Self.decodePending) else { continue }
                jobs.append(DownloadJob(pending: pending, attempts: attempts + 1, intent: row["intent"]))
            }
            return jobs
        }
    }

    /// План 05b: следующие в очереди — только чтение, тот же порядок (свежие лайки первыми), ждущие повтора тоже:
    /// их байты докачает фоновая сессия, а саму задачу потом возьмёт `takeDownloadJobs`. Состояние не меняется.
    public func peekDownloadJobs(limit: Int) throws -> [PendingTrack] {
        try db.read { db in
            try Row.fetchAll(db, sql: Self.pendingSelect + """
                 JOIN download_job j ON j.provider = tp.provider AND j.provider_id = tp.provider_id
                 WHERE j.state = 'queued'
                 ORDER BY t.liked_at IS NULL, t.liked_at DESC, j.rowid
                 LIMIT ?
                """, arguments: [limit]).map(Self.decodePending)
        }
    }

    /// План 05b: байты задачи докачались в фоне — упаковать при первой возможности. Ждущая повтора — сразу в очередь;
    /// упавшая (кроме остановленной пользователем) — заново с нуля, причина у строки снята. Идущая, закрытая
    /// и остановленная — без изменений. Возвращает состояние задачи после вызова (nil — задачи нет).
    @discardableResult
    public func readyDownloadJob(provider: Provider, providerID: String, at date: Date = .now) throws -> DownloadJobState? {
        let stamp = Self.likeStamp(date)
        return try db.write { db in
            guard let row = try Row.fetchOne(db, sql: """
                SELECT id, state, fail_reason FROM download_job WHERE provider = ? AND provider_id = ?
                """, arguments: [provider.rawValue, providerID]) else { return nil }
            let id: String = row["id"]
            let state: DownloadJobState = try Self.decode(row["state"])
            let reason: String? = row["fail_reason"]
            switch state {
            case .queued:
                try db.execute(sql: "UPDATE download_job SET retry_at = NULL, updated_at = ? WHERE id = ?",
                               arguments: [stamp, id])
            case .failed where reason != "stopped":
                try db.execute(sql: """
                    UPDATE download_job SET state = 'queued', attempts = 0, fail_reason = NULL, retry_at = NULL,
                      updated_at = ? WHERE id = ?
                    """, arguments: [stamp, id])
                try db.execute(sql: "UPDATE track_pending SET fail_reason = NULL WHERE provider = ? AND provider_id = ?",
                               arguments: [provider.rawValue, providerID])
            default:
                return state
            }
            return .queued
        }
    }

    /// Итог задачи источника. Нет задачи — nil. Сбой и остановка меняют только идущую; «скачан» закрывает любую
    /// (например, «Повторить» в строке списка). Повторяемый сбой до 3-й попытки — снова в очередь с `retry_at`.
    @discardableResult
    public func finishDownloadJob(provider: Provider, providerID: String, _ outcome: DownloadJobOutcome,
                                  at date: Date = .now) throws -> DownloadJobState? {
        let stamp = Self.likeStamp(date)
        return try db.write { db in
            guard let row = try Row.fetchOne(db, sql: """
                SELECT id, state, attempts FROM download_job WHERE provider = ? AND provider_id = ?
                """, arguments: [provider.rawValue, providerID]) else { return nil }
            let id: String = row["id"]
            let state: DownloadJobState = try Self.decode(row["state"])
            let attempts: Int = row["attempts"]
            let next: DownloadJobState
            var reason: String?
            var retryAt: String?
            switch outcome {
            case .done:
                guard state != .done else { return state }
                next = .done
            case .stopped:
                guard state == .active else { return state }
                (next, reason) = (.failed, "stopped")
            case .deferred(let why, let delay):
                guard state == .active else { return state }
                reason = why
                next = .queued
                retryAt = Self.likeStamp(date.addingTimeInterval(delay))
                try db.execute(sql: "UPDATE download_job SET attempts = MAX(attempts - 1, 0) WHERE id = ?", arguments: [id])
            case .failed(let why, let retryable):
                guard state == .active else { return state }
                reason = why
                if retryable, attempts < Self.jobMaxAttempts {
                    next = .queued
                    retryAt = Self.likeStamp(date.addingTimeInterval(Self.jobRetryDelays[max(attempts - 1, 0)]))
                } else {
                    next = .failed
                }
            }
            try db.execute(sql: """
                UPDATE download_job SET state = ?, fail_reason = ?, retry_at = ?, updated_at = ? WHERE id = ?
                """, arguments: [next.rawValue, reason, retryAt, stamp, id])
            return next
        }
    }

    /// Упавшие — снова в очередь с нуля, причина у строки снята. reasons: «Продолжить» — только эти причины;
    /// nil («Повторить несохранённые») — все. Возвращает, сколько вернулось.
    @discardableResult
    public func requeueDownloadJobs(reasons: Set<String>? = nil, at date: Date = .now) throws -> Int {
        let stamp = Self.likeStamp(date)
        return try db.write { db in
            var count = 0
            for row in try Row.fetchAll(db, sql: """
                SELECT id, provider, provider_id, fail_reason FROM download_job WHERE state = 'failed'
                """) {
                let reason: String? = row["fail_reason"]
                if let reasons, !reasons.contains(reason ?? "") { continue }
                let id: String = row["id"]
                let provider: String = row["provider"]
                let providerID: String = row["provider_id"]
                try db.execute(sql: """
                    UPDATE download_job SET state = 'queued', attempts = 0, fail_reason = NULL, retry_at = NULL,
                      updated_at = ? WHERE id = ?
                    """, arguments: [stamp, id])
                try db.execute(sql: "UPDATE track_pending SET fail_reason = NULL WHERE provider = ? AND provider_id = ?",
                               arguments: [provider, providerID])
                count += 1
            }
            return count
        }
    }

    public func downloadJobCounts() throws -> DownloadJobCounts {
        try db.read { db in
            var counts = DownloadJobCounts()
            for row in try Row.fetchAll(db, sql: "SELECT state, COUNT(*) AS n FROM download_job GROUP BY state") {
                let state: String = row["state"]
                let n: Int = row["n"]
                switch DownloadJobState(rawValue: state) {
                case .queued?: counts.queued = n
                case .active?: counts.active = n
                case .failed?: counts.failed = n
                case .done?: counts.done = n
                case nil: break
                }
            }
            return counts
        }
    }

    /// Ближайший повтор ПОЗЖЕ `date` (уже наступившие берёт насос по ходу) — nil, если ждать нечего.
    public func nextDownloadJobRetry(after date: Date) throws -> Date? {
        try db.read { db in
            try String.fetchOne(db, sql: """
                SELECT MIN(retry_at) FROM download_job WHERE state = 'queued' AND retry_at > ?
                """, arguments: [Self.likeStamp(date)]).flatMap(Self.parseStamp)
        }
    }

    /// Ожидающие без задачи очереди (♥ и плейлисты плана 16) — их продолжает `LibraryLists.resumePending`.
    public func pendingTracksToResume() throws -> [PendingTrack] {
        try db.read { db in
            try Row.fetchAll(db, sql: Self.pendingSelect + """
                 WHERE NOT EXISTS (SELECT 1 FROM download_job j WHERE j.provider = tp.provider
                                   AND j.provider_id = tp.provider_id AND j.state != 'done')
                 ORDER BY tp.requested_at, t.rowid
                """).map(Self.decodePending)
        }
    }

    // MARK: - SQL

    static func insertDownloadJob(_ db: Database, provider: Provider, providerID: String, trackID: String,
                                  intent: String, stamp: String) throws {
        try db.execute(sql: """
            INSERT INTO download_job (id, track_id, provider, provider_id, intent, state, attempts, updated_at)
            VALUES (?, ?, ?, ?, ?, 'queued', 0, ?)
            ON CONFLICT(provider, provider_id) DO UPDATE SET track_id = excluded.track_id, state = 'queued', attempts = 0,
              fail_reason = NULL, retry_at = NULL, updated_at = excluded.updated_at
            WHERE download_job.state IN ('failed', 'done')
            """, arguments: [newID(), trackID, provider.rawValue, providerID, intent, stamp])
    }

    static func closeOrphanJobs(_ db: Database, stamp: String) throws {
        let orphan = """
            state != 'done' AND NOT EXISTS (SELECT 1 FROM track_pending tp
              WHERE tp.provider = download_job.provider AND tp.provider_id = download_job.provider_id)
            """
        try db.execute(sql: """
            UPDATE download_job SET state = 'done', fail_reason = NULL, retry_at = NULL, updated_at = ?
            WHERE \(orphan) AND EXISTS (SELECT 1 FROM passport p
              WHERE p.provider = download_job.provider AND p.provider_id = download_job.provider_id)
            """, arguments: [stamp])
        try db.execute(sql: "DELETE FROM download_job WHERE \(orphan)")
    }
}
