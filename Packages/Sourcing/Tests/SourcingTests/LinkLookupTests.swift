import Foundation
import Testing
@testable import Sourcing
import Core

/// Трек и альбом по ссылке: /next (WEB_REMIX) для видео, /browse «VL<плейлист>» для альбомного плейлиста.
/// Фикстуры — живые ответы 2026-12-06 (урезаны, как остальные):
/// - next-airbag: /next {videoId:"jNY_wLukVW0"} — композиция с альбомом;
/// - next-creep-omv: /next {videoId:"XFkzRNyygfk"} — клип: артист, просмотры, без альбома;
/// - next-unavailable: /next {videoId:"xxxxxxxxxxx"} — очередь пуста;
/// - playlist-browse-okcomputer: /browse {browseId:"VLOLAK5uy_nc6afxSnmK8OFML8dF9q_0D1MBMXsGnL4"};
/// - playlist-browse-missing: /browse несуществующего «VLOLAK5uy_zzz…».
struct LinkLookupTests {
    static let airbag = "jNY_wLukVW0"
    static let okComputerList = "OLAK5uy_nc6afxSnmK8OFML8dF9q_0D1MBMXsGnL4"

    @Test func parsesASongWithItsAlbum() throws {
        let track = try #require(try InnerTubeSearch.parseWatchTrack(try Fixture.data("next-airbag"), videoID: Self.airbag))
        #expect(track.provider == .youtube)
        #expect(track.providerID == Self.airbag)
        #expect(track.title == "Airbag")
        #expect(track.artist == "Radiohead")
        #expect(track.artists == [ArtistCredit(name: "Radiohead", browseID: "UCr_iyUANcn9OX_yy9piYoLw")])
        #expect(track.album == "OK Computer")
        #expect(track.albumBrowseID == "MPREb_yXhSI4FCUo6")
        #expect(track.durationSeconds == 288)
        #expect(track.thumbnailURL?.absoluteString.hasSuffix("=w544-h544-l90-rj") == true)
    }

    /// Клип: «Radiohead • 1,6 млрд просмотров • …» — артист есть, альбома нет; превью i.ytimg как есть.
    @Test func parsesAMusicVideoWithoutAlbum() throws {
        let track = try #require(try InnerTubeSearch.parseWatchTrack(try Fixture.data("next-creep-omv"),
                                                                    videoID: "XFkzRNyygfk"))
        #expect(track.title == "Creep")
        #expect(track.artist == "Radiohead")
        #expect(track.album == nil)
        #expect(track.albumBrowseID == nil)
        #expect(track.durationSeconds == 237)
        #expect(track.thumbnailURL?.host() == "i.ytimg.com")
    }

    @Test func unavailableVideoIsNil() throws {
        #expect(try InnerTubeSearch.parseWatchTrack(try Fixture.data("next-unavailable"), videoID: "xxxxxxxxxxx") == nil)
        // В очереди есть видео, но не то, что просили, — тоже nil.
        #expect(try InnerTubeSearch.parseWatchTrack(try Fixture.data("next-airbag"), videoID: "XFkzRNyygfk") == nil)
        #expect(throws: SourceError.searchFailed("ответ не JSON")) {
            try InnerTubeSearch.parseWatchTrack(Data("<html>".utf8), videoID: Self.airbag)
        }
    }

    @Test func nextRequest() throws {
        let r = InnerTubeSearch.nextRequest(videoID: Self.airbag, date: Date(timeIntervalSince1970: 1_796_493_731))
        #expect(r.url?.absoluteString == "https://music.youtube.com/youtubei/v1/next?prettyPrint=false")
        #expect(r.httpMethod == "POST")
        #expect(r.httpShouldHandleCookies == false)
        let body = Fixture.body(r)
        #expect(body["videoId"] as? String == Self.airbag)
        let client = (body["context"] as? [String: Any])?["client"] as? [String: Any]
        #expect(client?["clientName"] as? String == "WEB_REMIX")
        #expect(client?["hl"] as? String == "ru")
    }

    @Test func trackByVideoID() async throws {
        let next = try Fixture.data("next-airbag")
        let routes = RoutingTransport { path, _ in path == "/youtubei/v1/next" ? next : nil }
        let source = YouTubeSource(searcher: InnerTubeSearch(transport: routes.transport))
        let track = try #require(try await source.track(videoID: Self.airbag))
        #expect(track.title == "Airbag")
        #expect(routes.requests == ["next:\(Self.airbag)"])
    }

    @Test func trackLookupFailureIsAnHonestError() async throws {
        let routes = RoutingTransport { _, _ in nil }   // HTTP 404
        let source = YouTubeSource(searcher: InnerTubeSearch(transport: routes.transport))
        await #expect(throws: SourceError.searchFailed("HTTP 404")) {
            try await source.track(videoID: Self.airbag)
        }
    }

    /// Альбом плейлиста — browseId альбома у треков плейлиста (их колонка альбома).
    @Test func albumOfAnAlbumPlaylist() async throws {
        let page = try Fixture.data("playlist-browse-okcomputer")
        let routes = RoutingTransport { path, _ in path == "/youtubei/v1/browse" ? page : nil }
        let source = YouTubeSource(searcher: InnerTubeSearch(transport: routes.transport))
        #expect(try await source.albumBrowseID(playlistID: Self.okComputerList) == "MPREb_yXhSI4FCUo6")
        #expect(routes.requests == ["browse:VL\(Self.okComputerList)"])
    }

    @Test func missingPlaylistHasNoAlbum() throws {
        #expect(try InnerTubeSearch.parsePlaylistAlbum(try Fixture.data("playlist-browse-missing")) == nil)
    }

    /// Треки плейлиста из разных альбомов: берётся альбом большинства.
    @Test func playlistAlbumIsTheMostCommonOne() throws {
        let original = String(decoding: try Fixture.data("playlist-browse-okcomputer"), as: UTF8.self)
        // Ссылка на альбом — по одной у каждого из 12 треков; у первых пяти — «другой альбом».
        #expect(original.ranges(of: "MPREb_yXhSI4FCUo6").count == 12)
        let patched = original.replacing("MPREb_yXhSI4FCUo6", with: "MPREb_other", maxReplacements: 5)
        #expect(try InnerTubeSearch.parsePlaylistAlbum(Data(patched.utf8)) == "MPREb_yXhSI4FCUo6")
    }
}
