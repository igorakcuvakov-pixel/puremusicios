import Foundation
import GRDB
import Testing
import Core
@testable import Library

/// v4 (план 13) поверх базы v3: только новые таблицы, ничего не теряется; перед миграцией — копия v3.
@Suite(.serialized)
struct MigrationV4Tests {
    @Test func v3LibraryGainsLyricsTablesAndKeepsACopy() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "mig4-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = StoragePaths(root: root)
        try paths.createDirectories()
        let pool = try DatabasePool(path: paths.databaseURL.path(percentEncoded: false))
        try Schema.migrator().migrate(pool, upTo: "v3")
        try pool.write { db in
            try db.execute(sql: """
                INSERT INTO artist (id, name, sort_name) VALUES ('ar1', 'Кино', 'кино');
                INSERT INTO track (id, title, artist_id, duration_ms, status, gain_db, created_at, artists)
                  VALUES ('t1', 'Кукушка', 'ar1', 400000, 'ok', -3, '2026-12-05T18:02:11Z', NULL);
                INSERT INTO passport (track_id, provider, provider_id, source_codec, source_container, source_kbps,
                  source_lossless, source_sample_rate, fetched_at)
                  VALUES ('t1', 'youtube', 'v1', 'opus', 'webm', 137, 0, 48000, '2026-12-05T18:02:11Z');
                INSERT INTO file_version (id, track_id, rel_path, codec, kbps, mode, step, size_bytes, is_current,
                  created_at)
                  VALUES ('f1', 't1', 'Music/f1.ogg', 'opus', 137, 'remux', 'transparent', 6000000, 1, '2026-12-05T18:02:11Z');
                INSERT INTO track_fts (track_id, title, artist, album) VALUES ('t1', 'кукушка', 'кино', '');
                """)
        }
        try pool.close()

        let store = try LibraryStore(paths: paths)
        #expect(try store.db.read { try Schema.migrator().appliedMigrations($0) } == Schema.migrator().migrations)
        #expect(try store.allTracks().map(\.id) == ["t1"])
        #expect(try store.lyrics(trackID: "t1") == nil)                        // LRCLIB ещё не спрашивали
        #expect(try store.db.read { try $0.tableExists("track_lyrics") && $0.tableExists("lyrics_fts") })
        let backup = paths.backupDir.appending(path: "pre-migration-v4.sqlite")
        let copy = try DatabaseQueue(path: backup.path(percentEncoded: false))
        try copy.read { (db: Database) throws in
            #expect(try Schema.migrator().appliedMigrations(db) == ["v1", "v2", "v3"])
            #expect(try db.tableExists("track_lyrics") == false)
            #expect(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM track") == 1)
        }
        try copy.close()
    }
}
