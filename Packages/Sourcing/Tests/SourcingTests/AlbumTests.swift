import Foundation
import Testing
@testable import Sourcing

/// Альбомы YouTube Music: поиск с фильтром «Альбомы», страница альбома (/browse) и кандидат под каждый трек.
struct AlbumTests {
    static let okComputer = "MPREb_yXhSI4FCUo6"
    static let cover1200 = URL(string: "https://yt3.googleusercontent.com/SPHeXqlEhzw-pPbAx3AQU4HSD-XuSMlPtLsptfvHOjOTd6F_1ZbELaOYn1d8-jGZ5HW8O1R0pLqausuVZw=w1200-h1200-l90-rj")
    static let cover544 = URL(string: "https://yt3.googleusercontent.com/SPHeXqlEhzw-pPbAx3AQU4HSD-XuSMlPtLsptfvHOjOTd6F_1ZbELaOYn1d8-jGZ5HW8O1R0pLqausuVZw=w544-h544-l90-rj")

    /// Кандидат трека альбома: альбом, артист и обложка 1200 px — от альбома.
    static func albumCandidate(_ id: String, _ title: String, _ seconds: Int) -> Candidate {
        Candidate(provider: .youtube, providerID: id, title: title, artist: "Radiohead", album: "OK Computer",
                  durationSeconds: seconds, thumbnailURL: cover1200, albumBrowseID: okComputer)
    }

    // MARK: - Поиск альбома

    @Test func parsesAlbumSearchRows() throws {
        let refs = try InnerTubeSearch.parseAlbums(try Fixture.data("album-search-okcomputer"))
        #expect(refs.count == 20)
        #expect(refs[0] == AlbumRef(browseID: Self.okComputer, title: "OK Computer", artist: "Radiohead", year: 1997,
                                    kind: .album, thumbnailURL: Self.cover544))
        #expect(refs[1].title == "Strung Out On OK Computer: VSQ Performs Radiohead")
        #expect(refs[1].artist == "Vitamin String Quartet")
        let karma = try #require(refs.first { $0.title == "Karma Police" })
        #expect(karma.kind == .single && karma.year == 1997 && karma.browseID == "MPREb_qxaMiL4YnAQ")
        #expect(refs.first { $0.title == "Not OK Computer" }?.kind == .ep)
        #expect(refs.first { $0.title == "Alien Cake SLOWED + REVERB, Vol. 2" }?.artist == "Various Artists")
    }

    @Test func albumsRequestUsesTheAlbumsFilter() throws {
        let date = Date(timeIntervalSince1970: 1_796_493_731)   // 2026-12-05
        let r = InnerTubeSearch.albumsRequest(query: "Radiohead OK Computer", date: date)
        #expect(r.url?.absoluteString == "https://music.youtube.com/youtubei/v1/search?prettyPrint=false")
        #expect(r.httpShouldHandleCookies == false)
        let body = Fixture.body(r)
        #expect(body["query"] as? String == "Radiohead OK Computer")
        #expect(body["params"] as? String == "EgWKAQIYAWoKEAMQBBAJEAoQBQ%3D%3D")
    }

    func albumSearchSource() throws -> (YouTubeSource, RoutingTransport) {
        let albums = try Fixture.data("album-search-okcomputer")
        let routes = RoutingTransport { path, body in
            path == "/youtubei/v1/search" && body["params"] as? String == InnerTubeSearch.albumsParams ? albums : nil
        }
        return (YouTubeSource(searcher: InnerTubeSearch(transport: routes.transport)), routes)
    }

    /// Правило 3: совпадают нормализованные название И артист. Кавер VSQ (другой артист) не берётся.
    @Test func findsTheAlbumByTitleAndArtist() async throws {
        let (source, routes) = try albumSearchSource()
        let found = try await source.findAlbum(artist: "Radiohead", title: "OK Computer")
        #expect(found?.browseID == Self.okComputer)
        #expect(routes.requests == ["search:Radiohead OK Computer"])
        #expect(try await source.findAlbum(artist: "radiohead", title: "ok computer")?.browseID == Self.okComputer)
        #expect(try await source.findAlbum(artist: "404 Lord", title: "OK Computer")?.browseID == "MPREb_9eSvTwAQKIz")
        #expect(try await source.findAlbum(artist: "Radiohead", title: "Karma Police")?.kind == .single)
    }

    @Test func noMatchingAlbumIsNil() async throws {
        let (source, _) = try albumSearchSource()
        #expect(try await source.findAlbum(artist: "Radiohead", title: "Pablo Honey") == nil)
        #expect(try await source.findAlbum(artist: "Vitamin String Quartet", title: "OK Computer") == nil)
    }

    /// Поправка 1: артист неизвестен — альбома нет («Альбом не найден на YouTube Music»), в сеть не ходим.
    @Test func withoutArtistThereIsNoAlbum() async throws {
        let (source, routes) = try albumSearchSource()
        #expect(try await source.findAlbum(artist: nil, title: "OK Computer") == nil)
        #expect(try await source.findAlbum(artist: " ", title: "OK Computer") == nil)
        #expect(routes.requests.isEmpty)
    }

    // MARK: - Страница альбома

    @Test func parsesAlbumPage() throws {
        let album = try InnerTubeSearch.parseAlbum(try Fixture.data("album-browse-okcomputer"), browseID: Self.okComputer)
        #expect(album.ref == AlbumRef(browseID: Self.okComputer, title: "OK Computer", artist: "Radiohead", year: 1997,
                                      kind: .album, thumbnailURL: Self.cover544))
        #expect(album.artist == "Radiohead")
        #expect(album.year == 1997)
        #expect(album.trackCount == 12)
        #expect(album.totalSeconds == 3_228)   // 53:48 — «53 минуты» в шапке
        #expect(album.coverURL == Self.cover1200)
        #expect(album.tracks.map(\.number) == Array(1...12))
        #expect(album.tracks.map(\.title) == ["Airbag", "Paranoid Android", "Subterranean Homesick Alien",
                                              "Exit Music (For A Film)", "Let Down", "Karma Police", "Fitter Happier",
                                              "Electioneering", "Climbing Up the Walls", "No Surprises", "Lucky",
                                              "The Tourist"])
        #expect(album.tracks[0] == AlbumTrack(number: 1, title: "Airbag", durationSeconds: 288,
                                              candidate: Self.albumCandidate("jNY_wLukVW0", "Airbag", 288),
                                              matchedBySearch: false, plays: 20_000_000))
        #expect(album.tracks[11].candidate == Self.albumCandidate("HkgzObf8uVU", "The Tourist", 327))
        #expect(album.tracks.allSatisfy { $0.candidate != nil && !$0.matchedBySearch })
        #expect(album.tracks.allSatisfy { $0.artist == nil })   // альбом одного артиста: колонка артиста пуста
        #expect(album.tracks[4].id == 5)
    }

    @Test func pageWithoutAlbumHeaderIsAnHonestError() {
        #expect(throws: SourceError.searchFailed("в ответе нет альбома")) {
            try InnerTubeSearch.parseAlbum(try Fixture.data("songs-radiohe"), browseID: "MPREb_x")
        }
        #expect(throws: SourceError.searchFailed("ответ не JSON")) {
            try InnerTubeSearch.parseAlbum(Data("<html>".utf8), browseID: "MPREb_x")
        }
    }

    @Test func browseRequest() throws {
        let r = InnerTubeSearch.browseRequest(browseID: Self.okComputer, date: Date(timeIntervalSince1970: 1_796_493_731))
        #expect(r.url?.absoluteString == "https://music.youtube.com/youtubei/v1/browse?prettyPrint=false")
        #expect(r.httpMethod == "POST")
        #expect(r.httpShouldHandleCookies == false)
        #expect(r.timeoutInterval == 8)
        let body = Fixture.body(r)
        #expect(body["browseId"] as? String == Self.okComputer)
        let client = (body["context"] as? [String: Any])?["client"] as? [String: Any]
        #expect(client?["clientName"] as? String == "WEB_REMIX")
    }

    /// Все треки с videoId — правило 1, ни одного поиска.
    @Test func availableAlbumNeedsNoSearch() async throws {
        let browse = try Fixture.data("album-browse-okcomputer")
        let routes = RoutingTransport { path, _ in path == "/youtubei/v1/browse" ? browse : nil }
        let album = try await YouTubeSource(searcher: InnerTubeSearch(transport: routes.transport))
            .album(browseID: Self.okComputer)
        #expect(album.tracks.count == 12)
        #expect(routes.requests == ["browse:\(Self.okComputer)"])
    }

    /// Синтетика из живой страницы: «Let Down» (5) без videoId и серый, «Fitter Happier» (7) серый, но со своим videoId.
    static func greyedOutBrowse() throws -> Data {
        var root = try Fixture.json("album-browse-okcomputer")
        var two = try #require((root["contents"] as? [String: Any])?["twoColumnBrowseResultsRenderer"] as? [String: Any])
        var secondary = try #require(two["secondaryContents"] as? [String: Any])
        var list = try #require(secondary["sectionListRenderer"] as? [String: Any])
        var sections = try #require(list["contents"] as? [[String: Any]])
        var shelf = try #require(sections[0]["musicShelfRenderer"] as? [String: Any])
        var items = try #require(shelf["contents"] as? [[String: Any]])
        for index in [4, 6] {
            var row = try #require(items[index]["musicResponsiveListItemRenderer"] as? [String: Any])
            row["musicItemRendererDisplayPolicy"] = "MUSIC_ITEM_RENDERER_DISPLAY_POLICY_GREY_OUT"
            if index == 4 {
                row["playlistItemData"] = nil
                row["overlay"] = nil
                var columns = try #require(row["flexColumns"] as? [[String: Any]])
                columns[0] = ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": "Let Down"]]]]]
                row["flexColumns"] = columns
            }
            items[index] = ["musicResponsiveListItemRenderer": row]
        }
        shelf["contents"] = items
        sections[0]["musicShelfRenderer"] = shelf
        list["contents"] = sections
        secondary["sectionListRenderer"] = list
        two["secondaryContents"] = secondary
        root["contents"] = ["twoColumnBrowseResultsRenderer": two]
        return try JSONSerialization.data(withJSONObject: root)
    }

    @Test func greyedOutTracksHaveNoCandidateOnThePage() throws {
        let album = try InnerTubeSearch.parseAlbum(try Self.greyedOutBrowse(), browseID: Self.okComputer)
        #expect(album.tracks[4].candidate == nil && album.tracks[4].durationSeconds == 300)
        #expect(album.tracks[6].candidate == nil)   // свой videoId серого трека не играет — не берём
        #expect(album.tracks.compactMap(\.candidate).count == 10)
    }

    /// Правило 2: серый трек ищется «<артист альбома> <название>»; обязательны название и артист,
    /// плюс за длительность ±3 с и за тот же альбом.
    @Test func greyedOutTracksAreMatchedBySearch() async throws {
        let browse = try Self.greyedOutBrowse()
        let letDown = try Fixture.data("songs-radiohead-let-down")
        let fitter = try Fixture.data("songs-radiohead-fitter-happier")
        let routes = RoutingTransport { path, body in
            if path == "/youtubei/v1/browse" { return browse }
            guard body["params"] as? String == InnerTubeSearch.songsParams else { return nil }
            return switch body["query"] as? String {
            case "Radiohead Let Down": letDown
            case "Radiohead Fitter Happier": fitter
            default: nil
            }
        }
        let album = try await YouTubeSource(searcher: InnerTubeSearch(transport: routes.transport))
            .album(browseID: Self.okComputer)
        #expect(Set(routes.requests) == ["browse:\(Self.okComputer)", "search:Radiohead Let Down",
                                         "search:Radiohead Fitter Happier"])
        #expect(routes.requests.count == 3)
        // Своего «Let Down» в выдаче нет: лучший — переиздание OKNOTOK (5:00, первый из равных).
        #expect(album.tracks[4].candidate == Self.albumCandidate("ZVgHPSyEIqk", "Let Down", 300))
        #expect(album.tracks[4].matchedBySearch)
        // У серого «Fitter Happier» свой videoId (O4SzvsMFaek, не играет) — его не берём, лучший — переиздание OKNOTOK.
        #expect(album.tracks[6].candidate == Self.albumCandidate("hOYzfLS0dg0", "Fitter Happier", 118))
        #expect(album.tracks[6].matchedBySearch)
        #expect(album.tracks.filter(\.matchedBySearch).count == 2)
        #expect(album.tracks[0].candidate?.providerID == "jNY_wLukVW0")
    }

    @Test func greyedOutTrackWithoutAMatchIsNotOnYouTube() async throws {
        let browse = try Self.greyedOutBrowse()
        let letDown = try Fixture.data("songs-radiohead-let-down")
        let routes = RoutingTransport { path, _ in path == "/youtubei/v1/browse" ? browse : letDown }
        let album = try await YouTubeSource(searcher: InnerTubeSearch(transport: routes.transport))
            .album(browseID: Self.okComputer)
        #expect(album.tracks[4].candidate?.providerID == "ZVgHPSyEIqk")
        // В выдаче на «Radiohead Fitter Happier» (подменена) нет «Fitter Happier» → «нет на YouTube».
        #expect(album.tracks[6].candidate == nil)
        #expect(!album.tracks[6].matchedBySearch)
    }

    /// Словарь под key (на любой глубине) после transform; остальное как было.
    static func editing(_ node: Any, _ key: String,
                        _ transform: ([String: Any]) throws -> [String: Any]) rethrows -> Any {
        if var dict = node as? [String: Any] {
            for (k, v) in dict {
                if k == key, let inner = v as? [String: Any] {
                    dict[k] = try transform(inner)
                } else {
                    dict[k] = try editing(v, key, transform)
                }
            }
            return dict
        }
        if let array = node as? [Any] { return try array.map { try editing($0, key, transform) } }
        return node
    }

    /// Правит синтетическую страницу: артист в шапке (nil — шапка без артиста) и колонка артиста у строк (index → артист).
    static func editedBrowse(_ data: Data, albumArtist: String?, trackArtists: [Int: String]) throws -> Data {
        var root = try JSONSerialization.jsonObject(with: data)
        root = editing(root, "musicResponsiveHeaderRenderer") { header in
            var header = header
            header["straplineTextOne"] = albumArtist.map { ["runs": [["text": $0]]] }
            return header
        }
        root = try editing(root, "musicShelfRenderer") { shelf in
            var shelf = shelf
            var items = try #require(shelf["contents"] as? [[String: Any]])
            for (index, artist) in trackArtists {
                var row = try #require(items[index]["musicResponsiveListItemRenderer"] as? [String: Any])
                var columns = try #require(row["flexColumns"] as? [[String: Any]])
                let run: [String: Any] = ["text": artist,
                                          "navigationEndpoint": ["browseEndpoint": ["browseId": "UC-\(artist)"]]]
                columns[1] = ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [run]]]]
                row["flexColumns"] = columns
                items[index] = ["musicResponsiveListItemRenderer": row]
            }
            shelf["contents"] = items
            return shelf
        }
        return try JSONSerialization.data(withJSONObject: root)
    }

    /// Сборник «Various Artists»: у строк свой артист — он и у кандидата, и в поиске правила 2.
    @Test func compilationTracksCarryTheirOwnArtist() async throws {
        let browse = try Self.editedBrowse(try Self.greyedOutBrowse(), albumArtist: "Various Artists",
                                           trackArtists: [0: "Portishead", 4: "Radiohead"])
        let letDown = try Fixture.data("songs-radiohead-let-down")
        let fitter = try Fixture.data("songs-radiohead-fitter-happier")
        let routes = RoutingTransport { path, body in
            if path == "/youtubei/v1/browse" { return browse }
            return switch body["query"] as? String {
            case "Radiohead Let Down": letDown
            case "Various Artists Fitter Happier": fitter
            default: nil
            }
        }
        let album = try await YouTubeSource(searcher: InnerTubeSearch(transport: routes.transport))
            .album(browseID: Self.okComputer)
        #expect(album.artist == "Various Artists")
        #expect(album.tracks[0].artist == "Portishead")
        #expect(album.tracks[0].candidate?.artist == "Portishead")
        #expect(album.tracks[1].artist == nil)
        #expect(album.tracks[1].candidate?.artist == "Various Artists")
        // Серый «Let Down» ищется по артисту трека: «Radiohead Let Down» → OKNOTOK, артист Radiohead.
        #expect(album.tracks[4].candidate?.providerID == "ZVgHPSyEIqk")
        #expect(album.tracks[4].candidate?.artist == "Radiohead")
        #expect(album.tracks[4].matchedBySearch)
        // Серый «Fitter Happier» без своего артиста: «Various Artists Fitter Happier» — артист не совпал → нет на YouTube.
        #expect(album.tracks[6].candidate == nil)
        #expect(Set(routes.requests) == ["browse:\(Self.okComputer)", "search:Radiohead Let Down",
                                         "search:Various Artists Fitter Happier"])
    }

    /// Артист альбома неизвестен: nil (а не ""), у кандидатов тоже; серые треки без артиста не ищутся —
    /// «нет на YouTube», альбом не падает.
    @Test func albumWithoutArtist() async throws {
        let browse = try Self.editedBrowse(try Self.greyedOutBrowse(), albumArtist: nil, trackArtists: [:])
        let routes = RoutingTransport { path, _ in path == "/youtubei/v1/browse" ? browse : nil }
        let album = try await YouTubeSource(searcher: InnerTubeSearch(transport: routes.transport))
            .album(browseID: Self.okComputer)
        #expect(album.artist == nil)
        #expect(album.ref.artist == nil)
        #expect(album.tracks[0].candidate?.artist == nil)
        #expect(album.tracks[4].candidate == nil && !album.tracks[4].matchedBySearch)
        #expect(album.tracks[6].candidate == nil)
        #expect(routes.requests == ["browse:\(Self.okComputer)"])
    }

    /// Сбой поиска — честная ошибка альбома, а не «нет на YouTube».
    @Test func failedTrackSearchFailsTheAlbum() async throws {
        let browse = try Self.greyedOutBrowse()
        let routes = RoutingTransport { path, _ in path == "/youtubei/v1/browse" ? browse : nil }
        let source = YouTubeSource(searcher: InnerTubeSearch(transport: routes.transport))
        await #expect(throws: SourceError.searchFailed("HTTP 404")) {
            try await source.album(browseID: Self.okComputer)
        }
    }
}
