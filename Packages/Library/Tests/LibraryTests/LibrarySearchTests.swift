import Foundation
import GRDB
import Testing
import Core
@testable import Library

/// Поиск по библиотеке (план 03, G7): FTS5 по названию, исполнителю и альбому, префиксы, ё → е.
@Suite(.serialized, .cleansTemp)
struct LibrarySearchTests {
    @discardableResult
    func save(_ store: LibraryStore, _ title: String, artist: String, album: String?, video: String,
              credits: [ArtistCredit] = []) throws -> String {
        var track = NewTrack.kino(videoID: video, artist: artist, album: album)
        track.title = title
        track.artists = credits
        return try store.commitVersion(.sample(id: "f-\(video)", temporaryURL: makeTemporaryFile(store, name: "f-\(video)")),
                                       newTrack: track)
    }

    @Test func patternQuotesEachWordAsRequiredPrefix() {
        #expect(LibraryStore.ftsPattern("Звёзд  сол", column: nil) == "\"звезд\"* AND \"сол\"*")
        #expect(LibraryStore.ftsPattern("ok-comp", column: "album") == "album : \"ok\"* AND album : \"comp\"*")
        #expect(LibraryStore.ftsPattern("\"*()", column: nil) == nil)               // одни знаки — искать нечего
        #expect(LibraryStore.ftsPattern("  ", column: nil) == nil)
    }

    @Test func findsByTitleArtistAndAlbumWithPrefixesAndYo() throws {
        let store = try makeTempStore()
        let star = try save(store, "Звезда по имени Солнце", artist: "Кино", album: "Звезда по имени Солнце", video: "a1")
        let blood = try save(store, "Группа крови", artist: "Кино", album: "Группа крови", video: "a2")
        let airbag = try save(store, "Airbag", artist: "Radiohead", album: "OK Computer", video: "a3")
        let yo = try save(store, "Ёлка", artist: "Ёлка", album: nil, video: "a4")

        #expect(try store.search("звез сол").tracks == [star])
        #expect(Set(try store.search("кино").tracks) == [star, blood])
        #expect(Set(try store.search("кино").artistTracks) == [star, blood])
        #expect(try store.search("кино").albumTracks.isEmpty)
        #expect(try store.search("ok comp").albumTracks == [airbag])
        #expect(try store.search("елк").tracks == [yo])                            // ё → е с обеих сторон
        #expect(try store.search("ЁЛКА").artistTracks == [yo])
        #expect(try store.search("nothing").tracks.isEmpty)
        #expect(try store.search("!!!") == .empty)
    }

    @Test func separateCreditsAreSearchableAsArtist() throws {
        let store = try makeTempStore()
        let id = try save(store, "Песня", artist: "Кино", album: nil, video: "b1",
                          credits: [ArtistCredit(name: "Кино"), ArtistCredit(name: "Виктор Цой")])
        #expect(try store.search("цой").artistTracks == [id])
    }

    @Test func deletedTrackIsNotFound() throws {
        let store = try makeTempStore()
        let id = try save(store, "Кукушка", artist: "Кино", album: nil, video: "c1")
        try store.deleteTrack(id: id)
        #expect(try store.search("кукушка").tracks.isEmpty)
    }
}

/// v6 (план 03) поверх базы v4: журнал `plays`, данные и поиск как были; перед миграцией — копия.
@Suite(.serialized, .cleansTemp)
struct MigrationV6Tests {
    @Test func v4LibraryGainsPlaysKeepsSearchAndACopy() throws {
        let paths = StoragePaths(root: TempFiles.url("mig6"))
        try paths.createDirectories()
        let pool = try DatabasePool(path: paths.databaseURL.path(percentEncoded: false))
        try Schema.migrator().migrate(pool, upTo: "v4")
        try pool.write { db in
            try db.execute(sql: """
                INSERT INTO artist (id, name, sort_name) VALUES ('ar1', 'Кино', 'кино');
                INSERT INTO album (id, title, artist_id) VALUES ('al1', 'Последний герой', 'ar1');
                INSERT INTO track (id, title, artist_id, album_id, duration_ms, status, gain_db, created_at, artists)
                  VALUES ('t1', 'Кукушка', 'ar1', 'al1', 400000, 'ok', -3, '2026-12-05T18:02:11Z', NULL);
                INSERT INTO passport (track_id, provider, provider_id, source_codec, source_container, source_kbps,
                  source_lossless, source_sample_rate, fetched_at)
                  VALUES ('t1', 'youtube', 'v1', 'opus', 'webm', 137, 0, 48000, '2026-12-05T18:02:11Z');
                INSERT INTO file_version (id, track_id, rel_path, codec, kbps, mode, step, size_bytes, is_current,
                  created_at)
                  VALUES ('f1', 't1', 'Music/f1.ogg', 'opus', 137, 'remux', 'transparent', 6000000, 1, '2026-12-05T18:02:11Z');
                INSERT INTO track_fts (track_id, title, artist, album) VALUES ('t1', 'кукушка', 'кино', 'последний герой');
                """)
        }
        try pool.close()

        let store = try LibraryStore(paths: paths)
        #expect(try store.db.read { try $0.tableExists("plays") })
        #expect(try store.search("последний").albumTracks == ["t1"])                // строка v1 ищется как была
        #expect(try store.recentPlays().isEmpty)                                    // журнал начинается с пустого
        // Копия — перед первой миграцией после v4 (v5 миксапов регистрирует свой поток).
        let next = try #require(Schema.migrator().migrations.first { !["v1", "v2", "v3", "v4"].contains($0) })
        let backup = paths.backupDir.appending(path: "pre-migration-\(next).sqlite")
        let copy = try DatabaseQueue(path: backup.path(percentEncoded: false))
        try copy.read { (db: Database) throws in
            #expect(try Schema.migrator().appliedMigrations(db) == ["v1", "v2", "v3", "v4"])
            #expect(try db.tableExists("plays") == false)
        }
        try copy.close()
    }
}
