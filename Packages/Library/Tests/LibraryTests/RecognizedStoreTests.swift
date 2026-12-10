import Foundation
import GRDB
import Testing
import Core
@testable import Library

/// «Распознанное» (схема v14): история песен, узнанных с микрофона.
@Suite(.serialized, .cleansTemp)
struct RecognizedStoreTests {
    let t0 = Date(timeIntervalSince1970: 1_796_000_000)

    func store() throws -> LibraryStore {
        try LibraryStore(paths: StoragePaths(root: TempFiles.url("recognized-store")))
    }

    static let rick = NewRecognizedSong(
        title: "Never Gonna Give You Up", artist: "Rick Astley", album: "Whenever You Need Somebody",
        coverURL: URL(string: "https://is1-ssl.mzstatic.com/x/400x400cc.jpg"), isrc: "GBARL9300135",
        appleMusicURL: URL(string: "https://music.apple.com/us/album/x/1?i=2"), shazamKey: "549679")

    @Test func v14IsRegisteredAfterV11AndApplies() throws {
        let store = try store()
        let migrations = Schema.migrator().migrations
        let v14 = try #require(migrations.firstIndex(of: "v14"))
        #expect(migrations.firstIndex(of: "v11").map { $0 < v14 } == true)
        #expect(try store.db.read { try Schema.migrator().appliedMigrations($0) } == migrations)
    }

    /// База до v14 (как у телефона на сборке 11) открывается с копией pre-migration-v14 и пустой историей.
    @Test func olderDatabaseMigratesWithABackup() throws {
        let paths = StoragePaths(root: TempFiles.url("recognized-old"))
        try paths.createDirectories()
        let migrations = Schema.migrator().migrations
        let index = try #require(migrations.firstIndex(of: "v14"))
        let pool = try DatabasePool(path: paths.databaseURL.path(percentEncoded: false))
        try Schema.migrator().migrate(pool, upTo: migrations[index - 1])
        try pool.close()
        let store = try LibraryStore(paths: paths)
        #expect(try store.recognizedSongs().isEmpty)
        let backup = paths.backupDir.appending(path: "pre-migration-v14.sqlite")
        #expect(FileManager.default.fileExists(atPath: backup.path(percentEncoded: false)))
    }

    @Test func addedSongsComeBackNewestFirst() throws {
        let store = try store()
        let first = try store.addRecognized(Self.rick, at: t0)
        let second = try store.addRecognized(NewRecognizedSong(title: "Кукушка", artist: "Кино"),
                                             at: t0.addingTimeInterval(60))
        let all = try store.recognizedSongs()
        #expect(all.map(\.id) == [second.id, first.id])
        let rick = try #require(all.last)
        #expect(rick == first)
        #expect(rick.recognizedAt == t0)
        #expect(rick.album == "Whenever You Need Somebody")
        #expect(rick.coverURL?.absoluteString == "https://is1-ssl.mzstatic.com/x/400x400cc.jpg")
        #expect(rick.isrc == "GBARL9300135")
        #expect(rick.shazamKey == "549679")
        #expect(rick.itemID == nil)
        #expect(all.first?.album == nil && all.first?.coverURL == nil)
    }

    @Test func matchedItemAndLateCoverAreRemembered() throws {
        let store = try store()
        let song = try store.addRecognized(NewRecognizedSong(title: "Кукушка", artist: "Кино"), at: t0)
        try store.setRecognizedItem(id: song.id, itemID: "youtube:abc123")
        try store.setRecognizedCover(id: song.id, url: URL(string: "https://e-cdns-images.dzcdn.net/c.jpg")!)
        var read = try #require(try store.recognizedSongs().first)
        #expect(read.itemID == "youtube:abc123")
        #expect(read.coverURL?.host() == "e-cdns-images.dzcdn.net")
        try store.setRecognizedItem(id: song.id, itemID: nil)
        read = try #require(try store.recognizedSongs().first)
        #expect(read.itemID == nil)
    }

    @Test func deleteRemovesOnlyThatRow() throws {
        let store = try store()
        let a = try store.addRecognized(Self.rick, at: t0)
        let b = try store.addRecognized(Self.rick, at: t0.addingTimeInterval(1))
        try store.deleteRecognized(id: a.id)
        #expect(try store.recognizedSongs().map(\.id) == [b.id])
        try store.deleteRecognized(id: a.id)                       // уже нет — не ошибка
        #expect(try store.recognizedSongs().count == 1)
    }

    @Test func observationFollowsChanges() async throws {
        let store = try store()
        var iterator = store.observeRecognized().makeAsyncIterator()
        #expect(try await iterator.next() == [])
        let song = try store.addRecognized(Self.rick, at: t0)
        #expect(try await iterator.next()?.map(\.id) == [song.id])
        try store.deleteRecognized(id: song.id)
        #expect(try await iterator.next() == [])
    }
}
