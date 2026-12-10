import Foundation
import GRDB
import Testing
import Core
@testable import Library

/// v7 (план 09) поверх базы предыдущей версии: таблицы Яндекса, у download_job — retry_at и один источник на задачу;
/// старые задачи целы; перед миграцией — копия.
@Suite(.serialized, .cleansTemp)
struct MigrationV7Tests {
    @Test func previousLibraryGainsYandexTablesAndACopy() throws {
        let paths = StoragePaths(root: TempFiles.url("mig7"))
        try paths.createDirectories()
        let migrations = Schema.migrator().migrations
        let index = try #require(migrations.firstIndex(of: "v7"))
        let pool = try DatabasePool(path: paths.databaseURL.path(percentEncoded: false))
        try Schema.migrator().migrate(pool, upTo: migrations[index - 1])
        try pool.write { db in
            try db.execute(sql: """
                INSERT INTO download_job (id, track_id, provider, provider_id, intent, state, attempts, updated_at)
                VALUES ('j1', NULL, 'youtube', 'v1', 'save', 'queued', 0, '2026-12-05T18:02:11Z')
                """)
        }
        try pool.close()

        let store = try LibraryStore(paths: paths)
        try store.db.read { db throws in
            for table in ["yandex_track", "yandex_entry", "yandex_playlist", "yandex_mark"] {
                #expect(try db.tableExists(table))
            }
            #expect(try String.fetchOne(db, sql: "SELECT state FROM download_job WHERE id = 'j1'") == "queued")
            #expect(try db.columns(in: "download_job").contains { $0.name == "retry_at" })
        }
        #expect(throws: (any Error).self) {                       // один источник — одна задача
            try store.db.write { db in
                try db.execute(sql: """
                    INSERT INTO download_job (id, provider, provider_id, intent, state, updated_at)
                    VALUES ('j2', 'youtube', 'v1', 'save', 'queued', '2026-12-05T18:02:11Z')
                    """)
            }
        }
        let backup = paths.backupDir.appending(path: "pre-migration-v7.sqlite")
        #expect(FileManager.default.fileExists(atPath: backup.path(percentEncoded: false)))
    }
}
