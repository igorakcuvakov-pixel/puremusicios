import Foundation
import GRDB
import Testing
import Core
@testable import Library

/// Импорт Яндекса в библиотеке (план 09, решения 2, 5): запись без повторов, сопоставления, раскладка с датами
/// и порядком — один раз на место.
@Suite(.serialized, .cleansTemp)
struct YandexStoreTests {
    static let t0 = Date(timeIntervalSince1970: 1_796_493_700)          // 2026-12-05T18:01:40Z

    static func track(_ id: String, _ title: String) -> YandexTrack {
        YandexTrack(id: id, albumID: "al\(id)", title: title, version: nil, artists: ["Кино"], albumTitle: "Альбом",
                    year: 1988, durationMs: 200_000,
                    coverURL: URL(string: "https://avatars.yandex.net/get-music-content/\(id)/400x400"))
    }

    /// Лайки a (новее) и b; плейлист «Дорога» [c, a]; альбом, исполнитель и дизлайк.
    static let library = YandexLibrary(
        account: YandexAccount(uid: "1001", login: "plastinka.test"),
        tracks: [track("a", "Группа крови"), track("b", "Кукушка"), track("c", "Последний герой")],
        liked: [YandexTrackRef(id: "a", albumID: "ala", addedAt: Date(timeIntervalSince1970: 1_796_069_703)),
                YandexTrackRef(id: "b", albumID: "alb", addedAt: Date(timeIntervalSince1970: 1_790_841_600))],
        playlists: [YandexPlaylist(ref: YandexPlaylistRef(ownerUID: "1001", kind: 1003, title: "Дорога", isOwn: true),
                                   items: [YandexTrackRef(id: "c", albumID: nil, addedAt: nil),
                                           YandexTrackRef(id: "a", albumID: nil, addedAt: nil)])],
        marks: [YandexMark(kind: .album, yandexID: "7019257", title: "OK Computer OKNOTOK 1997 2017",
                           artist: "Radiohead", coverURL: nil, at: t0),
                YandexMark(kind: .artist, yandexID: "2006", title: "Кино", artist: nil, coverURL: nil, at: t0),
                YandexMark(kind: .dislike, yandexID: "12345", title: "Пачка сигарет", artist: "Кино", coverURL: nil,
                           at: t0)],
        skippedPlaylists: [])

    func store() throws -> LibraryStore { try LibraryStore(paths: StoragePaths(root: TempFiles.url("yandex"))) }

    func row(_ id: String) -> StoredCandidate {
        StoredCandidate(provider: .youtube, providerID: "yt-\(id)", title: "YT \(id)", artist: "Кино", album: nil,
                        durationSeconds: 200, thumbnailURL: nil)
    }

    func matchAll(_ store: LibraryStore, _ ids: [String] = ["a", "b", "c"]) throws {
        for id in ids {
            try store.setYandexMatch(id: id, state: .auto, candidates: [row(id)], chosen: row(id), at: Self.t0)
        }
    }

    @Test func recordTwiceKeepsMatchesAndCounts() throws {
        let store = try store()
        try store.recordYandex(Self.library, at: Self.t0)
        try matchAll(store, ["a"])
        try store.recordYandex(Self.library, at: Self.t0)
        var expected = YandexSummary()
        (expected.tracks, expected.liked, expected.playlists) = (3, 2, 1)
        (expected.waiting, expected.auto) = (2, 1)
        (expected.albums, expected.artists, expected.dislikes) = (1, 1, 1)
        #expect(try store.yandexSummary() == expected)
        #expect(try store.yandexRows(.new).map(\.id) == ["b", "c"])          // лайки по порядку, затем остальное
        #expect(try store.yandexRows(.auto).first?.chosen == row("a"))
        #expect(try store.yandexMarks(.dislike).map(\.title) == ["Пачка сигарет"])
    }

    @Test func placementKeepsYandexDatesOrderAndQueuesDownloads() throws {
        let store = try store()
        try store.recordYandex(Self.library, at: Self.t0)
        try matchAll(store)
        let placements = try store.yandexPlacements()
        #expect(placements.count == 4)                                        // 2 лайка + 2 места в «Дороге»
        #expect(try store.placeYandex(placements, at: Self.t0) == 4)
        let shelf = try store.shelf()
        #expect(shelf.liked.map(\.title) == ["Группа крови", "Кукушка"])
        #expect(shelf.liked.first?.likedAt == LibraryStore.likeStamp(Date(timeIntervalSince1970: 1_796_069_703)))
        let pending = try #require(shelf.liked.first?.pendingTrack)
        #expect(pending.providerID == "yt-a")
        #expect(pending.thumbnailURL?.absoluteString == "https://avatars.yandex.net/get-music-content/a/400x400")
        #expect(pending.artists == [ArtistCredit(name: "Кино", browseID: nil)])
        let road = try #require(shelf.playlists.first { $0.name == "Дорога" })
        #expect(road.items.map(\.title) == ["Последний герой", "Группа крови"])
        #expect(try store.downloadJobCounts().queued == 3)                    // a, b, c — по одной задаче
        #expect(try store.yandexPlacements().isEmpty)
    }

    @Test func placedOnceUnlikeAndDeletedPlaylistSurviveReimport() throws {
        let store = try store()
        try store.recordYandex(Self.library, at: Self.t0)
        try matchAll(store)
        try store.placeYandex(try store.yandexPlacements(), at: Self.t0)
        let shelf = try store.shelf()
        let b = try #require(shelf.liked.first { $0.title == "Кукушка" })
        try store.unlike(trackID: b.id, at: Self.t0)
        _ = try store.deletePlaylist(id: try #require(shelf.playlists.first).id)
        var next = Self.library                                                // в Яндексе — новый лайк d и он же в «Дороге»
        next.tracks.append(Self.track("d", "Звезда"))
        next.liked.insert(YandexTrackRef(id: "d", albumID: nil, addedAt: Self.t0), at: 0)
        next.playlists[0].items.append(YandexTrackRef(id: "d", albumID: nil, addedAt: nil))
        try store.recordYandex(next, at: Self.t0)
        try matchAll(store, ["d"])
        try store.placeYandex(try store.yandexPlacements(), at: Self.t0)
        let after = try store.shelf()
        #expect(after.liked.map(\.title) == ["Звезда", "Группа крови"])     // снятый лайк не вернулся
        #expect(after.playlists.isEmpty)                                      // удалённая «Дорога» не воскресла
        #expect(try store.yandexPlacements().isEmpty)
    }

    @Test func savedRowIsPlacedWithoutADownload() throws {
        let store = try store()
        let saved = try store.commitVersion(.sample(id: "yt-a", temporaryURL: makeTemporaryFile(store, name: "yt-a")),
                                            newTrack: .kino(videoID: "yt-a"))
        try store.recordYandex(Self.library, at: Self.t0)
        try matchAll(store)
        try store.placeYandex(try store.yandexPlacements(), at: Self.t0)
        let first = try #require(try store.shelf().liked.first)
        #expect(first.id == saved && !first.isPending)
        #expect(try store.downloadJobCounts().queued == 2)                    // только b и c
    }
}
