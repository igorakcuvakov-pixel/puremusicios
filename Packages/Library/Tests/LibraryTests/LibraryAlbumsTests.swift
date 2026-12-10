import Foundation
import GRDB
import Testing
import Core
@testable import Library

/// «Моё» → «Альбомы»: альбомы библиотеки из таблиц album/track; «Информация» трека; год и browseID альбома.
struct LibraryAlbumsTests {
    @discardableResult
    func save(_ store: LibraryStore, _ version: String, _ track: NewTrack, at seconds: Double) throws -> String {
        try store.commitVersion(.sample(id: version, temporaryURL: makeTemporaryFile(store, name: version)),
                                newTrack: track, now: Date(timeIntervalSince1970: seconds))
    }

    static func track(_ title: String, video: String, artist: String = "Radiohead", album: String?,
                      browseID: String? = nil, year: Int? = nil, cover: CoverRecord? = .sample()) -> NewTrack {
        var track = NewTrack.kino(videoID: video, artist: artist, album: album, cover: cover)
        track.title = title
        track.albumBrowseID = browseID
        track.albumYear = year
        return track
    }

    @Test func migrationV2AddsAlbumBrowseID() throws {
        let store = try makeStore()
        let columns = try store.db.read { db in try db.columns(in: "album").map(\.name) }
        #expect(columns.contains("browse_id"))
    }

    @Test func albumsAreGroupedNewestFirstWithCountsYearAndCover() throws {
        let store = try makeStore()
        try save(store, "v1", Self.track("Airbag", video: "a1", album: "OK Computer", browseID: "MPREb_yXhSI4FCUo6",
                                         year: 1997), at: 1_000)
        try save(store, "v2", Self.track("Paranoid Android", video: "a2", album: "OK Computer",
                                         browseID: "MPREb_yXhSI4FCUo6", year: 1997), at: 1_100)
        try save(store, "v3", Self.track("Группа крови", video: "k1", artist: "Кино", album: "Группа крови",
                                         cover: .sample(sha256: String(repeating: "ab12", count: 16))), at: 1_200)
        try save(store, "v4", Self.track("Сингл без альбома", video: "s1", album: nil), at: 1_300)

        let albums = try store.albums()
        #expect(albums.map(\.title) == ["Группа крови", "OK Computer"])   // новые сверху; трек без альбома не альбом
        let ok = try #require(albums.last)
        #expect(ok.artistName == "Radiohead")
        #expect(ok.year == 1997)
        #expect(ok.browseID == "MPREb_yXhSI4FCUo6")
        #expect(ok.trackCount == 2)
        #expect(ok.totalDurationMs == 450_000)
        #expect(ok.coverSHA256 == CoverRecord.sample().sha256)
        #expect(ok.coverTintHex == "#6b2f17")
        #expect(albums.first?.year == nil)                                 // год неизвестен — nil, а не 0
        #expect(albums.first?.browseID == nil)

        // Треки знают свой альбом: локальная страница альбома берёт их из «Моё».
        let tracks = try store.allTracks()
        #expect(Set(tracks.filter { $0.albumID == ok.id }.map(\.title)) == ["Airbag", "Paranoid Android"])
        #expect(tracks.first { $0.title == "Сингл без альбома" }?.albumID == nil)
    }

    /// Альбом, скачанный из поиска (год и browseID неизвестны), узнаёт их от следующего трека или со страницы альбома.
    @Test func yearAndBrowseIDFillInLaterButAreNeverOverwritten() throws {
        let store = try makeStore()
        try save(store, "v1", Self.track("Airbag", video: "a1", album: "OK Computer"), at: 1_000)
        #expect(try store.albums().first?.year == nil)
        try save(store, "v2", Self.track("Let Down", video: "a3", album: "OK Computer", browseID: "MPREb_yXhSI4FCUo6",
                                         year: 1997), at: 1_100)
        var album = try #require(try store.albums().first)
        #expect(album.year == 1997)
        #expect(album.browseID == "MPREb_yXhSI4FCUo6")

        try store.annotateAlbum(id: album.id, browseID: "MPREb_other", year: 2017)
        album = try #require(try store.albums().first)
        #expect(album.year == 1997)
        #expect(album.browseID == "MPREb_yXhSI4FCUo6")

        let other = try save(store, "v3", Self.track("Creep", video: "c1", album: "Pablo Honey"), at: 1_200)
        let pablo = try #require(try store.albums().first { $0.title == "Pablo Honey" })
        try store.annotateAlbum(id: pablo.id, browseID: "MPREb_DciERiuADkS", year: 1993)
        let annotated = try #require(try store.albums().first { $0.title == "Pablo Honey" })
        #expect(annotated.year == 1993)
        #expect(annotated.browseID == "MPREb_DciERiuADkS")
        #expect(try store.allTracks().contains { $0.id == other })
    }

    @Test func observeAlbumsFollowsCommitsAndDeletes() async throws {
        let store = try makeStore()
        var iterator = store.observeAlbums().makeAsyncIterator()
        #expect(try await iterator.next()?.isEmpty == true)
        let id = try save(store, "v1", Self.track("Airbag", video: "a1", album: "OK Computer"), at: 1_000)
        #expect(try await iterator.next()?.map(\.title) == ["OK Computer"])
        try store.deleteTrack(id: id)
        #expect(try await iterator.next()?.isEmpty == true)
    }

    /// «Информация»: всё из библиотеки, без сети.
    @Test func trackDetailsCarryPassportVersionAndLoudness() throws {
        let store = try makeStore()
        let id = try save(store, "f001", Self.track("Airbag", video: "jNY_wLukVW0", album: "OK Computer", year: 1997),
                          at: 1_796_493_731)
        let details = try #require(try store.trackDetails(id: id))
        #expect(details.title == "Airbag")
        #expect(details.artistName == "Radiohead")
        #expect(details.albumTitle == "OK Computer")
        #expect(details.albumYear == 1997)
        #expect(details.durationMs == 225_000)
        #expect(details.provider == .youtube)
        #expect(details.providerID == "jNY_wLukVW0")
        #expect(details.source == SourceInfo(codec: .opus, container: .webm, kbps: 137, lossless: false,
                                             sampleRate: 48_000))
        #expect(details.codec == .opus)
        #expect(details.kbps == 137)
        #expect(details.mode == .remux)
        #expect(details.sizeBytes == 3_876_625)
        #expect(details.loudnessLUFS == -8.9)
        #expect(details.peakDB == -0.3)
        #expect(details.gainDB == -5.1)
        #expect(details.createdAt == "2026-12-05T18:02:11Z")
        #expect(details.fileRelativePath == "Music/f001.caf")
        #expect(try store.trackDetails(id: "нет-такого") == nil)
    }
}
