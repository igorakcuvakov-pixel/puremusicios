import Foundation
import GRDB
import Testing
import Core
@testable import Library

/// Плейлист и прослушивания для сортировки в Presentation (план 27): «Мой порядок» — позиции плейлиста; чтение и
/// сортировка его не трогают, «Сохранить этот порядок» переписывает.
@Suite(.cleansTemp)
struct SortListsTests {
    static let t0 = Date(timeIntervalSince1970: 1_796_493_700)

    func playlist(_ fixture: SortFixture, _ ids: [String]) throws -> String {
        let id = try fixture.store.createPlaylist(name: "Дорога", at: Self.t0)
        for (index, track) in ids.enumerated() {
            try fixture.store.place(trackID: track, in: .playlist(id), at: Self.t0 + Double(index))
        }
        return id
    }

    func order(_ fixture: SortFixture, _ playlistID: String) throws -> [String] {
        try fixture.store.shelf().playlist(playlistID)?.items.map(\.id) ?? []
    }

    @Test func readingAndSortingLeaveTheStoredOrder() throws {
        let fixture = try SortFixture.five()
        let id = try playlist(fixture, ["t4", "t1", "t3"])
        for key in TrackSortKey.allCases {
            _ = try fixture.store.sortedTracks(TrackQuery(sort: SortChoice(key)))
        }
        _ = try fixture.store.trackPlays()
        #expect(try order(fixture, id) == ["t4", "t1", "t3"])
    }

    @Test func savingRewritesPositions() throws {
        let fixture = try SortFixture.five()
        let id = try playlist(fixture, ["t4", "t1", "t3", "t2"])
        try fixture.store.setPlaylistOrder(playlistID: id, trackIDs: ["t2", "t1", "t3", "t4"])
        #expect(try order(fixture, id) == ["t2", "t1", "t3", "t4"])
        let positions = try fixture.db.read { db in
            try Double.fetchAll(db, sql: "SELECT position FROM playlist_item WHERE playlist_id = ? ORDER BY position",
                                arguments: [id])
        }
        #expect(positions == [1, 2, 3, 4])
        // Перетаскивание после сохранения работает от нового порядка.
        try fixture.store.movePlaylistItem(playlistID: id, trackID: "t4", after: nil, before: "t2")
        #expect(try order(fixture, id) == ["t4", "t2", "t1", "t3"])
    }

    /// Добавленное, пока экран был открыт, — следом в прежнем порядке; повтор не считается.
    @Test func missingItemsFollowAndDuplicatesAreIgnored() throws {
        let fixture = try SortFixture.five()
        let id = try playlist(fixture, ["t1", "t2", "t3", "t4"])
        try fixture.store.setPlaylistOrder(playlistID: id, trackIDs: ["t3", "t1", "t3"])
        #expect(try order(fixture, id) == ["t3", "t1", "t2", "t4"])
    }

    @Test func foreignIDsAndMissingPlaylistAreRefused() throws {
        let fixture = try SortFixture.five()
        let id = try playlist(fixture, ["t1", "t2"])
        #expect(throws: LibraryError.trackNotFound("t5")) {
            try fixture.store.setPlaylistOrder(playlistID: id, trackIDs: ["t2", "t5", "t1"])
        }
        #expect(try order(fixture, id) == ["t1", "t2"])                     // откат: ничего не поменялось
        #expect(throws: LibraryError.playlistNotFound("nope")) {
            try fixture.store.setPlaylistOrder(playlistID: "nope", trackIDs: [])
        }
    }

    /// Прослушивания по id трека: скачанные — и потоком того же источника, ожидающие — потоком своего.
    @Test func trackPlaysCoverSavedAndPending() throws {
        let fixture = try SortFixture.five()
        let pending = try fixture.store.place(PendingTrack(provider: .youtube, providerID: "wait", title: "Ждёт",
                                                           artistName: nil, albumTitle: nil, durationMs: 0,
                                                           thumbnailURL: nil), in: .liked, at: Self.t0)
        try fixture.play(stream: "youtube:wait", at: "2026-12-05T13:00:00.000Z", seconds: 90, reason: "finished")
        let plays = try fixture.store.trackPlays()
        #expect(plays["t1"] == TrackPlays(listens: 3, lastPlayedAt: "2026-12-05T10:00:00.000Z"))
        #expect(plays["t2"] == TrackPlays(listens: 0, lastPlayedAt: "2026-12-05T06:00:00.000Z"))
        #expect(plays["t4"] == TrackPlays(listens: 2, lastPlayedAt: "2026-12-05T08:30:00.000Z"))
        #expect(plays["t5"] == TrackPlays(listens: 0, lastPlayedAt: nil))
        #expect(plays[pending.trackID] == TrackPlays(listens: 1, lastPlayedAt: "2026-12-05T13:00:00.000Z"))
        #expect(plays.count == 6)
    }
}
