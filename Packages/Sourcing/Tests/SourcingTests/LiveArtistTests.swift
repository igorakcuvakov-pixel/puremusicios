import Foundation
import Testing
@testable import Sourcing

/// Живая сеть: `PLASTINKA_LIVE=1 swift test --filter LiveArtist`.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["PLASTINKA_LIVE"] == "1", "нужна сеть: PLASTINKA_LIVE=1"))
struct LiveArtistTests {
    @Test func radioheadChannelIsCompleteAndAlbumsGiveTracks() async throws {
        let source = YouTubeSource()
        let found = try #require(try await source.findArtist(name: "Radiohead"))
        #expect(found.browseID == "UCr_iyUANcn9OX_yy9piYoLw")
        let page = try await source.artist(browseID: found.browseID)
        print("LIVE artist: \(page.name) · \(page.audience ?? "—") · top=\(page.topTracks.count) "
              + "albums=\(page.albums.count) singles=\(page.singles.count)")
        #expect(page.topTracks.count >= 5)
        #expect(page.albums.count > 10)    // «Ещё» отдал больше, чем карусель
        #expect(page.singles.count > 10)
        let okComputer = try #require(page.albums.first { $0.title == "OK Computer" })
        let album = try await source.album(browseID: okComputer.browseID)
        let tracks = ArtistDiscography.tracks(of: [album])
        #expect(tracks.count == album.tracks.count)
    }
}
