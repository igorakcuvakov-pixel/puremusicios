import Foundation
import GRDB
import Testing
import Core
@testable import Library

/// «Мне нравится», ожидающие треки и «положить в плейлист» (план 16, решения 1, 3, 4, 6, 14).
struct LikesTests {
    static let t0 = Date(timeIntervalSince1970: 1_796_493_700)          // 2026-12-05T18:01:40Z

    /// Скачанный трек Example A с данным videoID.
    func saved(_ store: LibraryStore, video: String = "xK3pQ9mZ2aB") throws -> String {
        try store.commitVersion(.sample(id: video, temporaryURL: makeTemporaryFile(store, name: video)),
                                newTrack: .kino(videoID: video))
    }

    func pending(_ id: String) -> PendingTrack {
        PendingTrack(provider: .youtube, providerID: id, title: "let down", artistName: "slō и twilight",
                     albumTitle: nil, durationMs: 200_000,
                     thumbnailURL: URL(string: "https://i.ytimg.com/vi/\(id)/hqdefault.jpg"),
                     artists: [ArtistCredit(name: "slō", browseID: "UCicBs5c3f4rp7dcc-Oo7Fmg"),
                               ArtistCredit(name: "twilight", browseID: "UCOrkwQACtky11RKcEXzXXjw")])
    }

    func text(_ store: LibraryStore, _ sql: String, _ arguments: StatementArguments = []) throws -> String? {
        try store.db.read { try String.fetchOne($0, sql: sql, arguments: arguments) }
    }

    func count(_ store: LibraryStore, _ sql: String, _ arguments: StatementArguments = []) throws -> Int {
        try store.db.read { try Int.fetchOne($0, sql: sql, arguments: arguments) ?? -1 }
    }

    @Test func likeStampKeepsMilliseconds() {
        #expect(LibraryStore.likeStamp(Date(timeIntervalSince1970: 1_796_493_731.25)) == "2026-12-05T18:02:11.250Z")
        #expect(LibraryStore.likeStamp(Self.t0) == "2026-12-05T18:01:40.000Z")
    }

    @Test func likingASavedTrackOnceWritesDateAndJournal() throws {
        let store = try makeStore()
        let id = try saved(store)
        #expect(try store.place(trackID: id, in: .liked, at: Self.t0) == Placed(trackID: id, isPending: false, added: true))
        #expect(try store.place(trackID: id, in: .liked, at: Self.t0 + 60).added == false)     // дата первого лайка
        #expect(try text(store, "SELECT liked_at FROM track WHERE id = ?", [id]) == "2026-12-05T18:01:40.000Z")
        #expect(try count(store, "SELECT COUNT(*) FROM journal_mark WHERE kind = 'like'") == 1)
        #expect(throws: LibraryError.trackNotFound("nope")) { try store.place(trackID: "nope", in: .liked) }
    }

    @Test func unlikeKeepsTheFile() throws {
        let store = try makeStore()
        let id = try saved(store)
        try store.place(trackID: id, in: .liked, at: Self.t0)
        #expect(try store.unlike(trackID: id, at: Self.t0 + 1) == nil)
        #expect(try store.unlike(trackID: id, at: Self.t0 + 2) == nil)                          // уже снят — ничего
        #expect(try store.allTracks().map(\.id) == [id])
        #expect(try text(store, "SELECT liked_at FROM track WHERE id = ?", [id]) == nil)
        #expect(try store.db.read { try String.fetchAll($0, sql: "SELECT kind FROM journal_mark ORDER BY id") }
                == ["like", "unlike"])
    }

    /// Решение 3: ♥ на несохранённом — ожидающая строка, которую прежние запросы не видят.
    @Test func likingAnUnsavedTrackMakesAPendingRow() throws {
        let store = try makeStore()
        let first = try store.place(pending("v9"), in: .liked, at: Self.t0)
        #expect(first.isPending && first.added)
        #expect(try store.place(pending("v9"), in: .liked, at: Self.t0 + 1)
                == Placed(trackID: first.trackID, isPending: true, added: false))
        #expect(try store.pendingTracks() == [pending("v9")])
        #expect(try store.allTracks().isEmpty)
        #expect(try store.albums().isEmpty)
        #expect(try store.trackDetails(id: first.trackID) == nil)
        #expect(try text(store, "SELECT status FROM track WHERE id = ?", [first.trackID]) == "pending")
    }

    /// Строка уже скачанного источника — это скачанный трек, ожидающего нет.
    @Test func pendingOfASavedSourceIsTheSavedTrack() throws {
        let store = try makeStore()
        let id = try saved(store, video: "v1")
        #expect(try store.place(pending("v1"), in: .liked, at: Self.t0)
                == Placed(trackID: id, isPending: false, added: true))
        #expect(try store.pendingTracks().isEmpty)
    }

    /// Решение 4: снятый лайк у ожидающего, которого нет в плейлистах, — строка исчезает вместе с отметками.
    @Test func unlikingAPendingTrackDropsIt() throws {
        let store = try makeStore()
        let placed = try store.place(pending("v9"), in: .liked, at: Self.t0)
        #expect(try store.unlike(trackID: placed.trackID, at: Self.t0 + 1) == pending("v9"))
        #expect(try store.pendingTracks().isEmpty)
        #expect(try count(store, "SELECT COUNT(*) FROM track") == 0)
        #expect(try count(store, "SELECT COUNT(*) FROM journal_mark") == 0)
    }

    @Test func unlikedPendingStaysWhileInAPlaylist() throws {
        let store = try makeStore()
        let list = try store.createPlaylist(name: "Дорога", at: Self.t0)
        let placed = try store.place(pending("v9"), in: .liked, at: Self.t0)
        try store.place(pending("v9"), in: .playlist(list), at: Self.t0 + 1)
        #expect(try store.unlike(trackID: placed.trackID, at: Self.t0 + 2) == nil)
        #expect(try store.pendingTracks().count == 1)
    }

    /// Скачался: лайк, плейлисты и отметки — на скачанном треке, ожидающие строки ушли.
    @Test func settleMovesLikePlaylistsAndJournal() throws {
        let store = try makeStore()
        let list = try store.createPlaylist(name: "Дорога", at: Self.t0)
        let placed = try store.place(pending("v9"), in: .liked, at: Self.t0)
        try store.place(pending("v9"), in: .playlist(list), at: Self.t0 + 1)
        let id = try saved(store, video: "v9")
        #expect(try store.settlePending(provider: .youtube, providerID: "v9", into: id))
        #expect(try store.settlePending(provider: .youtube, providerID: "v9", into: id) == false)
        #expect(try text(store, "SELECT liked_at FROM track WHERE id = ?", [id]) == "2026-12-05T18:01:40.000Z")
        #expect(try store.db.read { try String.fetchAll($0, sql: "SELECT track_id FROM playlist_item") } == [id])
        #expect(try store.db.read { try String.fetchAll($0, sql: "SELECT DISTINCT track_id FROM journal_mark") } == [id])
        #expect(try count(store, "SELECT COUNT(*) FROM track WHERE id = ?", [placed.trackID]) == 0)
        #expect(try count(store, "SELECT COUNT(*) FROM track_pending") == 0)
        #expect(try store.allTracks().first?.artists == pending("v9").artists)      // своих не было — взяты у ожидающего
        #expect(throws: LibraryError.trackNotFound("nope")) {
            try store.place(pending("v8"), in: .liked, at: Self.t0)
            try store.settlePending(provider: .youtube, providerID: "v8", into: "nope")
        }
    }

    @Test func failReasonSurvivesAndClearsOnNextPlacement() throws {
        let store = try makeStore()
        try store.place(pending("v9"), in: .liked, at: Self.t0)
        try store.markPending(provider: .youtube, providerID: "v9", failReason: "network")
        #expect(try store.pendingTracks().first?.failReason == "network")
        let list = try store.createPlaylist(name: "Дорога", at: Self.t0)
        try store.place(pending("v9"), in: .playlist(list), at: Self.t0 + 1)     // положили снова — снова в пути
        #expect(try store.pendingTracks().first?.failReason == nil)
    }

    /// Решение 6: в конец, без повторов; нет плейлиста — честная ошибка и ни одной новой строки.
    @Test func playlistPlacementAppendsWithoutDuplicates() throws {
        let store = try makeStore()
        let a = try saved(store, video: "v1")
        let b = try saved(store, video: "v2")
        let list = try store.createPlaylist(name: "  Дорога ", at: Self.t0)
        #expect(try text(store, "SELECT name FROM playlist") == "Дорога")
        #expect(try store.place(trackID: a, in: .playlist(list), at: Self.t0).added)
        #expect(try store.place(trackID: b, in: .playlist(list), at: Self.t0).added)
        #expect(try store.place(trackID: a, in: .playlist(list), at: Self.t0).added == false)
        #expect(try store.db.read { try Double.fetchAll($0, sql: "SELECT position FROM playlist_item ORDER BY position") }
                == [1, 2])
        #expect(throws: LibraryError.playlistNotFound("nope")) {
            try store.place(pending("v9"), in: .playlist("nope"), at: Self.t0)
        }
        #expect(try store.pendingTracks().isEmpty)
        #expect(throws: LibraryError.emptyPlaylistName) { try store.createPlaylist(name: " \n ") }
    }
}
