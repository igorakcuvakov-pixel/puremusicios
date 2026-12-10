import Foundation
import GRDB
import Core

/// Текущая версия файла трека — кандидат на перепаковку (план 07).
public struct RepackCandidate: Equatable, Sendable {
    public var trackID: String
    public var versionID: String
    /// "Music/<id>.<ext>".
    public var relativePath: String
    public var codec: Codec
    public var kbps: Int
    /// Ступень, записанная в `file_version.step`; незнакомая строка — nil.
    public var step: QualityStep?
    public var sizeBytes: Int64
    public var durationMs: Int
    /// ISO-8601 UTC (`track.created_at`): строки сравниваются как даты.
    public var createdAt: String
    public var sourceKbps: Int
    public var sourceLossless: Bool
    /// План 26: подкаст — «Ужать подкасты» берёт только их.
    public var isPodcast: Bool

    public init(trackID: String, versionID: String, relativePath: String, codec: Codec, kbps: Int, step: QualityStep?,
                sizeBytes: Int64, durationMs: Int, createdAt: String, sourceKbps: Int, sourceLossless: Bool,
                isPodcast: Bool = false) {
        self.trackID = trackID
        self.versionID = versionID
        self.relativePath = relativePath
        self.codec = codec
        self.kbps = kbps
        self.step = step
        self.sizeBytes = sizeBytes
        self.durationMs = durationMs
        self.createdAt = createdAt
        self.sourceKbps = sourceKbps
        self.sourceLossless = sourceLossless
        self.isPodcast = isPodcast
    }
}

/// Слушаемость трека по журналу (`plays`, план 03).
public struct ListenStat: Equatable, Sendable {
    public var listenedMs: Int64
    /// ISO-8601 UTC последнего начала прослушивания.
    public var lastPlayedAt: String?

    public init(listenedMs: Int64, lastPlayedAt: String?) {
        self.listenedMs = listenedMs
        self.lastPlayedAt = lastPlayedAt
    }
}

extension LibraryStore {
    /// По строке на трек с текущей версией файла (ожидающие без файла сюда не попадают), старые сверху.
    public func repackCandidates() throws -> [RepackCandidate] {
        try db.read { db in
            try Row.fetchAll(db, sql: """
                SELECT t.id AS track_id, t.duration_ms, t.created_at, t.kind,
                       fv.id AS version_id, fv.rel_path, fv.codec, fv.kbps, fv.step, fv.size_bytes,
                       p.source_kbps, p.source_lossless
                FROM track t
                JOIN file_version fv ON fv.track_id = t.id AND fv.is_current = 1
                LEFT JOIN passport p ON p.track_id = t.id
                ORDER BY t.created_at, t.id
                """).compactMap { row in
                guard let codec = Codec(rawValue: row["codec"]) else { return nil }
                let lossless: Int? = row["source_lossless"]
                let step: String = row["step"]
                return RepackCandidate(
                    trackID: row["track_id"], versionID: row["version_id"], relativePath: row["rel_path"], codec: codec,
                    kbps: row["kbps"], step: QualityStep(rawValue: step), sizeBytes: row["size_bytes"],
                    durationMs: row["duration_ms"], createdAt: row["created_at"],
                    sourceKbps: row["source_kbps"] ?? row["kbps"], sourceLossless: (lossless ?? 0) != 0,
                    isPodcast: (row["kind"] as String?) == TrackKind.podcast.rawValue)
            }
        }
    }

    /// Слушаемость по журналу `plays`: трек → сумма прослушанного и последнее начало. Пустой журнал — пусто.
    public func listeningStats() throws -> [String: ListenStat] {
        try db.read { db in
            var stats: [String: ListenStat] = [:]
            for row in try Row.fetchAll(db, sql: """
                SELECT track_id, SUM(played_seconds) AS seconds, MAX(started_at) AS last
                FROM plays WHERE track_id IS NOT NULL GROUP BY track_id
                """) {
                let seconds: Double = row["seconds"] ?? 0
                stats[row["track_id"]] = ListenStat(listenedMs: Int64((seconds * 1_000).rounded()), lastPlayedAt: row["last"])
            }
            return stats
        }
    }

    /// Σ размеров текущих версий — сколько места занимает музыка.
    public func totalCurrentBytes() throws -> Int64 {
        try db.read { db in
            try Int64.fetchOne(db, sql: "SELECT COALESCE(SUM(size_bytes), 0) FROM file_version WHERE is_current = 1") ?? 0
        }
    }

    /// Заменяет текущую версию трека новой одной транзакцией. Порядок: tmp → rename в "Music/<id>.<ext>" → транзакция
    /// (новая строка file_version становится текущей, всё, что ссылалось на старую, переезжает на новую, старая строка
    /// удаляется) → удаление старого файла. Трек, его громкость (gain_db, loudness) и `track.status` не меняются:
    /// перепаковка не должна сдвигать уровень.
    /// Переезжают: анализ (`track_analysis` — тот же звук, доли и тональность от битрейта не зависят, ручные правки
    /// «×2/÷2» и сдвиг доли сохраняются) и клипы миксапов (`mashup_clip.source_file_version_id`, секунды те же).
    /// Остальные ссылки — по `track_id` (plays, плейлисты, Яндекс, очередь загрузок) — не меняются.
    /// Транзакция упала (версию уже заменили — `versionChanged`) → переименованный файл убирается, старая версия цела.
    public func replaceVersion(trackID: String, oldVersionID: String, with version: PackedVersion,
                               now: Date = .now) throws {
        guard let finalURL = FileNaming.finalURL(fromTemporary: version.temporaryURL) else {
            throw LibraryError.notTemporary(version.temporaryURL.lastPathComponent)
        }
        guard let relativePath = paths.relativePath(of: finalURL) else {
            throw LibraryError.outsideDocuments(finalURL.lastPathComponent)
        }
        let fm = FileManager.default
        guard !fm.fileExists(atPath: finalURL.path(percentEncoded: false)) else {
            throw LibraryError.fileExists(finalURL.lastPathComponent)
        }
        try fm.moveItem(at: version.temporaryURL, to: finalURL)
        let oldPath: String
        do {
            oldPath = try db.write { db in
                guard let old = try String.fetchOne(db, sql: """
                    SELECT rel_path FROM file_version WHERE id = ? AND track_id = ? AND is_current = 1
                    """, arguments: [oldVersionID, trackID]) else {
                    throw LibraryError.versionChanged(trackID)
                }
                try db.execute(sql: "UPDATE file_version SET is_current = 0 WHERE id = ?", arguments: [oldVersionID])
                try db.execute(sql: """
                    INSERT INTO file_version (id, track_id, rel_path, codec, kbps, mode, step, size_bytes, zimtohrli_ratio,
                                              is_current, created_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, NULL, 1, ?)
                    """, arguments: [version.id, trackID, relativePath, version.codec.rawValue, version.kbps,
                                     version.mode.rawValue, version.step.rawValue, version.sizeBytes, Self.iso(now)])
                try db.execute(sql: "UPDATE track_analysis SET file_version_id = ? WHERE file_version_id = ?",
                               arguments: [version.id, oldVersionID])
                try db.execute(sql: "UPDATE mashup_clip SET source_file_version_id = ? WHERE source_file_version_id = ?",
                               arguments: [version.id, oldVersionID])
                try db.execute(sql: "DELETE FROM file_version WHERE id = ?", arguments: [oldVersionID])
                return old
            }
        } catch {
            try? fm.removeItem(at: finalURL)
            throw error
        }
        // Сбой удаления — сирота, её подберёт StartupSweep.
        do {
            try fm.removeItem(at: paths.url(forRelativePath: oldPath))
        } catch {
            DebugLog.append("repack \(trackID) stage=remove-old file=\(oldPath) error=\(String(reflecting: error))",
                            paths: paths)
        }
    }
}
