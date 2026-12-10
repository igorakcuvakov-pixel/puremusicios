import Foundation
import GRDB
import Testing
import Core
@testable import Library

struct LibraryStoreTests {
    @Test func migrationCreatesWholeSchemaV1() throws {
        let store = try makeStore()
        let names = try store.db.read { db in
            try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type IN ('table', 'index') ORDER BY name")
        }
        for table in ["artist", "cover", "album", "track", "passport", "file_version", "playlist", "playlist_item",
                      "journal_play", "journal_mark", "download_job", "track_fts", "one_current", "passport_source"] {
            #expect(names.contains(table), "нет \(table)")
        }
        let trackColumns = try store.db.read { db in try db.columns(in: "track").map(\.name) }
        #expect(trackColumns.contains("peak_db"))
        #expect(!trackColumns.contains("true_peak_db"))
    }

    @Test func commitNewTrackRenamesFileAndWritesOneTransaction() throws {
        let store = try makeStore()
        let tmp = try makeTemporaryFile(store, name: "f001")
        let trackID = try store.commitVersion(.sample(id: "f001", temporaryURL: tmp), newTrack: .kino(),
                                              now: Date(timeIntervalSince1970: 1_796_493_731))
        let final = store.paths.musicDir.appending(path: "f001.caf")
        #expect(!FileManager.default.fileExists(atPath: tmp.path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(atPath: final.path(percentEncoded: false)))

        let tracks = try store.allTracks()
        #expect(tracks.count == 1)
        let t = try #require(tracks.first)
        #expect(t.id == trackID)
        #expect(t.title == "Звезда по имени Солнце")
        #expect(t.artistName == "Кино")
        #expect(t.albumTitle == "Звезда по имени Солнце")
        #expect(t.durationMs == 225_000)
        #expect(t.gainDB == -5.1)
        #expect(t.peakDB == -0.3)                     // запас по пику для авто-громкости эквалайзера
        #expect(t.createdAt == "2026-12-05T18:02:11Z")
        #expect(t.fileRelativePath == "Music/f001.caf")
        #expect(t.codec == .opus)
        #expect(t.kbps == 137)
        #expect(t.sizeBytes == 3_876_625)
        #expect(t.coverSHA256 == CoverRecord.sample().sha256)
        #expect(t.coverTintHex == "#6b2f17")
        #expect(t.sourceKey == "youtube:xK3pQ9mZ2aB")

        try store.db.read { db in
            let v = try #require(try Row.fetchOne(db, sql: "SELECT * FROM file_version"))
            #expect(v["id"] as String == "f001")
            #expect(v["mode"] as String == "remux")
            #expect(v["step"] as String == "transparent")
            #expect(v["is_current"] as Int == 1)
            let p = try #require(try Row.fetchOne(db, sql: "SELECT * FROM passport"))
            #expect(p["provider"] as String == "youtube")
            #expect(p["source_codec"] as String == "opus")
            #expect(p["source_kbps"] as Int == 137)
            #expect(p["source_lossless"] as Int == 0)
            #expect(p["fetched_at"] as String == "2026-12-05T18:01:40Z")
            let tr = try #require(try Row.fetchOne(db, sql: "SELECT status, peak_db, loudness_lufs FROM track"))
            #expect(tr["status"] as String == "ok")
            #expect(tr["peak_db"] as Double == -0.3)
            // FTS: нормализованный текст, поиск по префиксу (§4.4).
            let hit = try String.fetchOne(db, sql: "SELECT track_id FROM track_fts WHERE track_fts MATCH ?", arguments: ["звез*"])
            #expect(hit == trackID)
        }
    }

    @Test func artistIsReusedAcrossCase() throws {
        let store = try makeStore()
        try store.commitVersion(.sample(id: "v1", temporaryURL: makeTemporaryFile(store, name: "v1")),
                                newTrack: .kino(videoID: "aaaaaaaaaaa", artist: "КИНО"))
        try store.commitVersion(.sample(id: "v2", temporaryURL: makeTemporaryFile(store, name: "v2")),
                                newTrack: .kino(videoID: "bbbbbbbbbbb", artist: "Кино"))
        let counts = try store.db.read { db in
            (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM artist")!, try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM album")!,
             try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM cover")!)
        }
        #expect(counts.0 == 1)   // «КИНО» и «Кино» — один артист (sort_name «кино»)
        #expect(counts.1 == 1)
        #expect(counts.2 == 1)   // одна обложка на диске и в базе (cover.sha256 уникален)
        #expect(try store.allTracks().count == 2)
    }

    @Test func trackWithoutAlbumKeepsCoverOnTrack() throws {
        let store = try makeStore()
        try store.commitVersion(.sample(id: "v1", temporaryURL: makeTemporaryFile(store, name: "v1")),
                                newTrack: .kino(album: nil))
        let t = try #require(try store.allTracks().first)
        #expect(t.albumTitle == nil)
        #expect(t.coverSHA256 == CoverRecord.sample().sha256)
    }

    @Test func findsTrackByPassport() throws {
        let store = try makeStore()
        let id = try store.commitVersion(.sample(id: "v1", temporaryURL: makeTemporaryFile(store, name: "v1")),
                                         newTrack: .kino())
        #expect(try store.trackID(provider: .youtube, providerID: "xK3pQ9mZ2aB") == id)
        #expect(try store.trackID(provider: .youtube, providerID: "other") == nil)
        #expect(try store.referencedRelativePaths() == ["Music/v1.caf"])
    }

    @Test func failedTransactionRemovesRenamedFile() throws {
        let store = try makeStore()
        try store.commitVersion(.sample(id: "v1", temporaryURL: makeTemporaryFile(store, name: "v1")),
                                newTrack: .kino(videoID: "aaaaaaaaaaa"))
        // Тот же id версии у другого файла: rename проходит, транзакция падает на PRIMARY KEY.
        let tmp = try makeTemporaryFile(store, name: "other")
        #expect(throws: (any Error).self) {
            try store.commitVersion(.sample(id: "v1", temporaryURL: tmp), newTrack: .kino(videoID: "bbbbbbbbbbb"))
        }
        let renamed = store.paths.musicDir.appending(path: "other.caf")
        #expect(!FileManager.default.fileExists(atPath: renamed.path(percentEncoded: false)))
        #expect(try store.allTracks().count == 1)
    }

    @Test func rejectsNonTemporaryFile() throws {
        let store = try makeStore()
        let plain = store.paths.musicDir.appending(path: "v1.caf")
        try Data([1]).write(to: plain)
        #expect(throws: LibraryError.notTemporary("v1.caf")) {
            try store.commitVersion(.sample(id: "v1", temporaryURL: plain), newTrack: .kino())
        }
    }

    @Test func outsideDocumentsIsRejectedBeforeMoveAndKeepsTemporaryFile() throws {
        let store = try makeStore()
        let outside = FileManager.default.temporaryDirectory
            .appending(path: "outside-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let tmp = FileNaming.temporaryURL(base: outside.appending(path: "v1"), ext: "caf")
        try Data([1, 2, 3]).write(to: tmp)
        #expect(throws: LibraryError.outsideDocuments("v1.caf")) {
            try store.commitVersion(.sample(id: "v1", temporaryURL: tmp), newTrack: .kino())
        }
        #expect(FileManager.default.fileExists(atPath: tmp.path(percentEncoded: false)))
        #expect(!FileManager.default.fileExists(atPath: outside.appending(path: "v1.caf").path(percentEncoded: false)))
        #expect(try store.allTracks().isEmpty)
    }

    @Test func observeTracksEmitsAfterCommit() async throws {
        let store = try makeStore()
        var iterator = store.observeTracks().makeAsyncIterator()
        #expect(try await iterator.next() == [])
        try store.commitVersion(.sample(id: "v1", temporaryURL: makeTemporaryFile(store, name: "v1")), newTrack: .kino())
        let after = try await iterator.next()
        #expect(after?.map(\.title) == ["Звезда по имени Солнце"])
    }
}
