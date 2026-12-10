import Foundation
import GRDB
import Testing
import Core
@testable import Library

/// v12 (план 21, «Итоги») поверх базы v11: строки журнала целы, новые столбцы у них NULL, есть `stat_event`;
/// перед миграцией — копия.
@Suite(.serialized, .cleansTemp)
struct MigrationV12Tests {
    @Test func v11JournalGainsStatsColumnsAndEventsAndACopy() throws {
        let paths = StoragePaths(root: TempFiles.url("mig12"))
        try paths.createDirectories()
        let pool = try DatabasePool(path: paths.databaseURL.path(percentEncoded: false))
        try Schema.migrator().migrate(pool, upTo: "v11")
        try pool.write { db in
            try db.execute(sql: """
                INSERT INTO plays (id, stream_id, title, artist, started_at, played_seconds, end_reason, source)
                VALUES ('old', 'youtube:ok1', 'Airbag', 'Radiohead', '2026-12-01T20:00:00.000Z', 120.5, 'skipped', 'stream')
                """)
        }
        try pool.close()

        let store = try LibraryStore(paths: paths)
        try store.db.read { db throws in
            let row = try #require(try Row.fetchOne(db, sql: "SELECT * FROM plays WHERE id = 'old'"))
            #expect(row["played_seconds"] as Double == 120.5)
            #expect(row["end_reason"] as String == "skipped")
            for column in ["context", "route", "played_file", "utc_offset", "end_position", "seek_count",
                           "beat_transition"] {
                #expect(row.hasColumn(column))
                #expect(row[column] as DatabaseValue == .null)
            }
            #expect(try db.tableExists("stat_event"))
            #expect(try db.indexes(on: "stat_event").contains { $0.columns == ["kind", "at"] })
        }
        #expect(try store.db.read { try Schema.migrator().appliedMigrations($0) }.contains("v12"))
        let backup = paths.backupDir.appending(path: "pre-migration-v12.sqlite")
        #expect(FileManager.default.fileExists(atPath: backup.path(percentEncoded: false)))

        // Старая строка читается «Итогами»: NULL — неизвестно, а не ноль.
        let journal = try store.statsJournal()
        let play = try #require(journal.plays.first)
        #expect(play.itemKey == "youtube:ok1" && play.context == nil && play.route == nil && play.seekCount == nil)
        #expect(play.playedFile == nil && play.endPosition == nil && play.beatTransition == nil && play.utcOffset == nil)
    }
}
