import Foundation
import GRDB
import Testing
import Core
@testable import Library

/// Гейт SS1 (план 23): экспорт → импорт в СВЕЖУЮ пустую библиотеку воспроизводит её точно — треки, лайки, порядок
/// плейлистов, журнал, правки анализа, миксапы, Яндекс, подписки, «Итоги», «Плейлист дня», «Распознанное»,
/// таблицы будущих версий; файлы полного уровня — байт в байт.
@Suite(.serialized, .cleansTemp)
struct BackupRoundTripTests {
    /// Схема «следующей версии» на обеих сторонах: таблица, которой нет в реестре, и новый столбец известной таблицы.
    /// Ссылка на трек — без внешнего ключа, как у `daily_mix` (у будущей таблицы с ключом своё правило перекачки).
    static func addFutureSchema(_ store: LibraryStore) throws {
        try store.db.write { db in
            try db.execute(sql: """
                CREATE TABLE future_thing (id TEXT PRIMARY KEY, track_id TEXT, value REAL, note TEXT);
                ALTER TABLE playlist ADD COLUMN future_note TEXT;
                """)
        }
    }

    /// Библиотека A со всем, что умеет приложение, плюс строки «будущей» схемы.
    static func libraryA() throws -> (LibraryStore, LibraryFixture) {
        let a = try backupStore("ss1-a")
        try addFutureSchema(a)
        let fx = try buildRealisticLibrary(a)
        try a.db.write { db in
            try db.execute(sql: "INSERT INTO future_thing VALUES ('f1', ?, 1.5, 'раз'), ('f2', NULL, NULL, NULL)",
                           arguments: [fx.saved[0]])
            try db.execute(sql: "UPDATE playlist SET future_note = 'заметка' WHERE id = ?", arguments: [fx.playlists[0]])
        }
        return (a, fx)
    }

    static let settings = BackupValue.object(["player.localEngine": .object(["bool": .bool(true)]),
                                              "quality.step": .object(["string": .string("max")])])
    static let equalizer = BackupValue.object(["schemaVersion": .int(1), "enabled": .bool(true)])
    static let sections: [String: BackupValue] = [
        "mashupStyles": .object(["project-1": .object(["lanes": .object([:]), "clips": .object([:])])]),
        "sourceAliases": .object(["youtube:yt01abcdefg": .string("archive:folk1950/track01.mp3")]),
    ]

    @Test(arguments: ImportMode.allCases, [false, true])
    func fullBackupReproducesTheLibraryExactly(mode: ImportMode, viaZip: Bool) throws {
        let (a, fx) = try Self.libraryA()
        let folder = try LibraryExporter.export(store: a, level: .full, into: TempFiles.url("ss1-out"),
                                                appVersion: "1.0", appBuild: "12", settings: Self.settings,
                                                equalizer: Self.equalizer, sections: Self.sections)
        var source = folder
        if viaZip {
            source = TempFiles.url("ss1", suffix: ".zip")
            try BackupZip.zip(folder: folder, to: source)
        }
        let b = try backupStore("ss1-b")
        try Self.addFutureSchema(b)
        let package = try BackupPackage.open(source, scratch: TempFiles.url("ss1-scratch"))
        #expect(package.backup.settings == Self.settings)
        #expect(package.backup.equalizer == Self.equalizer)
        #expect(package.backup.sections == Self.sections)
        #expect(package.backup.appBuild == "12")

        let preview = try b.previewImport(package, mode: mode)
        #expect(try tables(b).values.allSatisfy(\.isEmpty), "предпросмотр ничего не пишет")
        #expect(try libraryFiles(b).isEmpty)

        let report = try b.importBackup(package, mode: mode)
        #expect(report.summary == preview, "предпросмотр — тот же проход")
        let trackCount = try a.db.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM track") } ?? 0
        #expect(report.summary.tracksInBackup == trackCount)
        #expect(report.summary.restoredWithFiles == fx.saved.count)
        #expect(report.summary.queuedForDownload == fx.pending.count)
        #expect(report.summary.unsourced.isEmpty)
        #expect(report.summary.unknownTables.isEmpty)
        #expect(report.summary.skippedRows == 0)
        #expect(report.summary.otherTables["future_thing"] == 2)
        #expect((report.snapshot != nil) == (mode == .replace))
        #expect(report.setAside == 0)

        // Таблицы — строка в строку, в том же порядке вставки; файлы — байт в байт.
        let expected = try tables(a)
        let sizes = expected.mapValues(\.count)
        #expect(sizes["track"] == fx.saved.count + fx.pending.count)
        #expect(sizes["playlist_item"] == 10 && sizes["journal_mark"] == 10 && sizes["plays"] == 24)
        #expect(sizes["mashup_clip"] == 3 && sizes["mashup_source"] == 1 && sizes["yandex_entry"] == 3)
        #expect(sizes["artist_release"] == 2 && sizes["stat_event"] == 5 && sizes["daily_mix"] == 6)
        #expect(sizes["recognized_song"] == 2 && sizes["future_thing"] == 2 && sizes["cover"] == 7)
        #expect(try libraryFiles(a).count == fx.saved.count + 7 * 2 + 1)
        let actual = try tables(b)
        #expect(Set(actual.keys) == Set(expected.keys))
        for (table, rows) in expected {
            #expect(actual[table] == rows, "таблица \(table)")
        }
        #expect(try libraryFiles(b) == libraryFiles(a))
        #expect(try b.exportBackup(level: .full).sources == a.exportBackup(level: .full).sources)

        // Ожидающие — снова в очереди загрузок.
        let jobs = try b.db.read { try Row.fetchAll($0, sql: "SELECT track_id, intent, state FROM download_job") }
        #expect(Set(jobs.map { $0["track_id"] as String }) == Set(fx.pending))
        #expect(jobs.allSatisfy { ($0["intent"] as String) == "backup" && ($0["state"] as String) == "queued" })

        // Правки анализа ждут первого анализа: фоновый догон в B — те же правки, что в A.
        #expect(try b.exportBackup(level: .full).analysisEdits.isEmpty)
        try Self.replayAnalysis(from: a, into: b)
        #expect(try b.exportBackup(level: .full).analysisEdits == a.exportBackup(level: .full).analysisEdits)
        #expect(PendingAnalysisEdits.load(b.paths).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: PendingAnalysisEdits.url(b.paths).path(percentEncoded: false)))
    }

    /// Повторный импорт той же копии ничего не удваивает.
    @Test func importingTheSameBackupTwiceChangesNothing() throws {
        let (a, _) = try Self.libraryA()
        let folder = try LibraryExporter.export(store: a, level: .full, into: TempFiles.url("ss1-out"))
        let b = try backupStore("ss1-b")
        try Self.addFutureSchema(b)
        let package = try BackupPackage.open(folder, scratch: TempFiles.url("ss1-scratch"))
        try b.importBackup(package, mode: .merge)
        let once = try tables(b)
        let files = try libraryFiles(b)
        let again = try b.importBackup(package, mode: .merge)
        #expect(try tables(b) == once)
        #expect(try libraryFiles(b) == files)
        #expect(again.filesCopied == 0)
        #expect(again.summary.restoredWithFiles == 0 && again.summary.queuedForDownload == 0)
        #expect(again.summary.newPlays == 0 && again.summary.newMarks == 0 && again.summary.newPlaylists == 0)
    }

    /// SS1 уровня «Только данные»: файлов нет — треки с источником встают в очередь загрузок, «нет источника» —
    /// списком. После загрузок (как `DownloadJobs`: `takeDownloadJobs` → `commitVersion` → `settlePending`)
    /// библиотека та же: названия, исполнители, альбомы, годы, номера, даты добавления (порядок «Треков»), лайки,
    /// плейлисты в прежнем порядке, журнал по источникам, клипы миксапа, правки анализа.
    @Test func dataBackupComesBackThroughTheDownloadQueue() throws {
        let (a, fx) = try Self.libraryA()
        let folder = try LibraryExporter.export(store: a, level: .data, into: TempFiles.url("ss1-out"))
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
        #expect(names == [LibraryBackup.fileName])
        let b = try backupStore("ss1-b")
        try Self.addFutureSchema(b)
        let package = try BackupPackage.open(folder.appending(path: LibraryBackup.fileName),
                                             scratch: TempFiles.url("ss1-scratch"))
        let report = try b.importBackup(package, mode: .merge)
        let redownloadable = fx.saved.count - fx.unsourcedTitles.count
        #expect(report.summary.restoredWithFiles == 0)
        #expect(report.summary.queuedForDownload == redownloadable + fx.pending.count)
        #expect(report.summary.unsourced.sorted() == fx.unsourcedTitles.sorted())
        #expect(report.filesCopied == 0)

        // Очередь: все ожидающие.
        let counts = try b.downloadJobCounts()
        #expect(counts.queued == redownloadable + fx.pending.count)

        // «Скачиваем» — как DownloadJobs, кроме двух ожидавших ещё в A.
        let waitingInA = try a.db.read { try String.fetchAll($0, sql: "SELECT provider || ':' || provider_id FROM track_pending") }
        var downloaded = 0
        while true {
            let jobs = try b.takeDownloadJobs(limit: 5)
            if jobs.isEmpty { break }
            for job in jobs {
                let pending = job.pending
                if waitingInA.contains("\(pending.provider.rawValue):\(pending.providerID)") {
                    try b.finishDownloadJob(provider: pending.provider, providerID: pending.providerID,
                                            .failed(reason: "network", retryable: false))
                    continue
                }
                let original = try Self.originalVersion(in: a, provider: pending.provider, providerID: pending.providerID)
                let temporary = FileNaming.temporaryURL(base: b.paths.musicDir.appending(path: UUID().uuidString.lowercased()),
                                                        ext: "caf")
                try FileManager.default.createDirectory(at: b.paths.musicDir, withIntermediateDirectories: true)
                try original.write(to: temporary)
                let version = PackedVersion(id: temporary.deletingPathExtension().deletingPathExtension().lastPathComponent,
                                            temporaryURL: temporary, codec: .opus, kbps: 137, mode: .remux,
                                            step: .transparent, sizeBytes: Int64(original.count), loudnessLUFS: -9,
                                            peakDB: -0.5, gainDB: -5)
                let track = NewTrack(title: pending.title, artistName: pending.artistName, albumTitle: pending.albumTitle,
                                     durationMs: pending.durationMs,
                                     passport: Passport(provider: pending.provider, providerID: pending.providerID,
                                                        source: SourceInfo(codec: .opus, container: .webm, kbps: 137,
                                                                           lossless: false, sampleRate: 48_000),
                                                        fetchedAt: .now),
                                     cover: nil, albumBrowseID: pending.albumBrowseID, artists: pending.artists)
                let id = try b.commitVersion(version, newTrack: track)
                #expect(try b.settlePending(provider: pending.provider, providerID: pending.providerID, into: id))
                try b.finishDownloadJob(provider: pending.provider, providerID: pending.providerID, .done)
                downloaded += 1
            }
        }
        #expect(downloaded == redownloadable)
        try Self.replayAnalysis(from: a, into: b)

        // Треки по источнику: всё, кроме своих файлов и рендера (их нет), и двух ожидающих (ждут, как в A).
        // «Проверь» распознавания (status) не переносится: скачанный трек распознаётся заново.
        let restored = try Self.tracksBySource(b, status: false)
        let original = try Self.tracksBySource(a, status: false).filter { !$0.key.hasPrefix("import:") && !$0.key.hasPrefix("mashup:") }
        #expect(restored == original)
        // Порядок «Треков» (дата добавления): тот же.
        let orderA = try Self.order(a).filter { original.keys.contains($0) }
        #expect(try Self.order(b) == orderA)
        // Плейлисты: те же строки в том же порядке, по источнику.
        #expect(try Self.playlists(b) == Self.playlists(a))
        // Журнал: те же прослушивания (трек, ставший ожидающим, — поток того же источника; «Недавнее» узнаёт его
        // по паспорту), отметки лайков.
        #expect(try Self.plays(b) == Self.plays(a))
        #expect(try Self.marks(b) == Self.marks(a))
        // Клипы миксапа: на скачанные треки и их текущие версии.
        #expect(try Self.clips(b) == Self.clips(a))
        // Правки анализа — по источнику.
        let editsA = try a.exportBackup(level: .data).analysisEdits.map { "\($0.source ?? "")|\($0.tempoFix ?? "")|\($0.downbeatShift)" }
        let editsB = try b.exportBackup(level: .data).analysisEdits.map { "\($0.source ?? "")|\($0.tempoFix ?? "")|\($0.downbeatShift)" }
        #expect(Set(editsB) == Set(editsA))
        // Прочее — как было.
        for table in ["yandex_track", "yandex_entry", "yandex_playlist", "yandex_mark", "followed_artist", "artist_release",
                      "stat_event", "recognized_song", "future_thing"] {
            #expect(try tables(b)[table] == tables(a)[table], "таблица \(table)")
        }
    }

    // MARK: - Помощники

    /// Фоновый анализ в B: те же записи, что в A, но без правок (как их пишет анализатор) — правки придут из копии.
    static func replayAnalysis(from a: LibraryStore, into b: LibraryStore) throws {
        let rows = try a.db.read { db in
            try Row.fetchAll(db, sql: """
                SELECT ta.*, p.provider || ':' || p.provider_id AS source FROM track_analysis ta
                JOIN passport p ON p.track_id = ta.track_id ORDER BY ta.rowid
                """)
        }
        for row in rows {
            let source: String = row["source"]
            let target = try b.db.read { db in
                try Row.fetchOne(db, sql: """
                    SELECT fv.id, fv.track_id FROM passport p JOIN file_version fv ON fv.track_id = p.track_id AND fv.is_current = 1
                    WHERE p.provider || ':' || p.provider_id = ?
                    """, arguments: [source])
            }
            guard let target else { continue }
            var record = LibraryStore.analysisRecord(row)
            record.fileVersionID = target["id"]
            record.trackID = target["track_id"]
            record.userTempoFix = nil
            record.userDownbeatShift = 0
            try b.saveAnalysis(record)
        }
    }

    static func originalVersion(in store: LibraryStore, provider: Provider, providerID: String) throws -> Data {
        let relative = try store.db.read { db in
            try String.fetchOne(db, sql: """
                SELECT fv.rel_path FROM passport p JOIN file_version fv ON fv.track_id = p.track_id AND fv.is_current = 1
                WHERE p.provider = ? AND p.provider_id = ?
                """, arguments: [provider.rawValue, providerID])
        }
        return try Data(contentsOf: store.paths.url(forRelativePath: try #require(relative)))
    }

    /// Скачанные треки: источник → поля, которые видит пользователь.
    static func tracksBySource(_ store: LibraryStore, status: Bool = true) throws -> [String: String] {
        try store.db.read { db in
            var out: [String: String] = [:]
            for row in try Row.fetchAll(db, sql: """
                SELECT p.provider || ':' || p.provider_id AS source, t.title, ar.name AS artist, al.title AS album,
                       al.year AS album_year, t.year, t.track_no, t.liked_at, t.created_at, t.artists, t.status
                FROM track t JOIN passport p ON p.track_id = t.id
                LEFT JOIN artist ar ON ar.id = t.artist_id LEFT JOIN album al ON al.id = t.album_id
                """) {
                let values: [String] = ["title", "artist", "album", "album_year", "year", "track_no", "liked_at",
                                        "created_at", "artists"].map { column in
                    row[column].map { "\($0)" } ?? "∅"
                }
                out[row["source"]] = (values + (status ? [row["status"] as String] : [])).joined(separator: " | ")
            }
            return out
        }
    }

    static func order(_ store: LibraryStore) throws -> [String] {
        try store.db.read { db in
            try String.fetchAll(db, sql: """
                SELECT p.provider || ':' || p.provider_id FROM track t JOIN passport p ON p.track_id = t.id
                ORDER BY t.created_at, t.rowid
                """)
        }
    }

    /// Плейлист → источники строк по позиции (ожидающий — по `track_pending`).
    static func playlists(_ store: LibraryStore) throws -> [String: [String]] {
        try store.db.read { db in
            var out: [String: [String]] = [:]
            for row in try Row.fetchAll(db, sql: """
                SELECT pl.id, pl.name, COALESCE(p.provider || ':' || p.provider_id, tp.provider || ':' || tp.provider_id) AS source,
                       pi.position
                FROM playlist pl LEFT JOIN playlist_item pi ON pi.playlist_id = pl.id
                LEFT JOIN passport p ON p.track_id = pi.track_id LEFT JOIN track_pending tp ON tp.track_id = pi.track_id
                ORDER BY pl.id, pi.position
                """) {
                let key = "\(row["id"] as String) \(row["name"] as String)"
                out[key, default: []] += (row["source"] as String?).map { ["\($0)@\(row["position"] as Double)"] } ?? []
            }
            return out
        }
    }

    /// Прослушивания: id → ключ источника (трек — по паспорту, поток — stream_id) и подробности.
    static func plays(_ store: LibraryStore) throws -> [String] {
        try store.db.read { db in
            try Row.fetchAll(db, sql: """
                SELECT pl.*, COALESCE(p.provider || ':' || p.provider_id, pl.stream_id) AS key FROM plays pl
                LEFT JOIN passport p ON p.track_id = pl.track_id ORDER BY pl.started_at, pl.id
                """).map { row in
                ["id", "key", "started_at", "played_seconds", "end_reason", "source", "context", "route", "utc_offset",
                 "end_position", "seek_count", "beat_transition", "title"].map { row[$0].map { "\($0)" } ?? "∅" }
                    .joined(separator: " | ")
            }
        }
    }

    static func marks(_ store: LibraryStore) throws -> [String] {
        try store.db.read { db in
            try String.fetchAll(db, sql: """
                SELECT COALESCE(p.provider || ':' || p.provider_id, tp.provider || ':' || tp.provider_id) || ' ' || m.kind || ' ' || m.at
                FROM journal_mark m LEFT JOIN passport p ON p.track_id = m.track_id
                LEFT JOIN track_pending tp ON tp.track_id = m.track_id ORDER BY m.at, m.kind
                """)
        }
    }

    /// Клипы: источник трека, версия — текущая ли у этого трека, остальное как есть.
    static func clips(_ store: LibraryStore) throws -> [String] {
        try store.db.read { db in
            try Row.fetchAll(db, sql: """
                SELECT c.id, p.provider || ':' || p.provider_id AS source, fv.is_current, c.in_s, c.out_s, c.at_beat
                FROM mashup_clip c LEFT JOIN passport p ON p.track_id = c.source_track_id
                LEFT JOIN file_version fv ON fv.id = c.source_file_version_id AND fv.track_id = c.source_track_id
                ORDER BY c.id
                """).map { row in
                ["id", "source", "is_current", "in_s", "out_s", "at_beat"].map { row[$0].map { "\($0)" } ?? "∅" }
                    .joined(separator: " | ")
            }
        }
    }
}
