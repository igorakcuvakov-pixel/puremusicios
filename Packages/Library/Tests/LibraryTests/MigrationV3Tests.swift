import Foundation
import GRDB
import Testing
import Core
@testable import Library

/// v3 поверх настоящей базы v2 (как на iPhone пользователя, сборка 8): ничего не теряется; перед миграцией — копия.
struct MigrationV3Tests {
    func paths() -> StoragePaths {
        StoragePaths(root: FileManager.default.temporaryDirectory
            .appending(path: "mig-\(UUID().uuidString)", directoryHint: .isDirectory))
    }

    /// Обложка альбома в базе v2 (sha256 — 64 hex-знака, как у Covers/<sha256>.heic).
    static let coverSHA = String(repeating: "9b41", count: 16)

    /// База v2: два трека альбома с обложкой, плейлист со строкой, отметка лайка, прослушивание и задание загрузки —
    /// то, что могло накопиться до плана 16.
    func makeV2(_ paths: StoragePaths) throws {
        try paths.createDirectories()
        let pool = try DatabasePool(path: paths.databaseURL.path(percentEncoded: false))
        try Schema.migrator().migrate(pool, upTo: "v2")
        try pool.write { db in
            try db.execute(sql: """
                INSERT INTO artist (id, name, sort_name) VALUES ('ar1', 'Кино', 'кино');
                INSERT INTO cover (id, sha256, source, width, height, tint_hex)
                  VALUES ('c1', '\(Self.coverSHA)', 'youtube_frame', 544, 544, '#6b2f17');
                INSERT INTO album (id, title, artist_id, year, cover_id, browse_id)
                  VALUES ('al1', 'Группа крови', 'ar1', 1988, 'c1', 'MPREb_x');
                INSERT INTO track (id, title, artist_id, album_id, duration_ms, liked_at, status, gain_db, created_at)
                  VALUES ('t1', 'Кукушка', 'ar1', 'al1', 400000, NULL, 'ok', -3, '2026-12-05T18:02:11Z'),
                         ('t2', 'Группа крови', 'ar1', 'al1', 280000, NULL, 'ok', -4, '2026-12-05T18:03:11Z');
                INSERT INTO passport (track_id, provider, provider_id, source_codec, source_container, source_kbps,
                  source_lossless, source_sample_rate, fetched_at)
                  VALUES ('t1', 'youtube', 'v1', 'opus', 'webm', 137, 0, 48000, '2026-12-05T18:02:11Z'),
                         ('t2', 'youtube', 'v2', 'opus', 'webm', 137, 0, 48000, '2026-12-05T18:03:11Z');
                INSERT INTO file_version (id, track_id, rel_path, codec, kbps, mode, step, size_bytes, is_current,
                  created_at)
                  VALUES ('f1', 't1', 'Music/f1.ogg', 'opus', 137, 'remux', 'transparent', 6000000, 1, '2026-12-05T18:02:11Z'),
                         ('f2', 't2', 'Music/f2.ogg', 'opus', 137, 'remux', 'transparent', 4000000, 1, '2026-12-05T18:03:11Z');
                INSERT INTO track_fts (track_id, title, artist, album) VALUES ('t1', 'кукушка', 'кино', 'группа крови');
                INSERT INTO playlist (id, name, created_at) VALUES ('p1', 'Дорога', '2026-12-05T18:04:00Z');
                INSERT INTO playlist_item (playlist_id, track_id, position) VALUES ('p1', 't2', 1.0);
                INSERT INTO journal_mark (track_id, at, kind) VALUES ('t1', '2026-12-05T18:05:00Z', 'like');
                INSERT INTO journal_play (track_id, started_at, ended_at, listened_ms, duration_ms, end_reason, context,
                  route, local_hour, weekday)
                  VALUES ('t1', '2026-12-05T18:06:00Z', '2026-12-05T18:12:40Z', 400000, 400000, 'finished', 'library',
                          'speaker', 21, 6);
                INSERT INTO download_job (id, track_id, provider, provider_id, intent, state, fail_reason, attempts,
                  updated_at)
                  VALUES ('j1', 't2', 'youtube', 'v2', 'save', 'done', NULL, 1, '2026-12-05T18:03:11Z');
                """)
        }
        try pool.close()
    }

    @Test func v2LibraryMigratesWithoutLossAndKeepsACopy() throws {
        let paths = paths()
        try makeV2(paths)
        let store = try LibraryStore(paths: paths)
        let tracks = try store.allTracks()
        #expect(tracks.map(\.id) == ["t2", "t1"])
        #expect(tracks.allSatisfy { $0.artists.isEmpty && $0.artistName == "Кино" && $0.albumTitle == "Группа крови" })
        #expect(try store.albums().map(\.browseID) == ["MPREb_x"])
        let counts = try store.db.read { db in
            try ["playlist", "playlist_item", "journal_mark", "track_fts", "passport", "file_version"].map {
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \($0)") ?? -1
            }
        }
        #expect(counts == [1, 1, 1, 1, 2, 2])
        #expect(try store.db.read { try Schema.migrator().appliedMigrations($0) } == Schema.migrator().migrations)
        // Копия — та самая база v2: данные есть, таблицы v3 нет.
        let backup = paths.backupDir.appending(path: "pre-migration-v3.sqlite")
        let copy = try DatabaseQueue(path: backup.path(percentEncoded: false))
        try copy.read { (db: Database) throws in
            #expect(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM track") == 2)
            #expect(try db.tableExists("track_pending") == false)
            #expect(try Schema.migrator().appliedMigrations(db) == ["v1", "v2"])
        }
        try copy.close()
    }

    /// Ни одна строка v2 не теряется и не меняется: в каждой таблице v2 после миграции — те же строки с теми же
    /// значениями (у `track` — плюс пустая колонка `artists`); обложка альбома по-прежнему у его треков.
    @Test func everyV2RowSurvivesTheMigration() throws {
        let paths = paths()
        try makeV2(paths)
        let tables = ["artist", "cover", "album", "track", "passport", "file_version", "track_fts", "playlist",
                      "playlist_item", "journal_mark", "journal_play", "download_job"]
        func dump(_ reader: some DatabaseReader, _ columns: [String: [String]]) throws -> [String: [[DatabaseValue]]] {
            try reader.read { db in
                var rows: [String: [[DatabaseValue]]] = [:]
                for table in tables {
                    let list = columns[table, default: []].joined(separator: ", ")
                    rows[table] = try Row.fetchAll(db, sql: "SELECT \(list) FROM \(table) ORDER BY rowid")
                        .map { Array($0.databaseValues) }
                }
                return rows
            }
        }
        func describe(_ rows: [String: [[DatabaseValue]]]) -> String {
            tables.map { "\($0)=\(rows[$0]?.count ?? -1)" }.joined(separator: " ")
        }
        let v2 = try DatabaseQueue(path: paths.databaseURL.path(percentEncoded: false))
        let columns = try v2.read { db in
            try Dictionary(uniqueKeysWithValues: tables.map { ($0, try db.columns(in: $0).map(\.name)) })
        }
        let before = try dump(v2, columns)
        try v2.close()
        #expect(tables.allSatisfy { before[$0]?.isEmpty == false })               // в каждой таблице есть данные

        let store = try LibraryStore(paths: paths)
        let after = try dump(store.db, columns)
        print("MigrationV3 rows before (v2): \(describe(before))")
        print("MigrationV3 rows after  (v3): \(describe(after))")
        #expect(after == before)
        #expect(try store.db.read { try String?.fetchAll($0, sql: "SELECT artists FROM track") } == [nil, nil])
        #expect(try store.allTracks().map(\.coverSHA256) == [Self.coverSHA, Self.coverSHA])
        #expect(try store.albums().map(\.coverSHA256) == [Self.coverSHA])
    }

    /// Копия не записалась (на месте папки Backup — файл) — миграции нет: ошибка наверх, база v2 как была.
    @Test func failedCopyLeavesTheV2DatabaseUntouched() throws {
        let paths = paths()
        try makeV2(paths)
        try Data("не папка".utf8).write(to: paths.backupDir)
        #expect(throws: (any Error).self) { try LibraryStore(paths: paths) }
        let v2 = try DatabaseQueue(path: paths.databaseURL.path(percentEncoded: false))
        try v2.read { (db: Database) throws in
            #expect(try Schema.migrator().appliedMigrations(db) == ["v1", "v2"])
            #expect(try db.tableExists("track_pending") == false)
            #expect(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM track") == 2)
        }
        try v2.close()
    }

    @Test func freshInstallAndSecondLaunchMakeNoCopy() throws {
        let store = try makeStore()
        let backups = store.paths.backupDir.path(percentEncoded: false)
        #expect(!FileManager.default.fileExists(atPath: backups))
        _ = try LibraryStore(paths: store.paths)                       // второй запуск: мигрировать нечего
        #expect(!FileManager.default.fileExists(atPath: backups))
        #expect(backups.hasSuffix("/Documents/Backup"))
    }

    @Test func savedTrackKeepsItsArtists() throws {
        let store = try makeStore()
        var track = NewTrack.kino(artist: "slō и twilight")
        track.artists = [ArtistCredit(name: "slō", browseID: "UCicBs5c3f4rp7dcc-Oo7Fmg"),
                         ArtistCredit(name: "twilight", browseID: "UCOrkwQACtky11RKcEXzXXjw")]
        let file = try makeTemporaryFile(store, name: "f1")
        try store.commitVersion(.sample(id: "f1", temporaryURL: file), newTrack: track)
        #expect(try store.allTracks().first?.artists == track.artists)
        let stored = try store.db.read { try String.fetchOne($0, sql: "SELECT artists FROM track") }
        #expect(stored == #"[{"browseID":"UCicBs5c3f4rp7dcc-Oo7Fmg","name":"slō"},{"browseID":"UCOrkwQACtky11RKcEXzXXjw","name":"twilight"}]"#)
        let plain = try makeTemporaryFile(store, name: "f2")
        try store.commitVersion(.sample(id: "f2", temporaryURL: plain), newTrack: .kino(videoID: "other"))
        #expect(try store.db.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM track WHERE artists IS NULL") } == 1)
    }
}
