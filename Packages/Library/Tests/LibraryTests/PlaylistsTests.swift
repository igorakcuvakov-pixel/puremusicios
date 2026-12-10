import Foundation
import GRDB
import Testing
import Core
@testable import Library

/// Плейлисты: переименовать, удалить, убрать, переставить; снимок списков и его наблюдение (план 16, решения 4–7).
struct PlaylistsTests {
    static let t0 = LikesTests.t0
    let likes = LikesTests()

    @Test func renameTrimsAndRefusesEmptyOrMissing() throws {
        let store = try makeStore()
        let id = try store.createPlaylist(name: "Дорога", at: Self.t0)
        try store.renamePlaylist(id: id, to: "  Ночь ")
        #expect(try store.shelf().playlists.map(\.name) == ["Ночь"])
        #expect(throws: LibraryError.emptyPlaylistName) { try store.renamePlaylist(id: id, to: " ") }
        #expect(throws: LibraryError.playlistNotFound("nope")) { try store.renamePlaylist(id: "nope", to: "Утро") }
    }

    /// «Мне нравится» — новые лайки сверху (миллисекунды различают лайки одной секунды); плейлисты — новые сверху;
    /// строки — по позициям; ожидающий — среди скачанных.
    @Test func shelfOrdersLikesAndPlaylists() throws {
        let store = try makeStore()
        let a = try likes.saved(store, video: "v1")
        let b = try likes.saved(store, video: "v2")
        try store.place(trackID: a, in: .liked, at: Self.t0)
        try store.place(trackID: b, in: .liked, at: Self.t0 + 0.5)
        let first = try store.createPlaylist(name: "Первый", at: Self.t0)
        let second = try store.createPlaylist(name: "Второй", at: Self.t0 + 1)
        try store.place(trackID: b, in: .playlist(first), at: Self.t0)
        let waiting = try store.place(likes.pending("v9"), in: .playlist(first), at: Self.t0)
        try store.place(trackID: a, in: .playlist(first), at: Self.t0)
        let shelf = try store.shelf()
        #expect(shelf.liked.map(\.id) == [b, a])
        #expect(shelf.liked.allSatisfy { $0.likedAt != nil && !$0.isPending })
        #expect(shelf.playlists.map(\.name) == ["Второй", "Первый"])
        #expect(shelf.playlist(first)?.items.map(\.id) == [b, waiting.trackID, a])
        #expect(shelf.playlist(first)?.items[1].pendingTrack == likes.pending("v9"))
        #expect(shelf.playlist(first)?.items[0].likedAt == "2026-12-05T18:01:40.500Z")
        #expect(shelf.playlist(first)?.items[1].likedAt == nil)
        #expect(shelf.playlist(second)?.items.isEmpty == true)
    }

    /// Решение 4: удалить плейлист — треки остаются; ожидающий, лежавший только в нём, уходит и возвращается.
    @Test func deletingAPlaylistKeepsTracksAndDropsItsOnlyPending() throws {
        let store = try makeStore()
        let a = try likes.saved(store, video: "v1")
        let list = try store.createPlaylist(name: "Дорога", at: Self.t0)
        let other = try store.createPlaylist(name: "Ночь", at: Self.t0)
        try store.place(trackID: a, in: .playlist(list), at: Self.t0)
        try store.place(likes.pending("v8"), in: .playlist(list), at: Self.t0)       // только здесь
        try store.place(likes.pending("v9"), in: .playlist(list), at: Self.t0)
        try store.place(likes.pending("v9"), in: .liked, at: Self.t0)                 // ещё и лайкнут
        #expect(try store.deletePlaylist(id: list) == [likes.pending("v8")])
        let shelf = try store.shelf()
        #expect(shelf.playlists.map(\.id) == [other])
        #expect(shelf.liked.map(\.pendingTrack) == [likes.pending("v9")])
        #expect(try store.allTracks().map(\.id) == [a])
        #expect(throws: LibraryError.playlistNotFound(list)) { try store.deletePlaylist(id: list) }
    }

    @Test func removingFromAPlaylist() throws {
        let store = try makeStore()
        let a = try likes.saved(store, video: "v1")
        let list = try store.createPlaylist(name: "Дорога", at: Self.t0)
        try store.place(trackID: a, in: .playlist(list), at: Self.t0)
        let waiting = try store.place(likes.pending("v9"), in: .playlist(list), at: Self.t0)
        #expect(try store.removeFromPlaylist(id: list, trackID: a) == nil)           // скачанный остаётся в библиотеке
        #expect(try store.removeFromPlaylist(id: list, trackID: waiting.trackID) == likes.pending("v9"))
        #expect(try store.removeFromPlaylist(id: list, trackID: a) == nil)           // уже убран — ничего
        #expect(try store.shelf().playlist(list)?.items.isEmpty == true)
        #expect(try store.allTracks().map(\.id) == [a])
        #expect(try store.pendingTracks().isEmpty)
    }

    /// §7.1: середина между соседями; зазор исчерпан — перенумерация 1…n и середина заново.
    @Test func moveTakesTheMidpointAndRenumbersWhenTheGapIsGone() throws {
        let store = try makeStore()
        let list = try store.createPlaylist(name: "Дорога", at: Self.t0)
        let ids = try ["v1", "v2", "v3"].map { try likes.saved(store, video: $0) }
        for id in ids { try store.place(trackID: id, in: .playlist(list), at: Self.t0) }
        func order() throws -> [String] { try store.shelf().playlist(list)?.items.map(\.id) ?? [] }
        func positions() throws -> [Double] {
            try store.db.read { try Double.fetchAll($0, sql: "SELECT position FROM playlist_item ORDER BY position") }
        }
        try store.movePlaylistItem(playlistID: list, trackID: ids[2], after: nil, before: ids[0])   // третий — в начало
        #expect(try order() == [ids[2], ids[0], ids[1]])
        #expect(try positions() == [0, 1, 2])
        // Зазора нет: между 1 и следующим за ним Double середина округляется в 1.
        try store.db.write { try $0.execute(sql: "UPDATE playlist_item SET position = ? WHERE track_id = ?",
                                            arguments: [(1.0).nextUp, ids[1]]) }
        try store.movePlaylistItem(playlistID: list, trackID: ids[2], after: ids[0], before: ids[1])
        // Перенумерация по старому порядку (третий 1, первый 2, второй 3), затем середина между 2 и 3.
        #expect(try order() == [ids[0], ids[2], ids[1]])
        #expect(try positions() == [2, 2.5, 3])
        #expect(throws: LibraryError.trackNotFound("nope")) {
            try store.movePlaylistItem(playlistID: list, trackID: "nope", after: nil, before: nil)
        }
    }

    @Test func observeShelfFollowsChanges() async throws {
        let store = try makeStore()
        var updates = store.observeShelf().makeAsyncIterator()
        let initial = try await updates.next()
        #expect(initial == .empty)
        let id = try store.createPlaylist(name: "Дорога", at: Self.t0)
        let next = try await updates.next()
        #expect(next?.playlists.map(\.id) == [id])
    }
}
