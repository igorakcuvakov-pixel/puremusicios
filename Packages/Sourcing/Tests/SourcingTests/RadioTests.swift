import Foundation
import Testing
@testable import Sourcing
import Core

/// Радио (план 14): «волна» YouTube Music через /youtubei/v1/next (WEB_REMIX). Фикстуры — живые ответы 2026-12-06
/// (hl=ru, без cookie), урезаны как остальные: служебные ключи выкинуты, оставлена вкладка «Далее»:
/// - radio-airbag: {videoId:"jNY_wLukVW0", playlistId:"RDAMVMjNY_wLukVW0", params:"wAEB"} — 50 строк, первая — сам «Airbag»;
/// - radio-airbag-more: {continuation} первой страницы — 49 строк в continuationContents.playlistPanelContinuation;
/// - radio-list-airbag: {playlistId:"RDAMVMjNY_wLukVW0", params:"wAEB"} без videoId — 50 строк, первая «Let Down».
struct RadioTests {
    static let airbag = "jNY_wLukVW0"
    static let firstToken = "CDISPhILX2ZUV21VbFRFcUUiEVJEQU1WTWpOWV93THVrVlcwMgR3QUVCODHQAQH6ARBENjI1QUI0MDI5NEQzODFEGAo%3D"
    static let secondToken = "CDISPhILamhzeWM4MVZjQjQiEVJEQU1WTWpOWV93THVrVlcwMgR3QUVCODHQAQH6ARBENjI1QUI0MDI5NEQzODFEGAo%3D"
    static let listToken = "CDISPhILTk1SaHg3MWJHbzQiEVJEQU1WTWpOWV93THVrVlcwMgR3QUVCODHQAQH6ARBENjI1QUI0MDI5NEQzODFEGAo%3D"

    // MARK: - Запросы

    @Test func waveRequestFromATrack() {
        let request = InnerTubeSearch.radioRequest(.video(Self.airbag), date: Date(timeIntervalSince1970: 1_765_000_000))
        #expect(request.url?.path() == "/youtubei/v1/next")
        #expect(request.httpMethod == "POST" && request.httpShouldHandleCookies == false)
        let body = Fixture.body(request)
        #expect(body["videoId"] as? String == Self.airbag)
        #expect(body["playlistId"] as? String == "RDAMVM" + Self.airbag)
        #expect(body["params"] as? String == "wAEB")
        #expect(body["isAudioOnly"] as? Bool == true)
        #expect(body["enablePersistentPlaylistPanel"] as? Bool == true)
        #expect(body["tunerSettingValue"] as? String == "AUTOMIX_SETTING_NORMAL")
        #expect(InnerTubeSearch.value(body, ["context", "client", "clientName"]) as? String == "WEB_REMIX")
        #expect(body["continuation"] == nil)
    }

    @Test func waveRequestFromAPlaylistAndTheNextPage() {
        let list = Fixture.body(InnerTubeSearch.radioRequest(.playlist("RDEMabc"), date: Date()))
        #expect(list["playlistId"] as? String == "RDEMabc")
        #expect(list["videoId"] == nil)
        #expect(list["params"] as? String == "wAEB")
        let more = Fixture.body(InnerTubeSearch.radioMoreRequest(continuation: Self.firstToken, date: Date()))
        #expect(more["continuation"] as? String == Self.firstToken)
        #expect(more["videoId"] == nil && more["playlistId"] == nil && more["params"] == nil)
        #expect(more["isAudioOnly"] as? Bool == true)
    }

    // MARK: - Разбор

    @Test func parsesTheFirstPageOfTheWave() throws {
        let page = try InnerTubeSearch.parseRadio(try Fixture.data("radio-airbag"))
        #expect(page.tracks.count == 50)
        #expect(Set(page.tracks.map(\.providerID)).count == 50)
        #expect(page.continuation == Self.firstToken)
        let seed = try #require(page.tracks.first)
        #expect(seed.providerID == Self.airbag && seed.title == "Airbag" && seed.durationSeconds == 288)
        let jigsaw = page.tracks[1]
        #expect(jigsaw.provider == .youtube && jigsaw.providerID == "CvjRlYpXS5U")
        #expect(jigsaw.title == "Jigsaw Falling Into Place")
        #expect(jigsaw.artist == "Radiohead")
        #expect(jigsaw.artists == [ArtistCredit(name: "Radiohead", browseID: "UCr_iyUANcn9OX_yy9piYoLw")])
        #expect(jigsaw.album == "In Rainbows" && jigsaw.albumBrowseID == "MPREb_R6C9lU4QEg2")
        #expect(jigsaw.durationSeconds == 249)
        #expect(jigsaw.thumbnailURL?.absoluteString.hasSuffix("=w544-h544-l90-rj") == true)
        let crush = page.tracks[19]
        #expect(crush.title == "Instant Crush (feat. Julian Casablancas)")
        #expect(crush.artist == "Daft Punk и Julian Casablancas")
        #expect(crush.artists == [ArtistCredit(name: "Daft Punk", browseID: "UCRr1xG_2WIDs18a6cIiCxeA"),
                                  ArtistCredit(name: "Julian Casablancas", browseID: "UCWhpbdGLnR8XtXLr0yl2nYA")])
        #expect(crush.durationSeconds == 338)
        #expect(page.tracks.last?.title == "Subterranean Homesick Alien")
    }

    /// Следующая страница — в continuationContents (contents там — пустая заглушка очереди). Повторов много:
    /// 35 из 49 уже были на первой странице — убирает их RadioStation, а не разбор.
    @Test func parsesTheNextPageFromContinuationContents() throws {
        let page = try InnerTubeSearch.parseRadio(try Fixture.data("radio-airbag-more"))
        #expect(page.tracks.count == 49)
        #expect(page.continuation == Self.secondToken)
        #expect(page.tracks.first?.providerID == "EgkI1zI61bQ" && page.tracks.first?.title == "Let Down")
        #expect(page.tracks[1].title == "505" && page.tracks[1].artist == "Arctic Monkeys")
        let first = Set(try InnerTubeSearch.parseRadio(try Fixture.data("radio-airbag")).tracks.map(\.providerID))
        #expect(page.tracks.filter { first.contains($0.providerID) }.count == 35)
        #expect(!page.tracks.contains { $0.providerID == Self.airbag })
    }

    @Test func parsesTheWaveOfAPlaylistWithoutAVideo() throws {
        let page = try InnerTubeSearch.parseRadio(try Fixture.data("radio-list-airbag"))
        #expect(page.tracks.count == 50)
        #expect(page.tracks.first?.title == "Let Down")
        #expect(page.tracks.last?.title == "Let It Happen" && page.tracks.last?.artist == "Tame Impala")
        #expect(page.continuation == Self.listToken)
    }

    /// Радио не проходит фильтр слов запроса плана 06 (`SourceMerge` → `TrackMatcher.coversQuery`): строка волны
    /// не обязана называть семя. Фильтр по «Airbag» оставил бы из 50 строк одну — само семя.
    @Test func radioRowsNeverMeetTheQueryFilter() throws {
        let page = try InnerTubeSearch.parseRadio(try Fixture.data("radio-airbag"))
        #expect(page.tracks.count == 50)
        #expect(page.tracks.filter { TrackMatcher.coversQuery("Airbag", $0) }.map(\.providerID) == [Self.airbag])
    }

    /// Строка в обёртке («основная» + «другая версия») — берётся основная; строка с unplayableText пропускается;
    /// повтор videoId — один раз.
    @Test func wrappedUnplayableAndRepeatedRows() throws {
        func row(_ id: String, _ title: String) -> [String: Any] {
            let artist: [String: Any] = ["text": "Кино",
                                         "navigationEndpoint": ["browseEndpoint": ["browseId": ArtistTests.kino]]]
            return ["videoId": id, "title": ["runs": [["text": title]]], "longBylineText": ["runs": [artist]],
                    "lengthText": ["runs": [["text": "3:45"]]]]
        }
        var broken = row("bbbbbbbbbbb", "Недоступная")
        broken["unplayableText"] = ["runs": [["text": "Видео недоступно"]]]
        let wrapper: [String: Any] = [
            "counterpart": [["counterpartRenderer": ["playlistPanelVideoRenderer": row("ccccccccccc", "Клип")]]],
            "primaryRenderer": ["playlistPanelVideoRenderer": row("aaaaaaaaaaa", "Группа крови")],
        ]
        let contents: [[String: Any]] = [
            ["playlistPanelVideoWrapperRenderer": wrapper],
            ["playlistPanelVideoRenderer": broken],
            ["playlistPanelVideoRenderer": row("aaaaaaaaaaa", "Группа крови")],
            ["playlistPanelVideoRenderer": row("ddddddddddd", "Кукушка")],
        ]
        let root: [String: Any] = ["contents": ["playlistPanelRenderer": ["contents": contents]]]
        let page = try InnerTubeSearch.parseRadio(try JSONSerialization.data(withJSONObject: root))
        #expect(page.tracks.map(\.providerID) == ["aaaaaaaaaaa", "ddddddddddd"])
        #expect(page.tracks.first?.artists == [ArtistCredit(name: "Кино", browseID: ArtistTests.kino)])
        #expect(page.tracks.first?.durationSeconds == 225)
        #expect(page.continuation == nil)
    }

    @Test func noQueueIsAnEmptyPageAndNotJSONThrows() throws {
        let empty = try InnerTubeSearch.parseRadio(try Fixture.data("next-unavailable"))
        #expect(empty.tracks.isEmpty && empty.continuation == nil)
        #expect(throws: SourceError.searchFailed("ответ не JSON")) {
            try InnerTubeSearch.parseRadio(Data("<html>".utf8))
        }
    }

    // MARK: - Источник

    @Test func sourceAsksNextForTheWaveAndItsPages() async throws {
        let (first, more) = (try Fixture.data("radio-airbag"), try Fixture.data("radio-airbag-more"))
        let routes = RoutingTransport { path, body in
            guard path == "/youtubei/v1/next" else { return nil }
            return body["continuation"] == nil ? first : more
        }
        let source = YouTubeSource(searcher: InnerTubeSearch(transport: routes.transport))
        let page = try await source.radio(.video(Self.airbag))
        let next = try await source.radioMore(try #require(page.continuation))
        #expect(page.tracks.count == 50 && next.tracks.count == 49)
        #expect(routes.requests == ["next:\(Self.airbag)", "next+:CDISPhIL"])
        _ = try await source.radio(.playlist("RDEMabc"))
        #expect(routes.requests.last == "next:@RDEMabc")
    }

    @Test func httpErrorIsASearchFailure() async {
        let routes = RoutingTransport { _, _ in nil }
        let source = YouTubeSource(searcher: InnerTubeSearch(transport: routes.transport))
        await #expect(throws: SourceError.searchFailed("HTTP 404")) {
            try await source.radio(.video(Self.airbag))
        }
    }

    /// Семя не с YouTube (трек библиотеки из Jamendo, импорт): тот же трек ищется «Песнями» по «артист название».
    /// Строка YouTube — она сама, без сети.
    @Test func findTrackKeepsAYouTubeRowAndSearchesForOthers() async throws {
        let letDown = try Fixture.data("songs-radiohead-let-down")
        let routes = RoutingTransport { path, _ in path == "/youtubei/v1/search" ? letDown : nil }
        let source = YouTubeSource(searcher: InnerTubeSearch(transport: routes.transport))
        let youtube = Candidate(provider: .youtube, providerID: Self.airbag, title: "Airbag", artist: "Radiohead",
                                album: nil, durationSeconds: 288, thumbnailURL: nil)
        #expect(try await source.findTrack(like: youtube) == youtube)
        #expect(routes.requests.isEmpty)
        let jamendo = Candidate(provider: .jamendo, providerID: "5", title: "Let Down", artist: "Radiohead",
                                album: nil, durationSeconds: 299, thumbnailURL: nil)
        #expect(try await source.findTrack(like: jamendo)?.providerID == "ZVgHPSyEIqk")
        #expect(routes.requests == ["search:Radiohead Let Down"])
        let live = Candidate(provider: .archive, providerID: "x", title: "Let Down", artist: "Radiohead",
                             album: nil, durationSeconds: 341, thumbnailURL: nil)
        #expect(try await source.findTrack(like: live) == nil)             // другая запись — не тот трек
    }
}
