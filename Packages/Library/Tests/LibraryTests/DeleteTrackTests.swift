import Foundation
import GRDB
import Testing
import Core
@testable import Library

struct DeleteTrackTests {
    /// Трек с файлом версии и файлами обложки на диске (как после CoverStore.ingest).
    @discardableResult
    func save(_ store: LibraryStore, version: String, track: NewTrack) throws -> String {
        if let sha = track.cover?.sha256 {
            try Data("heic".utf8).write(to: store.paths.coverURL(sha256: sha))
            try Data("thumb".utf8).write(to: store.paths.coverThumbURL(sha256: sha))
        }
        return try store.commitVersion(.sample(id: version, temporaryURL: makeTemporaryFile(store, name: version)),
                                       newTrack: track)
    }

    func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) }

    func count(_ store: LibraryStore, _ table: String) throws -> Int {
        try store.db.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table)") ?? -1 }
    }

    @Test func lastTrackTakesAlbumArtistCoverAndFilesWithIt() throws {
        let store = try makeStore()
        let id = try save(store, version: "v1", track: .kino())
        try store.db.write { db in
            try db.execute(sql: "INSERT INTO playlist (id, name, created_at) VALUES ('p', 'Любимое', '2026-12-06T10:00:00Z')")
            try db.execute(sql: "INSERT INTO playlist_item (playlist_id, track_id, position) VALUES ('p', ?, 1)", arguments: [id])
        }
        let sha = CoverRecord.sample().sha256

        try store.deleteTrack(id: id)

        #expect(try store.allTracks().isEmpty)
        for table in ["track", "passport", "file_version", "track_fts", "playlist_item", "album", "artist", "cover"] {
            #expect(try count(store, table) == 0, "\(table) не пуст")
        }
        #expect(try count(store, "playlist") == 1)   // сам плейлист остаётся
        #expect(!exists(store.paths.musicDir.appending(path: "v1.caf")))
        #expect(!exists(store.paths.coverURL(sha256: sha)))
        #expect(!exists(store.paths.coverThumbURL(sha256: sha)))
    }

    @Test func sharedAlbumArtistAndCoverStay() throws {
        let store = try makeStore()
        let first = try save(store, version: "v1", track: .kino(videoID: "aaaaaaaaaaa"))
        try save(store, version: "v2", track: .kino(videoID: "bbbbbbbbbbb"))
        let sha = CoverRecord.sample().sha256

        try store.deleteTrack(id: first)

        let left = try store.allTracks()
        #expect(left.map(\.providerID) == ["bbbbbbbbbbb"])
        #expect(left.first?.albumTitle == "Звезда по имени Солнце")
        #expect(left.first?.coverSHA256 == sha)
        #expect(try count(store, "album") == 1 && count(store, "artist") == 1 && count(store, "cover") == 1)
        #expect(try count(store, "track_fts") == 1)
        #expect(!exists(store.paths.musicDir.appending(path: "v1.caf")))
        #expect(exists(store.paths.musicDir.appending(path: "v2.caf")))
        #expect(exists(store.paths.coverURL(sha256: sha)) && exists(store.paths.coverThumbURL(sha256: sha)))
    }

    @Test func coverStillUsedByAnotherAlbumStays() throws {
        let store = try makeStore()
        let first = try save(store, version: "v1", track: .kino(videoID: "aaaaaaaaaaa", album: "Группа крови"))
        try save(store, version: "v2", track: .kino(videoID: "bbbbbbbbbbb", album: "Звезда по имени Солнце"))
        let sha = CoverRecord.sample().sha256

        try store.deleteTrack(id: first)

        #expect(try count(store, "album") == 1)       // «Группа крови» без треков ушёл
        #expect(try count(store, "artist") == 1)      // «Кино» ещё поёт во втором
        #expect(try count(store, "cover") == 1)
        #expect(exists(store.paths.coverURL(sha256: sha)))
    }

    @Test func trackCoverWithoutAlbumIsRemoved() throws {
        let store = try makeStore()
        let own = CoverRecord.sample(sha256: String(repeating: "ab12", count: 16))
        let id = try save(store, version: "v1", track: .kino(album: nil, cover: own))
        try save(store, version: "v2", track: .kino(videoID: "bbbbbbbbbbb", artist: "ДДТ"))

        try store.deleteTrack(id: id)

        #expect(try count(store, "cover") == 1)
        #expect(!exists(store.paths.coverURL(sha256: own.sha256)))
        #expect(!exists(store.paths.coverThumbURL(sha256: own.sha256)))
        #expect(exists(store.paths.coverURL(sha256: CoverRecord.sample().sha256)))
        let artists = try store.db.read { db in try String.fetchAll(db, sql: "SELECT name FROM artist") }
        #expect(artists == ["ДДТ"])
    }

    @Test func unknownIDIsAnHonestErrorAndTouchesNothing() throws {
        let store = try makeStore()
        try save(store, version: "v1", track: .kino())
        #expect(throws: LibraryError.trackNotFound("нет-такого")) {
            try store.deleteTrack(id: "нет-такого")
        }
        #expect(try store.allTracks().count == 1)
        #expect(exists(store.paths.musicDir.appending(path: "v1.caf")))
        #expect(exists(store.paths.coverURL(sha256: CoverRecord.sample().sha256)))
    }

    @Test func fileThatCannotBeRemovedDoesNotRollBackTheDatabase() throws {
        let store = try makeStore()
        let id = try save(store, version: "v1", track: .kino(cover: nil))
        let music = store.paths.musicDir.path(percentEncoded: false)
        let fm = FileManager.default
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: music)   // файл из Music не удалить
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: music) }

        try store.deleteTrack(id: id)

        #expect(try store.allTracks().isEmpty)
        #expect(exists(store.paths.musicDir.appending(path: "v1.caf")))   // сирота: подберёт StartupSweep
        #expect(try store.referencedRelativePaths().isEmpty)
    }

    @Test func observeTracksEmitsAfterDelete() async throws {
        let store = try makeStore()
        let id = try save(store, version: "v1", track: .kino())
        try save(store, version: "v2", track: .kino(videoID: "bbbbbbbbbbb"))
        var iterator = store.observeTracks().makeAsyncIterator()
        #expect(try await iterator.next()?.count == 2)
        try store.deleteTrack(id: id)
        #expect(try await iterator.next()?.map(\.providerID) == ["bbbbbbbbbbb"])
    }
}
