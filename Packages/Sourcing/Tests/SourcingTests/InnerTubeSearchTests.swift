import Foundation
import Testing
import Core
@testable import Sourcing

struct InnerTubeSearchTests {
    /// Урезанный ответ /youtubei/v1/search (WEB_REMIX, фильтр «Песни»): обёртки, два трека и элемент без videoId.
    static let fixture = Data(#"""
    {"contents":{"tabbedSearchResultsRenderer":{"tabs":[{"tabRenderer":{"content":{"sectionListRenderer":{"contents":[
     {"itemSectionRenderer":{"contents":[{"showingResultsForRenderer":{}}]}},
     {"musicShelfRenderer":{"title":{"runs":[{"text":"Песни"}]},"contents":[
      {"musicResponsiveListItemRenderer":{
        "thumbnail":{"musicThumbnailRenderer":{"thumbnail":{"thumbnails":[
          {"url":"https://lh3.googleusercontent.com/abc=w60-h60-l90-rj","width":60,"height":60},
          {"url":"https://lh3.googleusercontent.com/abc=w120-h120-l90-rj","width":120,"height":120}]}}},
        "flexColumns":[
          {"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":[{"text":"Звезда по имени Солнце","navigationEndpoint":{"watchEndpoint":{"videoId":"xK3pQ9mZ2aB"}}}]}}},
          {"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":[
            {"text":"Кино","navigationEndpoint":{"browseEndpoint":{"browseId":"UCkino"}}},
            {"text":" • "},
            {"text":"Звезда по имени Солнце","navigationEndpoint":{"browseEndpoint":{"browseId":"MPREb_album1"}}},
            {"text":" • "},
            {"text":"3:45"}]}}}],
        "playlistItemData":{"videoId":"xK3pQ9mZ2aB"}}},
      {"musicResponsiveListItemRenderer":{
        "flexColumns":[
          {"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":[{"text":"Weird Fishes/Arpeggi"}]}}},
          {"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":[
            {"text":"Radiohead","navigationEndpoint":{"browseEndpoint":{"browseId":"UCradio"}}},
            {"text":" & "},
            {"text":"Thom Yorke","navigationEndpoint":{"browseEndpoint":{"browseId":"UCthom"}}},
            {"text":" • "},
            {"text":"1:02:03"}]}}}],
        "overlay":{"musicItemThumbnailOverlayRenderer":{"content":{"musicPlayButtonRenderer":{"playNavigationEndpoint":{"watchEndpoint":{"videoId":"Wf1sh3sArP0"}}}}}}}},
      {"musicResponsiveListItemRenderer":{"flexColumns":[{"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":[{"text":"Без id"}]}}}]}}
     ]}}
    ]}}}}]}}}
    """#.utf8)

    @Test func parsesSongs() throws {
        let songs = try InnerTubeSearch.parseSongs(Self.fixture, limit: 10)
        #expect(songs == [
            Candidate(provider: .youtube, providerID: "xK3pQ9mZ2aB", title: "Звезда по имени Солнце", artist: "Кино",
                      album: "Звезда по имени Солнце", durationSeconds: 225,
                      thumbnailURL: URL(string: "https://lh3.googleusercontent.com/abc=w544-h544-l90-rj"),
                      albumBrowseID: "MPREb_album1",
                      artists: [ArtistCredit(name: "Кино", browseID: "UCkino")]),
            Candidate(provider: .youtube, providerID: "Wf1sh3sArP0", title: "Weird Fishes/Arpeggi",
                      artist: "Radiohead & Thom Yorke", album: nil, durationSeconds: 3_723, thumbnailURL: nil,
                      artists: [ArtistCredit(name: "Radiohead", browseID: "UCradio"),
                                ArtistCredit(name: "Thom Yorke", browseID: "UCthom")]),
        ])
    }

    /// Живой ответ «Песни» на недопечатанное «radiohe»: порядок сервера, колонки артист • альбом • длительность.
    @Test func parsesLiveRadioheInServerOrder() throws {
        let songs = try InnerTubeSearch.parseSongs(try Fixture.data("songs-radiohe"), limit: 10)
        #expect(songs.map(\.title) == ["Creep", "Let Down", "Fake Plastic Trees", "No Surprises", "Let Down",
                                        "Everything In Its Right Place", "Karma Police", "High and Dry",
                                        "Paranoid Android", "Exit Music (For A Film)"])
        #expect(songs.allSatisfy { $0.artist == "Radiohead" })
        #expect(songs[0] == Candidate(
            provider: .youtube, providerID: "9RfVp-GhKfs", title: "Creep", artist: "Radiohead", album: "Creep",
            durationSeconds: 239,
            thumbnailURL: URL(string: "https://yt3.googleusercontent.com/-h_EmlrGLsJwhih3lVHGDmK3CAmLdpqEIeerAuJ71qmJeZ_5zYf9ElWIEBNiB_6_CbXh4qHchBpOqhCu=w544-h544-l90-rj"),
            albumBrowseID: "MPREb_TgQPwAzodvg", artists: [ArtistCredit(name: "Radiohead", browseID: "UCr_iyUANcn9OX_yy9piYoLw")]))
        #expect(songs[9].album == "OK Computer" && songs[9].albumBrowseID == "MPREb_yXhSI4FCUo6")
        #expect(songs[9].durationSeconds == 268)
    }

    @Test func respectsLimit() throws {
        #expect(try InnerTubeSearch.parseSongs(Self.fixture, limit: 1).map(\.providerID) == ["xK3pQ9mZ2aB"])
    }

    @Test func notJSONIsAnHonestError() {
        #expect(throws: SourceError.searchFailed("ответ не JSON")) {
            try InnerTubeSearch.parseSongs(Data("<html>".utf8), limit: 10)
        }
    }

    @Test func durations() {
        #expect(InnerTubeSearch.parseDuration("3:45") == 225)
        #expect(InnerTubeSearch.parseDuration("1:02:03") == 3_723)
        #expect(InnerTubeSearch.parseDuration("0:59") == 59)
        #expect(InnerTubeSearch.parseDuration("1989") == nil)
        #expect(InnerTubeSearch.parseDuration("3:7") == nil)
    }

    @Test func requestIsWebRemixSongsSearch() throws {
        let date = Date(timeIntervalSince1970: 1_796_493_731)   // 2026-12-05
        let r = InnerTubeSearch.request(query: "кино звезда", date: date)
        #expect(r.url?.absoluteString == "https://music.youtube.com/youtubei/v1/search?prettyPrint=false")
        #expect(r.httpMethod == "POST")
        #expect(r.timeoutInterval == 8)   // G1: не больше 8 с на источник
        let bodyData = try #require(r.httpBody)
        let body = try #require(try JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        let client = (body["context"] as? [String: Any])?["client"] as? [String: Any]
        #expect(r.httpShouldHandleCookies == false)
        #expect(client?["clientName"] as? String == "WEB_REMIX")
        #expect(client?["clientVersion"] as? String == "1.20261205.01.00")
        #expect(client?["hl"] as? String == "ru")
        #expect(body["query"] as? String == "кино звезда")
        #expect(body["params"] as? String == "EgWKAQIIAWoKEAMQBBAJEAoQBQ%3D%3D")
    }

    @Test func httpErrorIsReported() async {
        let search = InnerTubeSearch(transport: { request in
            (Data(), HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!)
        })
        await #expect(throws: SourceError.searchFailed("HTTP 500")) {
            try await search.songs("кино")
        }
    }

    @Test func sourceSearchesSongs() async throws {
        let fixture = Self.fixture
        let source = YouTubeSource(searcher: InnerTubeSearch(transport: { request in
            (fixture, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }))
        #expect(source.provider == .youtube)
        #expect(try await source.search("кино").count == 2)
    }

    /// «Let Down»: у нескольких исполнителей каждый — со своим каналом; имя со ссылкой не делится по запятой.
    @Test func songsKeepEachArtistWithItsChannel() throws {
        let songs = try InnerTubeSearch.parseSongs(try Fixture.data("songs-radiohead-let-down"), limit: 20)
        let credits = Dictionary(songs.map { ($0.artist ?? "", $0.artists) }, uniquingKeysWith: { first, _ in first })
        #expect(credits["eibell, Odd Era. и fedo DJ"] == [
            ArtistCredit(name: "eibell", browseID: "UCDmv-XO32ztwT3FkVQykPCQ"),
            ArtistCredit(name: "Odd Era."),
            ArtistCredit(name: "fedo DJ", browseID: "UCxzhXCyr818sgxVNoKFenZQ")])
        #expect(credits["slō и twilight"] == [
            ArtistCredit(name: "slō", browseID: "UCicBs5c3f4rp7dcc-Oo7Fmg"),
            ArtistCredit(name: "twilight", browseID: "UCOrkwQACtky11RKcEXzXXjw")])
        #expect(credits["eyeroze и Melodyz Town"] == [
            ArtistCredit(name: "eyeroze", browseID: "UCkeYWEq4frovDpE82DU1jxA"),
            ArtistCredit(name: "Melodyz Town", browseID: "UCuyMfEqonKEqYdpyFOlaKYw")])
        #expect(credits["Sweet Dreams, Sleep Tight"]
                == [ArtistCredit(name: "Sweet Dreams, Sleep Tight", browseID: "UCyswaHj8hG2YlRgVgVMDbcg")])
        #expect(credits["Radiohead"] == [ArtistCredit(name: "Radiohead", browseID: "UCr_iyUANcn9OX_yy9piYoLw")])
    }

    /// Ни у одного куска нет ссылки на канал — список неизвестен (делить будут строку).
    @Test func creditsWithoutAnyChannelAreUnknown() {
        let runs: [[String: Any]] = [["text": "A"], ["text": " & "], ["text": "B"]]
        #expect(InnerTubeSearch.artistCredits(runs).isEmpty)
    }
}
