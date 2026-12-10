import Foundation
import Synchronization
import Testing
import Core
@testable import Sourcing

/// Исполнители каталогов для подсказок правки трека: разбор YouTube Music, Яндекса и SoundCloud на фикстурах,
/// сбор по источникам параллельно с честными сбоями. В сеть не ходит.
/// yandex-search-artists и soundcloud-search-users — ответы собраны руками по форме API (живых запросов с этого Mac
/// к Яндексу нет), с краевыми строками: без имени, без id, не пользователь.
struct ArtistCatalogTests {
    // MARK: - Разбор

    @Test func youtubeArtistsKeepTheChannelAndPicture() async throws {
        let routes = RoutingTransport { _, _ in try? Fixture.data("artists-search-kino") }
        let artists = try await YouTubeSource(searcher: InnerTubeSearch(transport: routes.transport)).searchArtists("кино")
        let first = try #require(artists.first)
        #expect(first.provider == .youtube && first.browseID == first.id && first.id.hasPrefix("UC"))
        #expect(artists.allSatisfy { $0.provider == .youtube && !$0.name.isEmpty })
        #expect(routes.requests.first == "search:кино")
    }

    @Test func yandexArtistsParseIdNameAndCover() throws {
        let result = try #require(try Fixture.json("yandex-search-artists")["result"])
        let artists = try YandexSource.parseArtists(result)
        #expect(artists.map(\.name) == ["Кино", "Кино в цвете", "Кинолента"])
        #expect(artists.map(\.id) == ["2006", "41155", "77"])
        #expect(artists[0].pictureURL?.absoluteString
                == "https://avatars.yandex.net/get-music-content/2006/kino/400x400")
        #expect(artists[1].pictureURL == nil)
        #expect(artists[2].pictureURL?.absoluteString == "https://avatars.yandex.net/get-music-content/77/og/400x400")
        #expect(artists.allSatisfy { $0.provider == .yandex && $0.browseID == nil })
        #expect(throws: SourceAccessError.badResponse(.yandex, "поиск не разобрался")) {
            try YandexSource.parseArtists(["broken"])
        }
    }

    /// Запрос — без токена (как поиск треков), без cookie, `User-Agent: Plastinka`, type=artist.
    @Test func yandexArtistSearchGoesWithoutToken() async throws {
        let server = YandexAudioServer { url in
            url.path() == "/search" ? (try? Fixture.data("yandex-search-artists")).map { ($0, 200) } : nil
        }
        let source = YandexSource(token: { "y0_FIXTURE" }, transport: server.transport)
        let artists = try await source.searchArtists("  кино ")
        #expect(artists.count == 3)
        let request = try #require(server.requests.first)
        let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(items.first { $0.name == "type" }?.value == "artist")
        #expect(items.first { $0.name == "text" }?.value == "кино")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "Plastinka")
        #expect(request.httpShouldHandleCookies == false)
        #expect(try await source.searchArtists("   ").isEmpty)
    }

    @Test func soundcloudUsersParseNameAndAvatar() throws {
        let object = try JSONSerialization.jsonObject(with: SourceFixture.data("soundcloud-search-users.json"))
        let artists = try SoundCloudSource.parseUsers(object)
        #expect(artists.map(\.name) == ["Daft Punk", "daft punk fans"])
        #expect(artists.map(\.id) == ["1201", "1202"])
        #expect(artists[0].pictureURL?.absoluteString
                == "https://i1.sndcdn.com/avatars-000212547066-q3gomi-t500x500.jpg")
        #expect(artists[1].pictureURL == nil)
        #expect(artists.allSatisfy { $0.provider == .soundcloud && $0.browseID == nil })
    }

    @Test func soundcloudUserSearchUsesTheWebKey() async throws {
        let server = SoundCloudServer { request in
            let url = request.url!
            guard url.host() == "api-v2.soundcloud.com" else { return SoundCloudServer.web()(request) }
            guard FakeHTTP.query(url, "client_id") == SoundCloudServer.key else { return (Data(), 401) }
            return url.path() == "/search/users"
                ? (try? SourceFixture.data("soundcloud-search-users.json")).map { ($0, 200) } : nil
        }
        let source = SoundCloudSource(clientID: SoundCloudClientID(transport: server.transport,
                                                                   load: { SoundCloudServer.key }),
                                      transport: server.transport)
        let artists = try await source.searchArtists("daft punk")
        #expect(artists.map(\.name) == ["Daft Punk", "daft punk fans"])
        let request = try #require(server.requests.first { $0.url?.path() == "/search/users" })
        #expect(FakeHTTP.query(request.url!, "q") == "daft punk")
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "Plastinka")
        #expect(request.httpShouldHandleCookies == false)
    }

    // MARK: - Сбор по источникам

    static func artist(_ provider: Provider, _ id: String, _ name: String) -> CatalogArtist {
        CatalogArtist(provider: provider, id: id, name: name, pictureURL: nil)
    }

    @Test func catalogKeepsSourceOrderCapsAndDeduplicates() async {
        let many = (1...8).map { Self.artist(.yandex, "y\($0)", "Кино \($0)") }
        let catalog = ArtistCatalog {
            [ArtistCatalog.Source(provider: .youtube) { _ in
                [Self.artist(.youtube, "UC1", "Кино"), Self.artist(.youtube, "UC1", "Кино"),
                 Self.artist(.youtube, "UC2", "")]
             },
             ArtistCatalog.Source(provider: .yandex) { _ in many }]
        }
        let result = await catalog.search("кино")
        #expect(result.artists.map(\.id) == ["UC1", "y1", "y2", "y3", "y4", "y5"])
        #expect(result.asked == [.youtube, .yandex] && result.failed.isEmpty && !result.allFailed)
    }

    /// Один не ответил — остальные видны, он назван; не ответили все — `allFailed`; «нет сети» — отдельно.
    @Test func failuresAreHonest() async {
        let partial = ArtistCatalog {
            [ArtistCatalog.Source(provider: .youtube) { _ in throw SourceError.searchFailed("HTTP 429") },
             ArtistCatalog.Source(provider: .soundcloud) { _ in [Self.artist(.soundcloud, "1", "Daft Punk")] }]
        }
        let some = await partial.search("daft")
        #expect(some.artists.map(\.name) == ["Daft Punk"])
        #expect(some.failed == [.youtube] && !some.allFailed && !some.offline)

        let offline = ArtistCatalog {
            [ArtistCatalog.Source(provider: .youtube) { _ in throw URLError(.notConnectedToInternet) },
             ArtistCatalog.Source(provider: .yandex) { _ in throw URLError(.networkConnectionLost) }]
        }
        let none = await offline.search("daft")
        #expect(none.artists.isEmpty && none.allFailed && none.offline)

        let refused = ArtistCatalog {
            [ArtistCatalog.Source(provider: .youtube) { _ in throw URLError(.notConnectedToInternet) },
             ArtistCatalog.Source(provider: .yandex) { _ in throw SourceAccessError.signInRequired(.yandex) }]
        }
        let mixed = await refused.search("daft")
        #expect(mixed.allFailed && !mixed.offline)
    }

    /// Зависший источник не держит ответ дольше своего срока.
    @Test func hungSourceTimesOut() async {
        let catalog = ArtistCatalog(seconds: 0.2) {
            [ArtistCatalog.Source(provider: .youtube) { _ in
                try await Task.sleep(for: .seconds(30))
                return []
             },
             ArtistCatalog.Source(provider: .yandex) { _ in [Self.artist(.yandex, "2006", "Кино")] }]
        }
        let started = ContinuousClock.now
        let result = await catalog.search("кино")
        #expect(ContinuousClock.now - started < .seconds(5))
        #expect(result.failed == [.youtube] && result.artists.map(\.name) == ["Кино"])
    }

    /// Пустой запрос и ни одного включённого источника — никого не спрашиваем.
    @Test func nothingToAskAsksNobody() async {
        let asked = Mutex(0)
        let source = ArtistCatalog.Source(provider: .youtube) { _ in
            asked.withLock { $0 += 1 }
            return []
        }
        #expect(await ArtistCatalog { [source] }.search("   ") == .empty)
        #expect(await ArtistCatalog { [] }.search("кино") == .empty)
        #expect(asked.withLock { $0 } == 0)
    }
}
