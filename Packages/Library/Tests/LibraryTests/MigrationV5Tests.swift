import Foundation
import GRDB
import Testing
import Core
@testable import Library

/// v5 (план 17) поверх базы v4: только новые таблицы, ничего не теряется; перед миграцией — копия v4.
@Suite(.serialized)
struct MigrationV5Tests {
    @Test func v4LibraryGainsAnalysisAndMashupTablesAndKeepsACopy() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "mig5-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = StoragePaths(root: root)
        try paths.createDirectories()
        let pool = try DatabasePool(path: paths.databaseURL.path(percentEncoded: false))
        try Schema.migrator().migrate(pool, upTo: "v4")
        try pool.write { db in
            try db.execute(sql: """
                INSERT INTO track (id, title, duration_ms, status, gain_db, created_at)
                  VALUES ('t1', 'Кукушка', 400000, 'ok', -3, '2026-12-05T18:02:11Z');
                INSERT INTO passport (track_id, provider, provider_id, source_codec, source_container, source_kbps,
                  source_lossless, source_sample_rate, fetched_at)
                  VALUES ('t1', 'youtube', 'v1', 'opus', 'webm', 137, 0, 48000, '2026-12-05T18:02:11Z');
                INSERT INTO file_version (id, track_id, rel_path, codec, kbps, mode, step, size_bytes, is_current,
                  created_at)
                  VALUES ('f1', 't1', 'Music/f1.caf', 'opus', 137, 'remux', 'transparent', 6000000, 1, '2026-12-05T18:02:11Z');
                """)
        }
        try pool.close()

        let store = try LibraryStore(paths: paths)
        #expect(try store.db.read { try Schema.migrator().appliedMigrations($0) } == Schema.migrator().migrations)
        #expect(try store.allTracks().map(\.id) == ["t1"])
        for table in ["track_analysis", "mashup_project", "mashup_lane", "mashup_clip", "mashup_source"] {
            #expect(try store.db.read { try $0.tableExists(table) }, "нет \(table)")
        }
        #expect(try store.filesNeedingAnalysis(limit: 10).map(\.fileVersionID) == ["f1"])
        let backup = paths.backupDir.appending(path: "pre-migration-v5.sqlite")
        let copy = try DatabaseQueue(path: backup.path(percentEncoded: false))
        try copy.read { (db: Database) throws in
            #expect(try Schema.migrator().appliedMigrations(db) == ["v1", "v2", "v3", "v4"])
            #expect(try db.tableExists("track_analysis") == false)
        }
        try copy.close()
    }

    /// База, где v6 (журнал, план 03) применена раньше, чем появилась v5: v5 доезжает при следующем открытии,
    /// журнал цел, копия — pre-migration-v5.
    @Test func v6BeforeV5StillGetsV5() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "mig56-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = StoragePaths(root: root)
        try paths.createDirectories()
        let pool = try DatabasePool(path: paths.databaseURL.path(percentEncoded: false))
        try Schema.migrator().migrate(pool, upTo: "v4")
        try pool.write { db in
            try db.execute(sql: Schema.v6)
            try db.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES ('v6')")
            try db.execute(sql: """
                INSERT INTO plays (id, stream_id, title, started_at, end_reason, source)
                  VALUES ('p1', 'youtube:abc', 'Песня', '2026-12-06T10:00:00.000Z', 'finished', 'stream')
                """)
        }
        try pool.close()

        let store = try LibraryStore(paths: paths)
        #expect(Set(try store.db.read { try Schema.migrator().appliedMigrations($0) }) == Set(Schema.migrator().migrations))
        #expect(try store.db.read { try $0.tableExists("track_analysis") && $0.tableExists("mashup_project") })
        #expect(try store.db.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM plays") } == 1)
        #expect(FileManager.default.fileExists(atPath: paths.backupDir.appending(path: "pre-migration-v5.sqlite")
            .path(percentEncoded: false)))
    }
}
