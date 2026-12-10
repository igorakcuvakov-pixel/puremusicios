import Foundation
import Testing
@testable import Sourcing
import Core

/// Страница исполнителя YouTube Music: канал (browse UC…), «Ещё» у альбомов и синглов (browse MPAD… с params),
/// поиск исполнителя по имени, «Все треки» без дублей.
/// Фикстуры — живые ответы 2026-12-06 (WEB_REMIX, hl=ru), урезанные tools/trim_artist.py: служебные ключи прочь,
/// шапка, params и карусели целиком.
struct ArtistTests {
    static let radiohead = "UCr_iyUANcn9OX_yy9piYoLw"
    static let kino = "UCL9NQ06h7I0CRUcGxPWMtkQ"
    static let discography = "MPADUCr_iyUANcn9OX_yy9piYoLw"
    static let albumsParams = "ggMIegYIARoCAQI%3D"
    static let singlesParams = "ggMIegYIAhoCAQI%3D"

    // MARK: - Разбор страницы

    @Test func parsesTheArtistHeaderTopTracksAndCarousels() throws {
        let parsed = try InnerTubeSearch.parseArtist(try Fixture.data("artist-radiohead"), browseID: Self.radiohead)
        let page = parsed.page
        #expect(page.browseID == Self.radiohead)
        #expect(page.name == "Radiohead")
        #expect(page.audience == "207\u{00A0}млн слушателей в месяц")   // неразрывный пробел — как в ответе
        #expect(page.photoURL?.absoluteString.hasPrefix("https://lh3.googleusercontent.com/G-Vsaq4pw6Bl5Ny4p") == true)

        #expect(page.topTracks.map(\.title) == ["Creep", "No Surprises", "Let Down", "Karma Police",
                                                "Fake Plastic Trees"])
        #expect(page.topTracks[0] == Candidate(
            provider: .youtube, providerID: "zFYEYRcjK2g", title: "Creep", artist: "Radiohead", album: "Pablo Honey",
            durationSeconds: nil,
            thumbnailURL: URL(string: "https://yt3.googleusercontent.com/_y-a_KSdeH1-sgxOUFspsHD-LPh-7hWcWcy8hSjC1td5rIiVRQWDK6ar_IRPhhogDXhtNaoV6p1rkPkG=w544-h544-l90-rj"),
            albumBrowseID: "MPREb_DciERiuADkS", artists: [ArtistCredit(name: "Radiohead", browseID: "UCr_iyUANcn9OX_yy9piYoLw")]))
        #expect(page.topTracks[2].album == "OK Computer OKNOTOK 1997 2017")

        // Карусели — только первые 10; полные списки — по «Ещё».
        #expect(page.albums.count == 10)
        #expect(page.albums[0] == AlbumRef(
            browseID: "MPREb_E7NpKw54NIT", title: "KID A MNESIA", artist: "Radiohead", year: 2021, kind: .album,
            thumbnailURL: URL(string: "https://yt3.googleusercontent.com/xKX7vViVFA060KCM-JtJSpGBI3o-pt45fL1Nrl1WaOr0GVfdlcEeDyyAKnHF3-Urh0T36n0bx50_Woc=w544-h544-l90-rj")))
        #expect(page.albums.last?.title == "OK Computer")
        #expect(page.singles.count == 10)
        #expect(page.singles[0].title == "Follow Me Around")
        #expect(page.singles[0].kind == .single && page.singles[0].year == 2021)
        #expect(page.singles.allSatisfy { $0.artist == "Radiohead" })
        #expect(parsed.albumsMore == ArtistMore(browseID: Self.discography, params: Self.albumsParams))
        #expect(parsed.singlesMore == ArtistMore(browseID: Self.discography, params: Self.singlesParams))
    }

    /// У «Кино» синглов четыре — кнопки «Ещё» нет, список полный уже в карусели.
    @Test func carouselWithoutMoreIsComplete() throws {
        let parsed = try InnerTubeSearch.parseArtist(try Fixture.data("artist-kino"), browseID: Self.kino)
        #expect(parsed.page.name == "Кино")
        #expect(parsed.page.audience == "17,9\u{00A0}млн слушателей в месяц")
        #expect(parsed.page.topTracks.count == 5)
        #expect(parsed.page.albums.count == 10)
        #expect(parsed.page.albums.first?.title == "МОЛНИИ ИНДРЫ")
        #expect(parsed.page.singles.map(\.title) == ["Дождь для нас (feat. TÆT)", "ДОЖДЬ ДЛЯ НАС (2025)",
                                                    "Любовь к оружию (feat. Женя Фёдоров)", "Атаман"])
        #expect(parsed.albumsMore == ArtistMore(browseID: "MPADUCL9NQ06h7I0CRUcGxPWMtkQ", params: Self.albumsParams))
        #expect(parsed.singlesMore == nil)
        // «Видео», «Живые выступления», «Похожие исполнители» — не релизы.
        let all = parsed.page.albums + parsed.page.singles
        #expect(all.allSatisfy { $0.browseID.hasPrefix("MPRE") })
    }

    @Test func parsesTheDiscographyPages() throws {
        let albums = try InnerTubeSearch.parseDiscography(try Fixture.data("artist-radiohead-albums"), artist: "Radiohead")
        #expect(albums.count == 15)
        #expect(albums.allSatisfy { $0.kind == .album && $0.artist == "Radiohead" })
        #expect(albums.last?.title == "Com Lag: 2+2=5" && albums.last?.year == 2004)
        #expect(albums.contains { $0.title == "Pablo Honey" && $0.year == 1993 })

        let singles = try InnerTubeSearch.parseDiscography(try Fixture.data("artist-radiohead-singles"), artist: "Radiohead")
        #expect(singles.count == 29)
        #expect(singles.first { $0.title == "Drill EP" }?.kind == .ep)
        #expect(singles.filter { $0.kind == .single }.count == 28)
    }

    @Test func discographyRequestCarriesBrowseIDAndParams() throws {
        let date = Date(timeIntervalSince1970: 1_796_493_731)
        let request = InnerTubeSearch.discographyRequest(ArtistMore(browseID: Self.discography, params: Self.albumsParams),
                                                         date: date)
        #expect(request.url?.absoluteString == "https://music.youtube.com/youtubei/v1/browse?prettyPrint=false")
        let body = Fixture.body(request)
        #expect(body["browseId"] as? String == Self.discography)
        #expect(body["params"] as? String == Self.albumsParams)
    }

    // MARK: - Полная страница

    @Test func artistPageFollowsMoreForAlbumsAndSingles() async throws {
        let (main, albums, singles) = (try Fixture.data("artist-radiohead"), try Fixture.data("artist-radiohead-albums"),
                                       try Fixture.data("artist-radiohead-singles"))
        let routes = RoutingTransport { path, body in
            guard path == "/youtubei/v1/browse" else { return nil }
            switch (body["browseId"] as? String, body["params"] as? String) {
            case (Self.radiohead, nil): return main
            case (Self.discography, Self.albumsParams): return albums
            case (Self.discography, Self.singlesParams): return singles
            default: return nil
            }
        }
        let page = try await YouTubeSource(searcher: InnerTubeSearch(transport: routes.transport))
            .artist(browseID: Self.radiohead)
        #expect(page.albums.count == 15)
        #expect(page.singles.count == 29)
        #expect(page.topTracks.count == 5)
        #expect(Set(routes.requests) == ["browse:\(Self.radiohead)", "browse:\(Self.discography)"])
        #expect(routes.requests.count == 3)
    }

    @Test func noMoreButtonMeansNoExtraRequest() async throws {
        let (main, albums) = (try Fixture.data("artist-kino"), try Fixture.data("artist-radiohead-albums"))
        let routes = RoutingTransport { path, body in
            (body["browseId"] as? String) == Self.kino ? main : albums
        }
        let page = try await YouTubeSource(searcher: InnerTubeSearch(transport: routes.transport))
            .artist(browseID: Self.kino)
        #expect(page.singles.count == 4)
        #expect(routes.requests.count == 2)   // канал + «Ещё» у альбомов
    }

    /// «Ещё» не ответил — честная ошибка всей страницы, а не урезанная дискография.
    @Test func failedMoreFailsThePage() async throws {
        let main = try Fixture.data("artist-radiohead")
        let routes = RoutingTransport { _, body in (body["browseId"] as? String) == Self.radiohead ? main : nil }
        await #expect(throws: SourceError.searchFailed("HTTP 404")) {
            try await YouTubeSource(searcher: InnerTubeSearch(transport: routes.transport)).artist(browseID: Self.radiohead)
        }
    }

    // MARK: - Поиск исполнителя по имени

    @Test func parsesArtistSearchRows() throws {
        let artists = try InnerTubeSearch.parseArtists(try Fixture.data("artists-search-radiohead"))
        #expect(artists.map(\.name) == ["Radiohead", "Thom Yorke", "Ed O'Brien", "Билли Эйлиш"])
        #expect(artists[0].browseID == Self.radiohead)
        #expect(artists[0].thumbnailURL?.absoluteString.contains("=w544-h544") == true)
    }

    @Test func artistsRequestUsesTheArtistsFilter() {
        let request = InnerTubeSearch.artistsRequest(query: "кино", date: Date(timeIntervalSince1970: 1_796_493_731))
        let body = Fixture.body(request)
        #expect(body["query"] as? String == "кино")
        #expect(body["params"] as? String == "EgWKAQIgAWoKEAMQBBAJEAoQBQ%3D%3D")
    }

    /// Имя совпадает после нормализации; «A, B» — ищется и по первому имени; похожие имена («узор от кино») не берём.
    @Test func findsTheArtistByNormalizedName() async throws {
        let (radiohead, kino) = (try Fixture.data("artists-search-radiohead"), try Fixture.data("artists-search-kino"))
        let routes = RoutingTransport { _, body in
            (body["query"] as? String)?.lowercased().contains("кино") == true ? kino : radiohead
        }
        let source = YouTubeSource(searcher: InnerTubeSearch(transport: routes.transport))
        #expect(try await source.findArtist(name: "radiohead")?.browseID == Self.radiohead)
        #expect(try await source.findArtist(name: "КИНО")?.browseID == Self.kino)
        #expect(try await source.findArtist(name: "Radiohead & Thom Yorke")?.browseID == Self.radiohead)
        #expect(try await source.findArtist(name: "Portishead") == nil)
        #expect(routes.requests.first == "search:radiohead")
    }

    // MARK: - Альбом знает канал исполнителя

    @Test func albumPageCarriesTheArtistChannel() throws {
        let album = try InnerTubeSearch.parseAlbum(try Fixture.data("album-browse-okcomputer"), browseID: "MPREb_yXhSI4FCUo6")
        #expect(album.artistBrowseID == Self.radiohead)
    }

    // MARK: - «Все треки»

    static func release(_ id: String, _ title: String, _ kind: AlbumKind, _ year: Int?,
                        _ tracks: [(String, String?)]) -> AlbumDetails {
        let ref = AlbumRef(browseID: id, title: title, artist: "Radiohead", year: year, kind: kind, thumbnailURL: nil)
        return AlbumDetails(ref: ref, artist: "Radiohead", year: year, trackCount: tracks.count, totalSeconds: nil,
                            coverURL: nil, tracks: tracks.enumerated().map { index, track in
                                AlbumTrack(number: index + 1, title: track.0, durationSeconds: 200,
                                           candidate: track.1.map {
                                               Candidate(provider: .youtube, providerID: $0, title: track.0,
                                                         artist: "Radiohead", album: title, durationSeconds: 200,
                                                         thumbnailURL: nil, albumBrowseID: id)
                                           },
                                           matchedBySearch: false)
                            })
    }

    /// Альбомы от старых к новым, потом EP и синглы; одинаковое нормализованное название — первая (альбомная)
    /// версия, но играбельная важнее серой.
    @Test func allTracksMergeReleasesWithoutDuplicates() {
        let mnesia = Self.release("MNESIA", "KID A MNESIA", .album, 2021,
                                  [("Everything in Its Right Place", "v-m1"), ("If You Say the Word", "v-m2")])
        let kidA = Self.release("KIDA", "Kid A", .album, 2000,
                                [("Everything In Its Right Place", "v-k1"), ("Kid A", nil), ("The National Anthem", "v-k3")])
        let single = Self.release("SAYWORD", "If You Say the Word", .single, 2021, [("If You Say the Word", "v-s1")])
        let kidASingle = Self.release("KIDAS", "Kid A (Remastered)", .single, 2000,
                                      [("Kid A - Remastered 2009", "v-s2"), ("Treefingers", "v-s3")])
        let ep = Self.release("EP", "Drill EP", .ep, 1992, [("Prove Yourself", "v-e1"), ("The National Anthem", "v-e2")])

        let merged = ArtistDiscography.tracks(of: [mnesia, single, kidA, ep, kidASingle])
        #expect(merged.map(\.track.title) == ["Everything In Its Right Place", "Kid A - Remastered 2009",
                                              "The National Anthem", "If You Say the Word", "Prove Yourself",
                                              "Treefingers"])
        #expect(merged.map(\.release.browseID) == ["KIDA", "KIDAS", "KIDA", "MNESIA", "EP", "KIDAS"])
        // Серый «Kid A» с альбома заменён играбельным «Kid A - Remastered 2009» с сингла; номер и название — его.
        #expect(merged[1].track.candidate?.providerID == "v-s2")
        #expect(Set(merged.map(\.id)).count == merged.count)
    }

    @Test func releaseOrderPutsAlbumsFirstOldestFirst() {
        let refs = [AlbumRef(browseID: "s", title: "S", artist: nil, year: 2021, kind: .single, thumbnailURL: nil),
                    AlbumRef(browseID: "a2", title: "A2", artist: nil, year: 2016, kind: .album, thumbnailURL: nil),
                    AlbumRef(browseID: "e", title: "E", artist: nil, year: 1992, kind: .ep, thumbnailURL: nil),
                    AlbumRef(browseID: "a1", title: "A1", artist: nil, year: 1993, kind: .album, thumbnailURL: nil),
                    AlbumRef(browseID: "a0", title: "A0", artist: nil, year: nil, kind: .album, thumbnailURL: nil)]
        #expect(ArtistDiscography.order(refs).map(\.browseID) == ["a1", "a2", "a0", "e", "s"])
    }

    @Test func sameArtistIgnoresCaseYoAndFeaturing() {
        #expect(TitleMatching.sameArtist("Кино", "КИНО"))
        #expect(TitleMatching.sameArtist("Radiohead", "Radiohead & Thom Yorke"))
        #expect(TitleMatching.sameArtist("Ёлка", "Елка"))
        #expect(!TitleMatching.sameArtist("Radiohead", "Portishead"))
        #expect(!TitleMatching.sameArtist(nil, "Radiohead"))
        #expect(TitleMatching.normalized("Airbag (Remastered 2009)") == "airbag")
    }

    // MARK: - Популярность

    /// Счётчик строки YouTube Music — с тем же округлением, что в ответе; без слова «прослушиваний» / «plays» — не он.
    @Test func parsesPlayCounts() {
        #expect(InnerTubeSearch.parsePlays("2,4\u{00A0}млрд прослушиваний") == 2_400_000_000)
        #expect(InnerTubeSearch.parsePlays("648\u{00A0}млн прослушиваний") == 648_000_000)
        #expect(InnerTubeSearch.parsePlays("9,7\u{00A0}млн прослушиваний") == 9_700_000)
        #expect(InnerTubeSearch.parsePlays("8,2\u{00A0}тыс. прослушиваний") == 8_200)
        #expect(InnerTubeSearch.parsePlays("364 тыс. прослушиваний") == 364_000)
        #expect(InnerTubeSearch.parsePlays("955\u{00A0}прослушиваний") == 955)
        #expect(InnerTubeSearch.parsePlays("1 прослушивание") == 1)
        #expect(InnerTubeSearch.parsePlays("1,6\u{00A0}млрд просмотров") == 1_600_000_000)
        #expect(InnerTubeSearch.parsePlays("2.4B plays") == 2_400_000_000)
        #expect(InnerTubeSearch.parsePlays("955 views") == 955)
        for other in ["Radiohead", "OK Computer", "1997", "3:45", "2,4 млрд", "207 млн слушателей в месяц", ""] {
            #expect(InnerTubeSearch.parsePlays(other) == nil)
        }
    }

    /// «Популярное» канала несёт прослушивания (колонка 3); треклист альбома — тоже (колонка 3, артист пуст).
    @Test func topTracksAndAlbumRowsCarryPlays() throws {
        let page = try InnerTubeSearch.parseArtist(try Fixture.data("artist-radiohead"), browseID: Self.radiohead).page
        #expect(page.topTracks.map { page.topPlays[$0.id] } == [2_400_000_000, 648_000_000, 234_000_000, 264_000_000,
                                                                  164_000_000])
        let kino = try InnerTubeSearch.parseArtist(try Fixture.data("artist-kino"), browseID: Self.kino).page
        #expect(kino.topTracks.compactMap { kino.topPlays[$0.id] }.count == 5)
        #expect(kino.topPlays[kino.topTracks[0].id] == 150_000_000)

        let album = try InnerTubeSearch.parseAlbum(try Fixture.data("album-browse-okcomputer"), browseID: "MPREb_ok")
        #expect(album.tracks.map(\.plays) == [20_000_000, 101_000_000, 17_000_000, 119_000_000, 234_000_000,
                                              264_000_000, 6_000_000, 8_000_000, 12_000_000, 648_000_000, 18_000_000,
                                              9_700_000])
        #expect(album.tracks.allSatisfy { $0.artist == nil })   // счётчик — не артист
    }

    /// Живые ответы целиком: OK Computer по прослушиваниям; строки «Популярного» узнаны по названию (у «No Surprises»
    /// там другое видео) и получили своё место.
    @Test func allTracksOfTheFixtureSortByPlays() throws {
        let page = try InnerTubeSearch.parseArtist(try Fixture.data("artist-radiohead"), browseID: Self.radiohead).page
        let album = try InnerTubeSearch.parseAlbum(try Fixture.data("album-browse-okcomputer"), browseID: "MPREb_ok")
        let sorted = ArtistDiscography.byPopularity(ArtistDiscography.tracks(of: [album]), top: page.topTracks,
                                                    topPlays: page.topPlays)
        #expect(sorted.map(\.track.title) == ["No Surprises", "Karma Police", "Let Down", "Exit Music (For A Film)",
                                              "Paranoid Android", "Airbag", "Lucky", "Subterranean Homesick Alien",
                                              "Climbing Up the Walls", "The Tourist", "Electioneering",
                                              "Fitter Happier"])
        #expect(sorted.prefix(3).map(\.topRank) == [2, 4, 3])
        #expect(sorted.dropFirst(3).allSatisfy { $0.topRank == nil })
    }

    static func release(_ id: String, _ kind: AlbumKind, _ year: Int?, _ songs: [(String, String?, Int?)]) -> AlbumDetails {
        var details = release(id, "Релиз \(id)", kind, year, songs.map { ($0.0, $0.1) })
        for index in details.tracks.indices { details.tracks[index].plays = songs[index].2 }
        return details
    }

    /// Счётчик вперёд (больше — выше; равные — по месту в «Популярном»), потом только место в «Популярном», в конце
    /// песни без сигнала — от новых релизов к старым, внутри релиза по треклисту.
    @Test func popularityOrderWithMixedSignals() {
        let old = Self.release("OLD", .album, 1995, [("Тихая", "v-1", nil), ("Хит", "v-2", 50_000_000),
                                                     ("Средняя", "v-3", 2_000_000), ("Ровня", "v-4", 2_000_000)])
        let fresh = Self.release("NEW", .album, 2024, [("Новая 1", "v-5", nil), ("Новая 2", "v-6", nil)])
        let undated = Self.release("ND", .single, nil, [("Без года", "v-7", nil)])
        let top = [Candidate(provider: .youtube, providerID: "v-other", title: "Новая 2", artist: "Radiohead",
                             album: nil, durationSeconds: nil, thumbnailURL: nil),
                   Candidate(provider: .youtube, providerID: "v-4", title: "Ровня", artist: "Radiohead", album: nil,
                             durationSeconds: nil, thumbnailURL: nil)]
        let sorted = ArtistDiscography.byPopularity(ArtistDiscography.tracks(of: [undated, fresh, old]), top: top)
        #expect(sorted.map(\.track.title) == ["Хит", "Ровня", "Средняя", "Новая 2", "Новая 1", "Тихая", "Без года"])
        #expect(sorted.map(\.topRank) == [nil, 2, nil, 1, nil, nil, nil])
        #expect(sorted.map(\.isRanked) == [true, true, true, true, false, false, false])
    }

    /// Одна песня на альбоме, сингле и делюксе — одна строка (альбомная версия), счётчик — лучший из всех версий;
    /// счётчик «Популярного» тоже в счёт, если он больше.
    @Test func versionsMergeIntoOneSongWithTheBestPlays() {
        let album = Self.release("ALB", .album, 2000, [("Песня", "v-a", 1_000_000), ("Другая", "v-b", 5_000_000)])
        let deluxe = Self.release("DLX", .album, 2020, [("Песня (Remastered 2020)", "v-d", 30_000_000)])
        let single = Self.release("SGL", .single, 2000, [("Песня", "v-s", nil), ("Другая - Remastered", "v-x", nil)])
        let merged = ArtistDiscography.tracks(of: [single, deluxe, album])
        #expect(merged.map(\.track.title) == ["Песня", "Другая"])
        #expect(merged.map(\.release.browseID) == ["ALB", "ALB"])
        #expect(merged.map(\.plays) == [30_000_000, 5_000_000])
        #expect(merged.map(\.key) == ["песня", "другая"])

        let top = [Candidate(provider: .youtube, providerID: "v-b", title: "Другая", artist: nil, album: nil,
                             durationSeconds: nil, thumbnailURL: nil)]
        let sorted = ArtistDiscography.byPopularity(merged, top: top, topPlays: [top[0].id: 90_000_000])
        #expect(sorted.map(\.track.title) == ["Другая", "Песня"])
        #expect(sorted.map(\.plays) == [90_000_000, 30_000_000])
        // Пустая история «Популярного» — порядок по счётчику как есть.
        #expect(ArtistDiscography.byPopularity(merged).map(\.track.title) == ["Песня", "Другая"])
    }

    /// Кнопка «Радио» шапки (ytmusicapi `radioId`): плейлист-волна исполнителя (план 14). В урезанных фикстурах её
    /// нет — шапка дополняется кнопкой той же формы, что у веб-клиента. Без кнопки — nil.
    @Test func artistHeaderCarriesTheRadioPlaylist() throws {
        #expect(try InnerTubeSearch.parseArtist(try Fixture.data("artist-kino"), browseID: Self.kino).page
                    .radioPlaylistID == nil)
        var root = try Fixture.json("artist-kino")
        var wrapper = try #require(root["header"] as? [String: Any])
        var header = try #require(wrapper["musicImmersiveHeaderRenderer"] as? [String: Any])
        header["startRadioButton"] = ["buttonRenderer": ["navigationEndpoint": ["watchPlaylistEndpoint":
            ["playlistId": "RDEMkinoRadio", "params": "wAEB"]]]]
        wrapper["musicImmersiveHeaderRenderer"] = header
        root["header"] = wrapper
        let parsed = try InnerTubeSearch.parseArtist(try JSONSerialization.data(withJSONObject: root),
                                                     browseID: Self.kino)
        #expect(parsed.page.radioPlaylistID == "RDEMkinoRadio")
    }
}
