import Foundation
import GRDB
import Core

/// Строка `track_analysis` (v5, спека миксапов §4.1): сводка анализа версии файла + BLOB признаков.
/// Формат BLOB знает пакет Analysis (`TrackAnalysis`); библиотека хранит его как есть.
public struct AnalysisRecord: Equatable, Sendable {
    public var fileVersionID: String
    public var trackID: String
    /// 'dsp-1' | 'project'.
    public var analyzer: String
    public var analyzerVersion: Int
    public var tempoBPM: Double?
    public var tempoConfidence: Double?
    public var firstDownbeatSeconds: Double?
    public var meter: Int?
    public var downbeatConfidence: Double?
    public var keyPitchClass: Int?
    /// 'major' | 'minor'.
    public var keyMode: String?
    public var keyConfidence: Double?
    /// NULL | 'x2' | 'half'.
    public var userTempoFix: String?
    public var userDownbeatShift: Int
    public var features: Data
    public var createdAt: String

    public init(fileVersionID: String, trackID: String, analyzer: String, analyzerVersion: Int, tempoBPM: Double?,
                tempoConfidence: Double?, firstDownbeatSeconds: Double?, meter: Int?, downbeatConfidence: Double?,
                keyPitchClass: Int?, keyMode: String?, keyConfidence: Double?, userTempoFix: String? = nil,
                userDownbeatShift: Int = 0, features: Data, createdAt: String = "") {
        self.fileVersionID = fileVersionID
        self.trackID = trackID
        self.analyzer = analyzer
        self.analyzerVersion = analyzerVersion
        self.tempoBPM = tempoBPM
        self.tempoConfidence = tempoConfidence
        self.firstDownbeatSeconds = firstDownbeatSeconds
        self.meter = meter
        self.downbeatConfidence = downbeatConfidence
        self.keyPitchClass = keyPitchClass
        self.keyMode = keyMode
        self.keyConfidence = keyConfidence
        self.userTempoFix = userTempoFix
        self.userDownbeatShift = userDownbeatShift
        self.features = features
        self.createdAt = createdAt
    }
}

/// Сводка анализа без BLOB: для отбора кандидатов «Подобрать» по всей библиотеке.
public struct AnalysisSummary: Equatable, Sendable {
    public var fileVersionID: String
    public var trackID: String
    public var title: String
    public var artistName: String?
    public var durationMs: Int
    public var tempoBPM: Double?
    public var tempoConfidence: Double?
    public var keyPitchClass: Int?
    public var keyMode: String?
    public var keyConfidence: Double?
    public var userTempoFix: String?

    public init(fileVersionID: String, trackID: String, title: String, artistName: String?, durationMs: Int,
                tempoBPM: Double?, tempoConfidence: Double?, keyPitchClass: Int?, keyMode: String?, keyConfidence: Double?,
                userTempoFix: String?) {
        self.fileVersionID = fileVersionID
        self.trackID = trackID
        self.title = title
        self.artistName = artistName
        self.durationMs = durationMs
        self.tempoBPM = tempoBPM
        self.tempoConfidence = tempoConfidence
        self.keyPitchClass = keyPitchClass
        self.keyMode = keyMode
        self.keyConfidence = keyConfidence
        self.userTempoFix = userTempoFix
    }
}

/// Текущая версия файла трека, у которой ещё нет анализа (фоновый догон).
public struct PendingAnalysis: Equatable, Sendable {
    public var fileVersionID: String
    public var trackID: String
    public var relativePath: String
}

extension LibraryStore {
    /// Записать анализ версии. Ручные правки (×2, ÷2, сдвиг сильной доли) не теряются: если у записи их нет,
    /// берутся с прежней строки той же версии или, при перепаковке, с последней строки того же трека (§4.1).
    /// Версии нет — trackNotFound (трек удалили, пока шёл анализ).
    /// План 23: правок нет и здесь — берётся правка из резервной копии, ждущая этот источник (`PendingAnalysisEdits`).
    public func saveAnalysis(_ record: AnalysisRecord, now: Date = .now) throws {
        let waiting = PendingAnalysisEdits.load(paths)
        let consumed: String? = try db.write { db in
            var used: String?
            guard try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM file_version WHERE id = ? AND track_id = ?)",
                                    arguments: [record.fileVersionID, record.trackID]) == true else {
                throw LibraryError.trackNotFound(record.trackID)
            }
            var fix = record.userTempoFix
            var shift = record.userDownbeatShift
            if fix == nil, shift == 0, let previous = try Row.fetchOne(db, sql: """
                SELECT user_tempo_fix, user_downbeat_shift FROM track_analysis
                WHERE file_version_id = ? OR track_id = ?
                ORDER BY (file_version_id = ?) DESC, created_at DESC LIMIT 1
                """, arguments: [record.fileVersionID, record.trackID, record.fileVersionID]) {
                fix = previous["user_tempo_fix"]
                shift = previous["user_downbeat_shift"]
            }
            if fix == nil, shift == 0, !waiting.isEmpty,
               let key = try String.fetchOne(db, sql: "SELECT provider || ':' || provider_id FROM passport WHERE track_id = ?",
                                             arguments: [record.trackID]),
               let edit = waiting[key] {
                (fix, shift, used) = (edit.tempoFix, edit.downbeatShift, key)
            }
            try db.execute(sql: """
                INSERT OR REPLACE INTO track_analysis (file_version_id, track_id, analyzer, analyzer_version, tempo_bpm,
                  tempo_conf, first_downbeat_s, meter, downbeat_conf, key_pc, key_mode, key_conf, user_tempo_fix,
                  user_downbeat_shift, features, created_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, arguments: [record.fileVersionID, record.trackID, record.analyzer, record.analyzerVersion,
                                 record.tempoBPM, record.tempoConfidence, record.firstDownbeatSeconds, record.meter,
                                 record.downbeatConfidence, record.keyPitchClass, record.keyMode, record.keyConfidence,
                                 fix, shift, record.features, Self.iso(now)])
            return used
        }
        if let consumed { PendingAnalysisEdits.remove(consumed, paths: paths) }
    }

    /// Анализ версии файла; nil — ещё не анализировалась.
    public func analysis(fileVersionID: String) throws -> AnalysisRecord? {
        try db.read { db in
            try Row.fetchOne(db, sql: "SELECT * FROM track_analysis WHERE file_version_id = ?",
                             arguments: [fileVersionID]).map(Self.analysisRecord)
        }
    }

    /// Анализ текущей версии трека; nil — нет трека или анализа.
    public func currentAnalysis(trackID: String) throws -> AnalysisRecord? {
        try db.read { db in
            try Row.fetchOne(db, sql: """
                SELECT ta.* FROM track_analysis ta
                JOIN file_version fv ON fv.id = ta.file_version_id AND fv.is_current = 1
                WHERE ta.track_id = ?
                """, arguments: [trackID]).map(Self.analysisRecord)
        }
    }

    /// Все анализы текущих версий одним запросом (прогрев `TransitionLibrary` без N+1 транзакций).
    public func currentAnalyses() throws -> [String: AnalysisRecord] {
        try db.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT ta.* FROM track_analysis ta
                JOIN file_version fv ON fv.id = ta.file_version_id AND fv.is_current = 1
                """)
            var out: [String: AnalysisRecord] = [:]
            out.reserveCapacity(rows.count)
            for row in rows {
                let record = Self.analysisRecord(row)
                out[record.trackID] = record
            }
            return out
        }
    }

    /// Число строк в `track_analysis` (быстрая проверка, появились ли новые анализы с прошлого прогрева).
    public func analysisCount() throws -> Int {
        try db.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM track_analysis") ?? 0 }
    }

    /// Правки пользователя: «Темп ×2/÷2» и сдвиг сильной доли. Переживают повторный анализ (`saveAnalysis`).
    public func setAnalysisUserFix(fileVersionID: String, tempoFix: String?, downbeatShift: Int) throws {
        try db.write { db in
            try db.execute(sql: """
                UPDATE track_analysis SET user_tempo_fix = ?, user_downbeat_shift = ? WHERE file_version_id = ?
                """, arguments: [tempoFix, downbeatShift, fileVersionID])
        }
    }

    /// Сводки анализа текущих версий всех треков библиотеки (без BLOB), новые сверху.
    public func analysisSummaries() throws -> [AnalysisSummary] {
        try db.read { db in
            try Row.fetchAll(db, sql: """
                SELECT ta.file_version_id, ta.track_id, ta.tempo_bpm, ta.tempo_conf, ta.key_pc, ta.key_mode, ta.key_conf,
                       ta.user_tempo_fix, t.title, t.duration_ms, a.name AS artist_name
                FROM track_analysis ta
                JOIN file_version fv ON fv.id = ta.file_version_id AND fv.is_current = 1
                JOIN track t ON t.id = ta.track_id
                LEFT JOIN artist a ON a.id = t.artist_id
                ORDER BY t.created_at DESC, t.rowid DESC
                """).map { row in
                AnalysisSummary(fileVersionID: row["file_version_id"], trackID: row["track_id"], title: row["title"],
                                artistName: row["artist_name"], durationMs: row["duration_ms"],
                                tempoBPM: row["tempo_bpm"], tempoConfidence: row["tempo_conf"],
                                keyPitchClass: row["key_pc"], keyMode: row["key_mode"], keyConfidence: row["key_conf"],
                                userTempoFix: row["user_tempo_fix"])
            }
        }
    }

    /// Текущие версии без анализа, новые сверху (фоновый догон берёт по одной). `excluding` — версии, которые
    /// в этой сессии уже не прочитались: их догон не повторяет. Подкасты (план 26) не анализируются: темп и доли речи
    /// не нужны ни переходам, ни миксапам, а проход по часовому файлу дорог.
    public func filesNeedingAnalysis(limit: Int, excluding: Set<String> = []) throws -> [PendingAnalysis] {
        try db.read { db in
            try Row.fetchAll(db, sql: """
                SELECT fv.id, fv.track_id, fv.rel_path FROM file_version fv
                WHERE fv.is_current = 1
                  AND NOT EXISTS (SELECT 1 FROM track_analysis ta WHERE ta.file_version_id = fv.id)
                  AND NOT EXISTS (SELECT 1 FROM track t WHERE t.id = fv.track_id AND t.kind = 'podcast')
                ORDER BY fv.created_at DESC, fv.rowid DESC
                """).lazy
                .map { PendingAnalysis(fileVersionID: $0["id"], trackID: $0["track_id"], relativePath: $0["rel_path"]) }
                .filter { !excluding.contains($0.fileVersionID) }
                .prefix(limit)
                .map { $0 }
        }
    }

    /// Сколько текущих версий ещё без анализа (без подкастов).
    public func analysisBacklogCount() throws -> Int {
        try db.read { db in
            try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM file_version fv WHERE fv.is_current = 1
                  AND NOT EXISTS (SELECT 1 FROM track_analysis ta WHERE ta.file_version_id = fv.id)
                  AND NOT EXISTS (SELECT 1 FROM track t WHERE t.id = fv.track_id AND t.kind = 'podcast')
                """) ?? 0
        }
    }

    /// Текущая версия файла трека: id и путь; nil — трека нет.
    public func currentFileVersion(trackID: String) throws -> (id: String, relativePath: String)? {
        try db.read { db in
            try Row.fetchOne(db, sql: "SELECT id, rel_path FROM file_version WHERE track_id = ? AND is_current = 1",
                             arguments: [trackID]).map { ($0["id"], $0["rel_path"]) }
        }
    }

    /// Путь файла версии (любой, не только текущей); nil — версии нет.
    public func fileVersionPath(id: String) throws -> String? {
        try db.read { db in
            try String.fetchOne(db, sql: "SELECT rel_path FROM file_version WHERE id = ?", arguments: [id])
        }
    }

    static func analysisRecord(_ row: Row) -> AnalysisRecord {
        AnalysisRecord(fileVersionID: row["file_version_id"], trackID: row["track_id"], analyzer: row["analyzer"],
                       analyzerVersion: row["analyzer_version"], tempoBPM: row["tempo_bpm"],
                       tempoConfidence: row["tempo_conf"], firstDownbeatSeconds: row["first_downbeat_s"],
                       meter: row["meter"], downbeatConfidence: row["downbeat_conf"], keyPitchClass: row["key_pc"],
                       keyMode: row["key_mode"], keyConfidence: row["key_conf"], userTempoFix: row["user_tempo_fix"],
                       userDownbeatShift: row["user_downbeat_shift"], features: row["features"],
                       createdAt: row["created_at"])
    }
}
