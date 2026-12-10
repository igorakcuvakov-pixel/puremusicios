import Foundation
import Testing
import Synchronization
@testable import Sourcing
import Core

/// Подсказки-треки: music/get_search_suggestions, вторая секция (musicResponsiveListItemRenderer).
struct SuggestionsTests {
    static let radioheadID = "UCr_iyUANcn9OX_yy9piYoLw"

    static func track(_ id: String, _ title: String, album: String, albumID: String, thumb: String) -> Candidate {
        Candidate(provider: .youtube, providerID: id, title: title, artist: "Radiohead", album: album,
                  durationSeconds: nil, thumbnailURL: URL(string: thumb), albumBrowseID: albumID,
                  artists: [ArtistCredit(name: "Radiohead", browseID: "UCr_iyUANcn9OX_yy9piYoLw")])
    }

    @Test func radioheParsesArtistAndFourSongs() throws {
        let found = try InnerTubeSearch.parseTrackSuggestions(try Fixture.data("suggestions-radiohe"))
        let artist = try #require(found.artist)
        #expect(artist.name == "Radiohead")
        #expect(artist.browseID == Self.radioheadID)
        #expect(artist.thumbnailURL?.absoluteString.hasSuffix("=w544-h544-p-l90-rj") == true)
        #expect(found.albums.isEmpty)
        #expect(found.tracks.map(\.title) == ["Creep", "Let Down", "Everything In Its Right Place", "Exit Music (For A Film)"])
        #expect(found.tracks.allSatisfy { $0.artist == "Radiohead" && $0.durationSeconds == nil })
        // Вторая колонка «Композиция • Radiohead • 2,4 млрд прослушиваний»: тип и прослушивания не артист.
        #expect(found.tracks[0] == Self.track(
            "9RfVp-GhKfs", "Creep", album: "Creep", albumID: "MPREb_TgQPwAzodvg",
            thumb: "https://yt3.googleusercontent.com/-h_EmlrGLsJwhih3lVHGDmK3CAmLdpqEIeerAuJ71qmJeZ_5zYf9ElWIEBNiB_6_CbXh4qHchBpOqhCu=w544-h544-l90-rj"))
        #expect(found.tracks[1].album == "OK Computer OKNOTOK 1997 2017")
        #expect(found.tracks[1].albumBrowseID == "MPREb_b9Yfli6Cg79")
        #expect(found.tracks[3].providerID == "Bf01riuiJWA")
        #expect(found.tracks[3].albumBrowseID == "MPREb_yXhSI4FCUo6")
    }

    @Test func albumNameSuggestsTheAlbum() throws {
        let found = try InnerTubeSearch.parseTrackSuggestions(try Fixture.data("suggestions-ok-compu"))
        #expect(found.artist == nil)
        #expect(found.albums.count == 1)
        let album = try #require(found.albums.first)
        #expect(album.browseID == "MPREb_yXhSI4FCUo6")
        #expect(album.id == "MPREb_yXhSI4FCUo6")
        #expect(album.title == "OK Computer")
        #expect(album.artist == "Radiohead")
        #expect(album.year == 1997)
        #expect(album.kind == .album)
        #expect(album.thumbnailURL?.absoluteString.hasSuffix("=w544-h544-l90-rj") == true)
        #expect(found.tracks.map(\.providerID) == ["7374CZQoS2Y"])
        #expect(found.tracks.first?.title == "No Surprises")
    }

    /// Клип (не ATV) идёт после композиций, повтор по videoId выкинут.
    @Test func videosGoAfterSongsAndDuplicatesAreDropped() throws {
        var root = try Fixture.json("suggestions-radiohe")
        var sections = try #require(root["contents"] as? [[String: Any]])
        var section = try #require(sections[1]["searchSuggestionsSectionRenderer"] as? [String: Any])
        var items = try #require(section["contents"] as? [[String: Any]])
        // Creep (items[1]) делаем клипом: тип видео меняется во всех ссылках на него.
        let creep = try #require(items[1]["musicResponsiveListItemRenderer"])
        let video = try JSONSerialization.jsonObject(with: Data(
            String(decoding: try JSONSerialization.data(withJSONObject: creep), as: UTF8.self)
                .replacingOccurrences(of: "MUSIC_VIDEO_TYPE_ATV", with: "MUSIC_VIDEO_TYPE_OMV").utf8))
        items[1] = ["musicResponsiveListItemRenderer": video]
        items.append(items[2])   // Let Down второй раз
        section["contents"] = items
        sections[1]["searchSuggestionsSectionRenderer"] = section
        root["contents"] = sections
        let found = try InnerTubeSearch.parseTrackSuggestions(try JSONSerialization.data(withJSONObject: root))
        #expect(found.tracks.map(\.title) == ["Let Down", "Everything In Its Right Place", "Exit Music (For A Film)", "Creep"])
    }

    @Test func textOnlyAnswerHasNoTracks() throws {
        let json = #"{"contents":[{"searchSuggestionsSectionRenderer":{"contents":[{"searchSuggestionRenderer":{"suggestion":{"runs":[{"text":"кино"}]}}}]}}]}"#
        #expect(try InnerTubeSearch.parseTrackSuggestions(Data(json.utf8)) == .empty)
    }

    @Test func notJSONIsAnHonestError() {
        #expect(throws: SourceError.searchFailed("ответ не JSON")) {
            try InnerTubeSearch.parseTrackSuggestions(Data("<html>".utf8))
        }
    }

    @Test func blankPrefixMakesNoRequest() async throws {
        let calls = Mutex(0)
        let fixture = try Fixture.data("suggestions-radiohe")
        let search = InnerTubeSearch(transport: { request in
            calls.withLock { $0 += 1 }
            return (fixture, Fixture.response(request, 200))
        })
        #expect(try await search.suggestions(for: "") == .empty)
        #expect(try await search.suggestions(for: "  \n ") == .empty)
        #expect(calls.withLock { $0 } == 0)
        #expect(try await search.suggestions(for: "radiohe").tracks.count == 4)
        #expect(calls.withLock { $0 } == 1)
    }

    /// Пробел в конце — знак «слово закончено» (живой ответ: «кино» → «Кинолента» Басты, «кино » → песни «Кино»),
    /// поэтому подсказки получают текст как есть.
    @Test func prefixIsSentAsIsWithTrailingSpace() async throws {
        let routes = RoutingTransport { _, _ in Data(#"{"contents":[]}"#.utf8) }
        _ = try await InnerTubeSearch(transport: routes.transport).suggestions(for: "кино ")
        #expect(routes.requests == ["suggest:кино "])
    }

    @Test func requestIsWebRemixSuggestionsWithoutCookies() throws {
        let date = Date(timeIntervalSince1970: 1_796_493_731)   // 2026-12-05
        let r = InnerTubeSearch.suggestionsRequest(prefix: "radiohe", date: date)
        #expect(r.url?.absoluteString == "https://music.youtube.com/youtubei/v1/music/get_search_suggestions?prettyPrint=false")
        #expect(r.httpMethod == "POST")
        #expect(r.httpShouldHandleCookies == false)
        #expect(r.timeoutInterval == 8)
        #expect(r.value(forHTTPHeaderField: "Origin") == "https://music.youtube.com")
        let body = Fixture.body(r)
        let client = (body["context"] as? [String: Any])?["client"] as? [String: Any]
        #expect(client?["clientName"] as? String == "WEB_REMIX")
        #expect(client?["clientVersion"] as? String == "1.20261205.01.00")
        #expect(client?["hl"] as? String == "ru")
        #expect(body["input"] as? String == "radiohe")
        #expect(body["query"] == nil && body["params"] == nil)
    }

    @Test func httpErrorIsReported() async {
        let search = InnerTubeSearch(transport: { request in (Data(), Fixture.response(request, 429)) })
        await #expect(throws: SourceError.searchFailed("HTTP 429")) {
            try await search.suggestions(for: "кино")
        }
    }

    @Test func youTubeSourceSuggestsTracks() async throws {
        let source: any SuggestionSource = YouTubeSource(
            searcher: InnerTubeSearch(transport: Fixture.ok(try Fixture.data("suggestions-radiohe"))))
        let found = try await source.suggestions(for: "radiohe")
        #expect(found.artist?.name == "Radiohead")
        #expect(found.tracks.first?.providerID == "9RfVp-GhKfs")
    }
}
