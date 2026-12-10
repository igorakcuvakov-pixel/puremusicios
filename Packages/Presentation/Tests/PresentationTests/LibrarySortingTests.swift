import Foundation
import Testing
import Core
import Library
@testable import Presentation

/// Сортировка исполнителей, плейлистов и строк списков (план 27): точные порядки ↑ и ↓, ничьи — имя или название,
/// потом id; нет значения — в конце.
struct LibrarySortingTests {
    // MARK: - Исполнители

    static let tracks = [
        libraryTrack("a1", title: "Airbag", video: "a1", artist: "Radiohead"),
        libraryTrack("a2", title: "Lucky", video: "a2", artist: "Radiohead"),
        libraryTrack("a3", title: "Кукушка", video: "a3", artist: "Кино"),
        libraryTrack("a4", title: "Группа крови", video: "a4", artist: "Кино"),
        libraryTrack("a5", title: "Искала", video: "a5", artist: "Земфира"),
        libraryTrack("a6", title: "SOS", video: "a6", artist: "ABBA"),
    ]

    /// a6 в журнале не было вовсе.
    static let plays: [String: TrackPlays] = [
        "a1": TrackPlays(listens: 5, lastPlayedAt: "2026-12-05T10:00:00.000Z"),
        "a2": TrackPlays(listens: 1, lastPlayedAt: "2026-12-04T10:00:00.000Z"),
        "a3": TrackPlays(listens: 2, lastPlayedAt: "2026-12-05T12:00:00.000Z"),
        "a4": TrackPlays(listens: 0, lastPlayedAt: nil),
        "a5": TrackPlays(listens: 0, lastPlayedAt: "2026-12-01T10:00:00.000Z"),
    ]

    @Test(arguments: [
        (ArtistSortKey.name, ["Земфира", "Кино", "ABBA", "Radiohead"], ["Radiohead", "ABBA", "Кино", "Земфира"]),
        (.trackCount, ["Земфира", "ABBA", "Кино", "Radiohead"], ["Кино", "Radiohead", "Земфира", "ABBA"]),
        (.mostPlayed, ["Земфира", "ABBA", "Кино", "Radiohead"], ["Radiohead", "Кино", "Земфира", "ABBA"]),
        (.recentlyPlayed, ["Земфира", "Radiohead", "Кино", "ABBA"], ["Кино", "Radiohead", "Земфира", "ABBA"]),
    ])
    func artistsBothWays(key: ArtistSortKey, ascending: [String], descending: [String]) {
        let artists = LibrarySearch.artists(in: Self.tracks)
        let up = LibrarySorting.artists(artists, tracks: Self.tracks, plays: Self.plays, by: SortChoice(key, .ascending))
        let down = LibrarySorting.artists(artists, tracks: Self.tracks, plays: Self.plays,
                                          by: SortChoice(key, .descending))
        #expect(up.map(\.name) == ascending)
        #expect(down.map(\.name) == descending)
    }

    @Test func artistPlaysSumOverTheirTracks() {
        let stats = LibrarySorting.artistPlays(tracks: Self.tracks, plays: Self.plays)
        #expect(stats["radiohead"] == TrackPlays(listens: 6, lastPlayedAt: "2026-12-05T10:00:00.000Z"))
        #expect(stats["кино"] == TrackPlays(listens: 2, lastPlayedAt: "2026-12-05T12:00:00.000Z"))
        #expect(stats["abba"] == nil)
    }

    // MARK: - Плейлисты

    static func playlists() -> [PlaylistSummary] {
        func items(_ ids: [String]) -> [ListedTrack] {
            ids.map { id in ListedTrack(id: id, content: .saved(tracks.first { $0.id == id }!), likedAt: nil) }
        }
        return [
            PlaylistSummary(id: "p1", name: "Дорога", createdAt: "2026-12-01T10:00:00.000Z", items: items(["a1", "a3"])),
            PlaylistSummary(id: "p2", name: "Утро", createdAt: "2026-12-03T10:00:00.000Z", items: items(["a4"])),
            PlaylistSummary(id: "p3", name: "Workout", createdAt: "2026-12-02T10:00:00.000Z",
                            items: items(["a2", "a5", "a6"])),
            PlaylistSummary(id: "p4", name: "ambient", createdAt: "2026-12-04T10:00:00.000Z", items: []),
        ]
    }

    @Test(arguments: [
        (PlaylistSortKey.dateCreated, ["p1", "p3", "p2", "p4"], ["p4", "p2", "p3", "p1"]),
        (.name, ["p1", "p2", "p4", "p3"], ["p3", "p4", "p2", "p1"]),
        // Не звучавшие (p2, p4) — в конце и при возрастании; между собой — по названию.
        (.recentlyPlayed, ["p3", "p1", "p2", "p4"], ["p1", "p3", "p2", "p4"]),
        (.trackCount, ["p4", "p2", "p1", "p3"], ["p3", "p1", "p2", "p4"]),
    ])
    func playlistsBothWays(key: PlaylistSortKey, ascending: [String], descending: [String]) {
        let all = Self.playlists()
        #expect(LibrarySorting.playlists(all, plays: Self.plays, by: SortChoice(key, .ascending)).map(\.id) == ascending)
        #expect(LibrarySorting.playlists(all, plays: Self.plays, by: SortChoice(key, .descending)).map(\.id)
                == descending)
    }

    // MARK: - Строки списков

    static func items() -> [ListedTrack] {
        func saved(_ id: String, _ title: String, _ artist: String?, _ ms: Int, liked: String?) -> ListedTrack {
            var track = libraryTrack(id, title: title, video: id, artist: artist)
            track.durationMs = ms
            return ListedTrack(id: id, content: .saved(track), likedAt: liked)
        }
        func pending(_ id: String, _ title: String, _ artist: String?, _ ms: Int, liked: String?) -> ListedTrack {
            ListedTrack(id: id, content: .pending(PendingTrack(provider: .youtube, providerID: id, title: title,
                                                               artistName: artist, albumTitle: nil, durationMs: ms,
                                                               thumbnailURL: nil)), likedAt: liked)
        }
        return [
            saved("i1", "Ёлка", "Аквариум", 180_000, liked: "2026-12-03T10:00:00.000Z"),
            pending("i2", "Airbag", "Radiohead", 0, liked: "2026-12-05T10:00:00.000Z"),       // длительность неизвестна
            saved("i3", "Звезда", "Кино", 225_000, liked: nil),
            pending("i4", "Track 2", nil, 200_000, liked: "2026-12-01T10:00:00.000Z"),
            saved("i5", "Track 10", "radiohead", 200_000, liked: "2026-12-04T10:00:00.000Z"),
        ]
    }

    @Test(arguments: [
        (ListSortKey.manual, ["i1", "i2", "i3", "i4", "i5"], ["i5", "i4", "i3", "i2", "i1"]),
        (.dateLiked, ["i4", "i1", "i5", "i2", "i3"], ["i2", "i5", "i1", "i4", "i3"]),
        (.title, ["i1", "i3", "i2", "i4", "i5"], ["i5", "i4", "i2", "i3", "i1"]),
        // «Radiohead» и «radiohead» — один исполнитель: ничья по названию; без исполнителя — в конце.
        (.artist, ["i1", "i3", "i2", "i5", "i4"], ["i2", "i5", "i3", "i1", "i4"]),
        (.duration, ["i1", "i4", "i5", "i3", "i2"], ["i3", "i4", "i5", "i1", "i2"]),
    ])
    func itemsBothWays(key: ListSortKey, ascending: [String], descending: [String]) {
        let items = Self.items()
        #expect(LibrarySorting.items(items, by: SortChoice(key, .ascending)).map(\.id) == ascending)
        #expect(LibrarySorting.items(items, by: SortChoice(key, .descending)).map(\.id) == descending)
    }

    @Test func savedOrStreamFilter() {
        let items = Self.items()
        #expect(LibrarySorting.filter(items, [.saved]).map(\.id) == ["i1", "i3", "i5"])
        #expect(LibrarySorting.filter(items, [.streams]).map(\.id) == ["i2", "i4"])
        #expect(LibrarySorting.filter(items, []).count == 5)
        #expect(LibrarySorting.filter(items, [.saved, .streams]).count == 5)
        #expect(LibrarySorting.mixes(items))
        #expect(!LibrarySorting.mixes(Array(items.prefix(1))))
        // Фильтр и сортировка вместе: скачанные по длительности.
        let sorted = LibrarySorting.items(LibrarySorting.filter(items, [.saved]), by: SortChoice(.duration, .descending))
        #expect(sorted.map(\.id) == ["i3", "i5", "i1"])
    }
}

/// «Сохранить этот порядок» через LibraryLists: экран сразу, база следом; сортировка без сохранения базу не трогает.
@MainActor
@Suite(.cleansTemp)
struct SaveOrderTests {
    @Test func savingWritesTheShownOrder() async throws {
        let store = try LibraryStore(paths: StoragePaths(root: TempFiles.url("save-order")))
        let fake = FakeDownloads()
        let lists = LibraryLists(store: store, board: SaveBoard(downloads: fake.downloads))
        lists.observe()
        var ids: [String] = []
        for (video, title) in [("v1", "Lucky"), ("v2", "Airbag"), ("v3", "Кукушка")] {
            let url = FileNaming.temporaryURL(base: store.paths.musicDir.appending(path: video), ext: "caf")
            try Data(repeating: 7, count: 100).write(to: url)
            let version = PackedVersion(id: video, temporaryURL: url, codec: .opus, kbps: 137, mode: .remux,
                                        step: .transparent, sizeBytes: 100, loudnessLUFS: -9, peakDB: -1, gainDB: -5)
            let passport = Passport(provider: .youtube, providerID: video,
                                    source: SourceInfo(codec: .opus, container: .webm, kbps: 137, lossless: false,
                                                       sampleRate: 48_000), fetchedAt: .now)
            ids.append(try store.commitVersion(version, newTrack: NewTrack(title: title, artistName: "Radiohead",
                                                                           albumTitle: nil, durationMs: 200_000,
                                                                           passport: passport, cover: nil)))
        }
        let created = await lists.createPlaylist(named: "Дорога")
        let playlist = try #require(created)
        for id in ids { _ = await lists.add(.track(id), to: playlist) }
        #expect(await eventually { lists.shelf.playlist(playlist)?.items.count == 3 })

        // Показали по названию — «Мой порядок» в базе прежний.
        let shown = LibrarySorting.items(lists.shelf.playlist(playlist)!.items, by: SortChoice(.title))
        #expect(shown.map(\.title) == ["Кукушка", "Airbag", "Lucky"])
        #expect(try store.shelf().playlist(playlist)?.items.map(\.id) == ids)

        #expect(await lists.saveOrder(of: playlist, trackIDs: shown.map(\.id)))
        #expect(lists.shelf.playlist(playlist)?.items.map(\.id) == shown.map(\.id))        // экран — сразу
        #expect(try store.shelf().playlist(playlist)?.items.map(\.id) == shown.map(\.id))  // база
        #expect(lists.actionError == nil)

        #expect(await lists.saveOrder(of: playlist, trackIDs: ["чужой"]) == false)
        #expect(lists.actionError != nil)
        #expect(await eventually { lists.shelf.playlist(playlist)?.items.map(\.id) == shown.map(\.id) })
    }
}
