import Foundation
import Testing
@testable import Sourcing

/// Живая сеть: `PLASTINKA_LIVE=1 swift test --filter Live`. При провале сырой ответ лежит в /tmp/ytm-search.json.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["PLASTINKA_LIVE"] == "1", "нужна сеть: PLASTINKA_LIVE=1"))
struct LiveSearchTests {
    @Test func findsKino() async throws {
        let search = InnerTubeSearch()
        let raw = try await search.raw("кино звезда по имени солнце")
        try raw.write(to: URL(filePath: "/tmp/ytm-search.json"))
        let songs = try InnerTubeSearch.parseSongs(raw, limit: 10)
        for s in songs.prefix(3) {
            print("LIVE search: \(s.providerID) «\(s.title)» — \(s.artist ?? "?") · \(s.album ?? "—") · \(s.durationSeconds ?? -1) с")
        }
        let first = try #require(songs.first)
        #expect(first.providerID.count == 11)
        #expect((first.durationSeconds ?? 0) > 60)
        #expect(first.artist != nil)
        #expect(songs.count <= 10)
    }
}

@Suite(.enabled(if: ProcessInfo.processInfo.environment["PLASTINKA_LIVE"] == "1", "нужна сеть: PLASTINKA_LIVE=1"))
struct LiveSuggestionsTests {
    @Test func suggestsRadioheadTracks() async throws {
        let found = try await InnerTubeSearch().suggestions(for: "radiohe")
        print("LIVE suggestions: artist=\(found.artist?.name ?? "—") albums=\(found.albums.map(\.title)) "
              + "tracks=\(found.tracks.map { "\($0.title) · \($0.album ?? "—")" })")
        #expect(found.artist?.name == "Radiohead")
        #expect(found.tracks.count >= 3)
        #expect(found.tracks.allSatisfy { $0.providerID.count == 11 && $0.artist == "Radiohead" })
    }
}

@Suite(.enabled(if: ProcessInfo.processInfo.environment["PLASTINKA_LIVE"] == "1", "нужна сеть: PLASTINKA_LIVE=1"))
struct LiveAlbumTests {
    @Test func findsAndOpensOKComputer() async throws {
        let source = YouTubeSource()
        let ref = try #require(try await source.findAlbum(artist: "Radiohead", title: "OK Computer"))
        let album = try await source.album(browseID: ref.browseID)
        print("LIVE album: \(ref.browseID) «\(album.ref.title)» \(album.artist ?? "—") \(album.year ?? 0) "
              + "\(album.trackCount) треков \(album.totalSeconds ?? 0) с, по поиску: "
              + "\(album.tracks.filter(\.matchedBySearch).map(\.title)), нет: \(album.tracks.filter { $0.candidate == nil }.map(\.title))")
        #expect(ref.browseID == "MPREb_yXhSI4FCUo6")
        #expect(album.trackCount == 12 && album.tracks.count == 12)
        #expect(album.tracks.allSatisfy { $0.candidate?.albumBrowseID == ref.browseID })
        #expect(album.coverURL?.absoluteString.contains("=w1200-h1200") == true)
    }

    /// Сборник (поправка 1): «Pulp Fiction (Music From The Motion Picture)», шапка «Разные исполнители», у строк свой
    /// артист; серые треки ищутся по артисту трека.
    @Test func opensACompilationWithTrackArtists() async throws {
        let album = try await YouTubeSource().album(browseID: "MPREb_mxZOkRFDgum")
        print("LIVE compilation: «\(album.ref.title)» \(album.artist ?? "—"), "
              + "по поиску: \(album.tracks.filter(\.matchedBySearch).map { "\($0.artist ?? "?") — \($0.title)" }), "
              + "нет: \(album.tracks.filter { $0.candidate == nil }.map(\.title))")
        #expect(album.artist != nil)
        let ownArtist = album.tracks.filter { $0.artist != nil }
        #expect(ownArtist.count > album.tracks.count / 2)
        #expect(ownArtist.allSatisfy { $0.candidate == nil || $0.candidate?.artist == $0.artist })
    }
}

@Suite(.enabled(if: ProcessInfo.processInfo.environment["PLASTINKA_LIVE"] == "1", "нужна сеть: PLASTINKA_LIVE=1"))
struct LiveLinkTests {
    @Test func opensTrackAndAlbumPlaylistLinks() async throws {
        let source = YouTubeSource()
        let track = try #require(try await source.track(videoID: "jNY_wLukVW0"))
        print("LIVE link track: «\(track.title)» \(track.artist ?? "?") · \(track.album ?? "—") · \(track.durationSeconds ?? -1) с "
              + "\(track.albumBrowseID ?? "—")")
        #expect(track.title == "Airbag" && track.artist == "Radiohead" && track.albumBrowseID == "MPREb_yXhSI4FCUo6")
        #expect(try await source.track(videoID: "xxxxxxxxxxx") == nil)
        let album = try await source.albumBrowseID(playlistID: "OLAK5uy_nc6afxSnmK8OFML8dF9q_0D1MBMXsGnL4")
        print("LIVE link album playlist → \(album ?? "nil")")
        #expect(album == "MPREb_yXhSI4FCUo6")
    }
}
