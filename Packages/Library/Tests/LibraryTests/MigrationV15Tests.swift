import Foundation
import GRDB
import Testing
import Core
@testable import Library

/// v15 (план 26, «Подкасты») поверх базы v14: столбцы вида и продолжения, разовый шаг данных по правилу
/// (видео YouTube длиннее 600 с — подкаст; песня каталога, короткое видео, другой источник — музыка); копия.
@Suite(.serialized, .cleansTemp)
struct MigrationV15Tests {
    /// Трек с паспортом и текущей версией: (id, длительность мс, провайдер, альбом).
    func insert(_ db: Database, _ id: String, ms: Int, provider: String = "youtube", album: String? = nil) throws {
        try db.execute(sql: """
            INSERT INTO track (id, title, album_id, duration_ms, status, gain_db, created_at)
              VALUES (?, ?, ?, ?, 'ok', 0, '2026-12-05T18:00:00Z');
            INSERT INTO passport (track_id, provider, provider_id, source_codec, source_container, source_kbps,
              source_lossless, source_sample_rate, fetched_at)
              VALUES (?, ?, ?, 'opus', 'webm', 137, 0, 48000, '2026-12-05T18:00:00Z');
            INSERT INTO file_version (id, track_id, rel_path, codec, kbps, mode, step, size_bytes, is_current, created_at)
              VALUES (?, ?, ?, 'opus', 137, 'remux', 'transparent', 1000, 1, '2026-12-05T18:00:00Z');
            """, arguments: [id, "Запись \(id)", album, ms, id, provider, "pid-\(id)", "f-\(id)", id, "Music/f-\(id).ogg"])
    }

    @Test func v14LibraryGainsKindAndLongVideosBecomePodcasts() throws {
        let paths = StoragePaths(root: TempFiles.url("mig15"))
        try paths.createDirectories()
        let pool = try DatabasePool(path: paths.databaseURL.path(percentEncoded: false))
        try Schema.migrator().migrate(pool, upTo: "v14")
        try pool.write { db in
            try db.execute(sql: """
                INSERT INTO album (id, title, browse_id) VALUES ('cat', 'Close to the Edge', 'MPREb_cte');
                INSERT INTO album (id, title, browse_id) VALUES ('rec', 'Распознанный альбом', NULL);
                """)
            try insert(db, "talk", ms: 4_350_000)                       // интервью 1 ч 12 мин — видео
            try insert(db, "edge601", ms: 601_000)                      // 601 с — подкаст
            try insert(db, "edge600", ms: 600_000)                      // ровно 600 с — музыка (строго больше)
            try insert(db, "edge599", ms: 599_000)                      // 599 с — музыка
            try insert(db, "prog", ms: 1_116_000, album: "cat")        // 18:36 песня каталога — музыка
            try insert(db, "recognized", ms: 900_000, album: "rec")    // видео, альбом без каталога — подкаст
            try insert(db, "archive", ms: 3_600_000, provider: "archive")   // не YouTube — музыка
        }
        try pool.close()

        let store = try LibraryStore(paths: paths)
        let kinds = Dictionary(uniqueKeysWithValues: try store.allTracks().map { ($0.id, $0.kind) })
        #expect(kinds == ["talk": .podcast, "edge601": .podcast, "edge600": .music, "edge599": .music,
                          "prog": .music, "recognized": .podcast, "archive": .music])
        #expect(try store.allTracks().allSatisfy { !$0.kindManual })
        let states = try store.podcastStates()
        #expect(Set(states.keys) == ["talk", "edge601", "recognized"])
        #expect(states.values.allSatisfy { $0.resumeSeconds == nil && $0.resumeAt == nil && !$0.played })
        #expect(try store.db.read { try Schema.migrator().appliedMigrations($0) }.contains("v15"))
        // Копия перед миграцией — та самая база v14: столбца kind в ней нет.
        let backup = paths.backupDir.appending(path: "pre-migration-v15.sqlite")
        let copy = try DatabaseQueue(path: backup.path(percentEncoded: false))
        try copy.read { (db: Database) throws in
            #expect(try db.columns(in: "track").contains { $0.name == "kind" } == false)
            #expect(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM track") == 7)
        }
        try copy.close()
    }

    @Test func freshInstallHasColumnsWithDefaults() throws {
        let store = try LibraryStore(paths: StoragePaths(root: TempFiles.url("fresh15")))
        try store.db.read { db throws in
            let columns = try db.columns(in: "track").map(\.name)
            for name in ["kind", "kind_manual", "resume_seconds", "resume_at", "played"] {
                #expect(columns.contains(name))
            }
        }
    }
}
