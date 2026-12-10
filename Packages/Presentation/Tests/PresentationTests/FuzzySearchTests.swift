import Foundation
import Testing
import Core
import Library
import Sourcing
@testable import Presentation

struct FuzzySearchTests {
    static func track(_ id: String, _ title: String, _ artist: String, album: String? = nil,
                      credits: [String] = []) -> LibraryTrack {
        var t = libraryTrack(id, title: title, video: id, artist: artist, album: album, albumID: nil)
        t.artists = credits.map { ArtistCredit(name: $0) }
        return t
    }

    static let sampleTracks: [LibraryTrack] = [
        track("carti", "New N3on", "Playboi Carti", album: "Whole Lotta Red"),
        track("miyagi", "Minor", "Miyagi & Эндшпиль", album: "YAMAKASI", credits: ["Miyagi", "Эндшпиль"]),
        track("oxxy", "Горгород", "Oxxxymiron", album: "Горгород"),
        track("skript", "Вечеринка", "Скриптонит", album: "Дом с нормальными явлениями"),
        track("kino", "Группа крови", "Кино", album: "Группа крови"),
        track("radio", "Creep", "Radiohead", album: "Pablo Honey"),
        track("pharaoh", "Black Siemens", "PHARAOH"),
        track("weeknd", "Blinding Lights", "The Weeknd", album: "After Hours"),
        track("kendrick", "HUMBLE.", "Kendrick Lamar", album: "DAMN."),
        track("kreed", "Самая самая", "Egor Kreed"),
        track("baby", "Baby (Remix)", "LSP"),
        track("inf", "Infinitive", "Some Band"),
    ]

    static let sampleAlbums: [LibraryAlbum] = [
        LibraryAlbum(id: "alb-wlr", title: "Whole Lotta Red", artistName: "Playboi Carti", year: 2020, browseID: nil,
                     coverSHA256: nil, coverTintHex: nil, trackCount: 24, totalDurationMs: 1, lastAddedAt: "x"),
        LibraryAlbum(id: "alb-kino", title: "Группа крови", artistName: "Кино", year: 1988, browseID: nil,
                     coverSHA256: nil, coverTintHex: nil, trackCount: 11, totalDurationMs: 1, lastAddedAt: "x"),
    ]

    static let sampleArtists: [LibraryArtist] = LibrarySearch.artists(in: sampleTracks)

    static let samplePlaylists: [PlaylistSummary] = [
        PlaylistSummary(id: "pl-1", name: "Ночная дорога", createdAt: "x", items: []),
        PlaylistSummary(id: "pl-2", name: "Workout Mix", createdAt: "x", items: []),
    ]

    static let libraryIndex = LibraryFuzzyIndex(
        tracks: sampleTracks,
        albums: sampleAlbums,
        artists: sampleArtists,
        playlists: samplePlaylists
    )

    private func searchTracks(_ q: String) -> [String] {
        Self.libraryIndex.tracks.ranked(q) ?? []
    }

    @Test func phoneticRussianToEnglish() {
        #expect(searchTracks("плейбой карти").first == "carti")
        #expect(searchTracks("миаги").first == "miyagi")
        #expect(searchTracks("фараон").first == "pharaoh")
        #expect(searchTracks("викенд").first == "weeknd")
        #expect(searchTracks("кендрик").first == "kendrick")
        #expect(searchTracks("оксимирон").first == "oxxy")
    }

    @Test func typosAndPrefixTypos() {
        #expect(searchTracks("оксмирон").first == "oxxy")
        #expect(searchTracks("скрпт").first == "skript")
        #expect(searchTracks("скрптон").first == "skript")
        #expect(searchTracks("скриптанит").first == "skript")
        #expect(searchTracks("radiehead").first == "radio")
        #expect(searchTracks("крид").first == "kreed")
    }

    @Test func keyboardLayoutSwitchWithoutFalsePositives() {
        #expect(searchTracks("rbyj").first == "kino")
        #expect(searchTracks("crhbgnjybn").first == "skript")
        // Обычное английское слово не должно цеплять ложные совпадения в русской раскладке («baby» → «ифин» ≠ «Infinitive»).
        #expect(searchTracks("baby") == ["baby"])
    }

    @Test func joinedWordsMatchMultiWordField() {
        #expect(searchTracks("playboicarti").first == "carti")
        #expect(searchTracks("группакрови").first == "kino")
    }

    @Test func relevanceRankingPrefersExactOverPrefixOverSubstringOverTypo() {
        let idx = FuzzySearch.Index([
            FuzzySearch.Document(id: "typo", fields: [FuzzySearch.Field(text: "Радиохэд", weight: 1.0)]),
            FuzzySearch.Document(id: "sub", fields: [FuzzySearch.Field(text: "Best of Radiohead", weight: 1.0)]),
            FuzzySearch.Document(id: "prefix", fields: [FuzzySearch.Field(text: "Radiohead Live", weight: 1.0)]),
            FuzzySearch.Document(id: "exact", fields: [FuzzySearch.Field(text: "Radiohead", weight: 1.0)]),
        ])
        let ranked = idx.ranked("radiohead") ?? []
        #expect(ranked.prefix(3) == ["exact", "prefix", "sub"])
        #expect(ranked.last == "typo")
    }

    @Test func libraryFuzzyIndexSearchesAllGroups() {
        let r1 = Self.libraryIndex.search("плейбой", tracks: Self.sampleTracks, albums: Self.sampleAlbums,
                                          artists: Self.sampleArtists, playlists: Self.samplePlaylists)
        #expect(r1.tracks.map(\.id) == ["carti"])
        #expect(r1.albums.map(\.id) == ["alb-wlr"])
        #expect(r1.artists.map(\.name) == ["Playboi Carti"])

        let r2 = Self.libraryIndex.search("ночна", tracks: Self.sampleTracks, albums: Self.sampleAlbums,
                                          artists: Self.sampleArtists, playlists: Self.samplePlaylists)
        #expect(r2.playlists.map(\.id) == ["pl-1"])
    }
}

@MainActor
struct SearchHistoryTests {
    private func candidate(_ id: String, title: String) -> Candidate {
        Candidate(provider: .youtube, providerID: id, title: title, artist: "Artist", album: "Album",
                  durationSeconds: 180, thumbnailURL: URL(string: "https://example.com/\(id).jpg"),
                  albumBrowseID: "MPRE_\(id)", artists: [ArtistCredit(name: "Artist", browseID: "UC1")],
                  contentMark: .explicit)
    }

    @Test func recordsDeduplicatesCapsAndPersists() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "search-history-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "search-history.json")

        let history = SearchHistory(file: file, limit: 3)
        let c1 = candidate("v1", title: "One")
        let c2 = candidate("v2", title: "Two")
        let c3 = candidate("v3", title: "Three")
        let c4 = candidate("v4", title: "Four")

        history.recordOnline(c1)
        history.recordOnline(c2)
        history.recordOnline(c1) // повтор поднимает наверх без дублей
        #expect(history.online.map(\.providerID) == ["v1", "v2"])

        history.recordOnline(c3)
        history.recordOnline(c4) // лимит 3 вытесняет самый старый (v2)
        #expect(history.online.map(\.providerID) == ["v4", "v3", "v1"])

        history.recordLibrary(trackID: "t1")
        history.recordLibrary(trackID: "t2")
        history.recordLibrary(trackID: "t1")
        #expect(history.libraryTrackIDs == ["t1", "t2"])

        await history.flushForTesting()

        let reloaded = SearchHistory(file: file, limit: 3)
        #expect(reloaded.online == [c4, c3, c1])
        #expect(reloaded.libraryTrackIDs == ["t1", "t2"])

        reloaded.removeOnline(id: c3.id)
        reloaded.removeLibrary(trackID: "t1")
        #expect(reloaded.online.map(\.providerID) == ["v4", "v1"])
        #expect(reloaded.libraryTrackIDs == ["t2"])

        reloaded.clearOnline()
        reloaded.clearLibrary()
        #expect(reloaded.online.isEmpty)
        #expect(reloaded.libraryTrackIDs.isEmpty)
    }
}
