import Foundation
import Testing
import Core
import Library
import Sourcing
@testable import Presentation

/// «Моё» → поиск и «Исполнители» (план 03): группы из совпадений FTS и загруженных списков.
struct LibrarySearchGroupsTests {
    static func track(_ id: String, _ title: String, artist: String?, album: String? = nil, albumID: String? = nil,
                      credits: [ArtistCredit] = [], cover: String? = nil) -> LibraryTrack {
        LibraryTrack(id: id, title: title, artistName: artist, albumTitle: album, durationMs: 200_000, gainDB: 0,
                     createdAt: "2026-12-06T10:00:00Z", provider: .youtube, providerID: id, fileRelativePath: "Music/\(id).caf",
                     codec: .opus, kbps: 137, sizeBytes: 1, coverSHA256: cover, coverTintHex: nil, albumID: albumID,
                     artists: credits)
    }

    static let library = [
        track("t1", "Кукушка", artist: "Кино", album: "Последний герой", albumID: "al1", cover: "c1"),
        track("t2", "Группа крови", artist: "Кино", album: "Группа крови", albumID: "al2", cover: "c2"),
        track("t3", "Airbag", artist: "Radiohead", album: "OK Computer", albumID: "al3"),
        track("t4", "Song", artist: "Земфира & Radiohead"),
        track("t5", "Duet", artist: "x", credits: [ArtistCredit(name: "кино"), ArtistCredit(name: "Виктор Цой", browseID: "UCtsoi")]),
    ]

    @Test func artistsAreSplitCountedMergedAcrossCaseAndSorted() {
        let artists = LibrarySearch.artists(in: Self.library)
        let names = ["Radiohead", "Виктор Цой", "Земфира", "Кино"]       // порядок — алфавит языка телефона
        #expect(artists.map(\.name) == names.sorted { $0.localizedStandardCompare($1) == .orderedAscending })
        let kino = artists.first { $0.name == "Кино" }
        #expect(kino?.trackCount == 3)                                   // «кино» из списка — тот же исполнитель
        #expect(kino?.coverSHA256 == "c1")                               // обложка нового сверху трека
        #expect(artists.first { $0.name == "Виктор Цой" }?.browseID == "UCtsoi")
        #expect(artists.first { $0.name == "Radiohead" }?.trackCount == 2)
    }

    @Test func groupsComeFromMatchesAndPlaylistsByName() {
        let albums = [
            LibraryAlbum(id: "al1", title: "Последний герой", artistName: "Кино", year: 1989, browseID: nil,
                         coverSHA256: nil, coverTintHex: nil, trackCount: 1, totalDurationMs: 1, lastAddedAt: "x"),
            LibraryAlbum(id: "al2", title: "Группа крови", artistName: "Кино", year: 1988, browseID: nil,
                         coverSHA256: nil, coverTintHex: nil, trackCount: 1, totalDurationMs: 1, lastAddedAt: "x"),
        ]
        let playlists = [PlaylistSummary(id: "p1", name: "Кино на ночь", createdAt: "x", items: []),
                         PlaylistSummary(id: "p2", name: "Дорога", createdAt: "x", items: [])]
        let matches = LibraryMatches(tracks: ["t2", "t1", "t5", "gone"], albumTracks: [],
                                     artistTracks: ["t1", "t2", "t5"])
        let found = LibrarySearch.results(query: "кин", matches: matches, tracks: Self.library, albums: albums,
                                          artists: LibrarySearch.artists(in: Self.library), playlists: playlists)
        #expect(found.tracks.map(\.id) == ["t2", "t1", "t5"])            // порядок ранга; удалённого нет
        #expect(found.albums.isEmpty)
        #expect(found.artists.map(\.name) == ["Кино"])                    // «Виктор Цой» из t5 под «кин» не подходит
        #expect(found.playlists.map(\.id) == ["p1"])

        let byAlbum = LibrarySearch.results(query: "груп", matches: LibraryMatches(tracks: ["t2"], albumTracks: ["t2"],
                                                                                   artistTracks: []),
                                            tracks: Self.library, albums: albums, artists: [], playlists: playlists)
        #expect(byAlbum.albums.map(\.id) == ["al2"])
        #expect(LibrarySearch.results(query: " ! ", matches: matches, tracks: Self.library, albums: albums,
                                      artists: [], playlists: playlists) == .empty)
    }

    @Test func normalizationMatchesFTS() {
        #expect(LibrarySearch.normalized("Ёлка Мой") == "елка мои")
        #expect(LibrarySearch.fits("Ёлки-палки", ["елки", "пал"]))
        #expect(!LibrarySearch.fits("Дорога", ["рога"]))                 // начало слова, а не середина
    }

    @Test func journalStreamBecomesCandidateButImportDoesNot() {
        let stream = PlayedStream(id: "youtube:abc:def", title: "Airbag", artist: "Radiohead", album: nil,
                                  artworkURL: URL(string: "https://i.ytimg.com/a.jpg"), durationSeconds: 284.4)
        let candidate = JournalCandidates.candidate(for: stream)
        #expect(candidate?.provider == .youtube && candidate?.providerID == "abc:def")
        #expect(candidate?.id == "youtube:abc:def" && candidate?.durationSeconds == 284)
        #expect(candidate?.thumbnailURL == URL(string: "https://i.ytimg.com/a.jpg"))
        var imported = stream
        imported.id = "import:xyz"
        #expect(JournalCandidates.candidate(for: imported) == nil)
        imported.id = "nonsense"
        #expect(JournalCandidates.candidate(for: imported) == nil)
    }
}
