import Foundation
import Synchronization
import Testing
import Core
@testable import Sourcing

/// SoundCloud как источник (план 30) на фикстурах: поиск, resolve в части HLS, отказы и обновление ключа. В сеть не ходит.
struct SoundCloudSourceTests {
    static let cdn = "playback.media-streaming.soundcloud.cloud"

    /// api-v2 и CDN: карточка — `track` (имя фикстуры), ключ — `accepted` (другие → 401).
    static func api(track: String = "soundcloud-track-hls.json", playlist: String = "soundcloud-aac160.m3u8",
                    accepted: @escaping @Sendable (String?) -> Bool = { $0 == SoundCloudServer.key })
        -> SoundCloudServer.Route {
        { request in
            let url = request.url!
            if url.host() == "api-v2.soundcloud.com" {
                guard accepted(FakeHTTP.query(url, "client_id")) else { return (Data(), 401) }
                switch url.path() {
                case "/search/tracks": return (try? SourceFixture.data("soundcloud-search.json")).map { ($0, 200) }
                case let path where path.hasPrefix("/tracks/"): return (try? SourceFixture.data(track)).map { ($0, 200) }
                case let path where path.hasPrefix("/media/"):
                    return (try? SourceFixture.data("soundcloud-stream-url.json")).map { ($0, 200) }
                default: return nil
                }
            }
            if url.host() == cdn, url.lastPathComponent == "playlist.m3u8" {
                return (try? SourceFixture.data(playlist)).map { ($0, 200) }
            }
            return SoundCloudServer.web()(request)
        }
    }

    func source(_ server: SoundCloudServer, saved: String? = SoundCloudServer.key) -> SoundCloudSource {
        SoundCloudSource(clientID: SoundCloudClientID(transport: server.transport, load: { saved }),
                         transport: server.transport)
    }

    // MARK: - Поиск

    @Test func searchKeepsFullTracksOnly() async throws {
        let server = SoundCloudServer(Self.api())
        let offers = try await source(server).searchOffers("daft punk one more time")
        // SNIP (официальный 30 с), BLOCK и отрывок по длительности — без строк.
        #expect(offers.map { $0.candidate.providerID.prefix { $0 != "/" } }
                == ["199428706", "2158904142", "1774337781", "1998011051"])
        #expect(offers.allSatisfy { $0.provider == .soundcloud })
        #expect(offers.allSatisfy { $0.saveQuality == SourceQuality(codec: .aac, kbps: 160) })
        #expect(offers.allSatisfy { $0.streamQuality == SourceQuality(codec: .aac, kbps: 160) })
        let request = try #require(server.requests.first { $0.url?.path() == "/search/tracks" })
        #expect(FakeHTTP.query(request.url!, "q") == "daft punk one more time")
        #expect(FakeHTTP.query(request.url!, "client_id") == SoundCloudServer.key)
        #expect(request.httpShouldHandleCookies == false)
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "Plastinka")
    }

    @Test func searchSplitsArtistTitleAndUsesPublisherArtist() async throws {
        let offers = try await source(SoundCloudServer(Self.api())).searchOffers("one more time")
        let remix = try #require(offers.first { $0.candidate.providerID.hasPrefix("1774337781") })
        #expect(remix.candidate.artist == "Daft Punk")                                   // «Daft Punk - …» в названии
        #expect(remix.candidate.title == "One More Time (Maesic & FromParis Remix)")
        #expect(remix.uploader == "Maesic")
        let edit = try #require(offers.first { $0.candidate.providerID.hasPrefix("2158904142") })
        #expect(edit.candidate.artist == "HOUZ")                                         // исполнитель лейбла
        #expect(edit.candidate.title == "Daft Punk - One More Time (Valmer Edit) [HZRX]")
        let camo = try #require(offers.first { $0.candidate.providerID.hasPrefix("1998011051") })
        #expect(camo.candidate.artist == "camoufly, Daft Punk")
        #expect(camo.candidate.durationSeconds == 196)                                    // full_duration 195 709 мс
    }

    @Test func uploaderIsArtistWhenNothingElse() async throws {
        let offers = try await source(SoundCloudServer(Self.api())).searchOffers("one more time")
        let fan = try #require(offers.first)
        #expect(fan.candidate.title == "One More Time")
        #expect(fan.candidate.artist == "Daft Punk")                                     // загрузчик
        #expect(fan.candidate.providerID == "199428706/daft-punk-id/daft-punk-one-more-time")
        #expect(fan.candidate.id == "soundcloud:199428706/daft-punk-id/daft-punk-one-more-time")
        #expect(fan.candidate.durationSeconds == 323)                                     // full_duration 322 616 мс
        #expect(fan.candidate.album == nil)
    }

    @Test func artworkIsLargestRowSize() async throws {
        let offers = try await source(SoundCloudServer(Self.api())).searchOffers("one more time")
        let edit = try #require(offers.first { $0.candidate.providerID.hasPrefix("2158904142") })
        #expect(edit.candidate.thumbnailURL?.absoluteString.hasSuffix("-t500x500.jpg") == true)
        // Без обложки — аватар загрузчика тем же размером.
        let fan = try #require(offers.first)
        #expect(fan.candidate.thumbnailURL?.absoluteString
                == "https://i1.sndcdn.com/avatars-000139637419-zpe8sj-t500x500.jpg")
    }

    // MARK: - Файл

    @Test func resolveReturnsHLSPartsAndFullDuration() async throws {
        let server = SoundCloudServer(Self.api())
        let stream = try await source(server).resolve(providerID: "199428706/daft-punk-id/daft-punk-one-more-time")
        #expect(stream.source == SourceInfo(codec: .aac, container: .mp4, kbps: 160, lossless: false, sampleRate: 0))
        #expect(stream.formatID == "aac_160k")
        #expect(stream.fileExtension == "m4a")
        #expect(stream.contentLength == nil)
        #expect(stream.durationSeconds == 322.616)                                        // full_duration — для сверки
        #expect(stream.url.lastPathComponent == "playlist.m3u8")
        let parts = try #require(stream.parts)
        #expect(parts.count == 34)
        #expect(parts.first?.lastPathComponent == "init.mp4")
        #expect(parts.allSatisfy { $0.host() == Self.cdn })
        // Карточка — по числу до «/»; ссылка варианта — с ключом и track_authorization; CDN — без ключа.
        #expect(server.urls.contains { $0.path() == "/tracks/199428706" })
        let link = try #require(server.urls.first { $0.path().hasPrefix("/media/") })
        #expect(FakeHTTP.query(link, "track_authorization") == "FIXTURE.track-authorization.jwt")
        #expect(FakeHTTP.query(link, "client_id") == SoundCloudServer.key)
        #expect(server.urls.filter { $0.host() == Self.cdn }.allSatisfy { FakeHTTP.query($0, "client_id") == nil })
    }

    @Test func resolveProgressiveHasNoParts() async throws {
        let server = SoundCloudServer(Self.api(track: "soundcloud-track-progressive.json"))
        let stream = try await source(server).resolve(providerID: "199428706")
        #expect(stream.parts == nil)
        #expect(stream.source == SourceInfo(codec: .mp3, container: .mp3, kbps: 128, lossless: false, sampleRate: 0))
        #expect(stream.fileExtension == "mp3")
        #expect(!server.urls.contains { $0.host() == Self.cdn })                         // плейлист не нужен
    }

    @Test func snipIsSubscriptionRequired() async throws {
        let server = SoundCloudServer(Self.api(track: "soundcloud-track-snip.json"))
        await #expect(throws: SourceAccessError.subscriptionRequired(.soundcloud)) {
            try await source(server).resolve(providerID: "2366118086")
        }
        #expect(!server.urls.contains { $0.path().hasPrefix("/media/") })                // отрывок даже не запрошен
        #expect(SourceAccessError.subscriptionRequired(.soundcloud).messageRU
                == "SoundCloud отдаёт только 30-секундный отрывок (целиком — по подписке Go+) — отрывок не сохраняю")
    }

    @Test func blockIsRegionBlocked() async throws {
        let server = SoundCloudServer(Self.api(track: "soundcloud-track-block.json"))
        await #expect(throws: SourceAccessError.regionBlocked(.soundcloud)) {
            try await source(server).resolve(providerID: "199428706")
        }
        #expect(SourceAccessError.regionBlocked(.soundcloud).messageRU == "SoundCloud закрыл этот трек для твоей страны")
    }

    @Test func encryptedOnlyIsNoUsableAudio() async throws {
        let server = SoundCloudServer(Self.api(track: "soundcloud-track-encrypted.json"))
        await #expect(throws: SourceAccessError.noUsableAudio(.soundcloud)) {
            try await source(server).resolve(providerID: "199428706")
        }
        #expect(!server.urls.contains { $0.path().hasPrefix("/media/") })
    }

    @Test func encryptedPlaylistIsRefusedBeforeDownload() async throws {
        let server = SoundCloudServer(Self.api(playlist: "soundcloud-encrypted.m3u8"))
        await #expect(throws: SourceAccessError.noUsableAudio(.soundcloud)) {
            try await source(server).resolve(providerID: "199428706")
        }
    }

    @Test func shortPlaylistIsRefusedBeforeDownload() async throws {
        let short = "#EXTM3U\n#EXT-X-MAP:URI=\"init.mp4\"\n#EXTINF:10.0,\ndata000.m4s\n#EXTINF:10.0,\ndata001.m4s\n#EXTINF:10.0,\ndata002.m4s\n#EXT-X-ENDLIST\n"
        let server = SoundCloudServer { request in
            if request.url?.lastPathComponent == "playlist.m3u8" { return (Data(short.utf8), 200) }
            return Self.api()(request)
        }
        await #expect(throws: SourceAccessError.subscriptionRequired(.soundcloud)) {
            try await source(server).resolve(providerID: "199428706")
        }
    }

    @Test func staleKeyIsRefreshedOnceAndRetried() async throws {
        let server = SoundCloudServer(Self.api())
        let source = source(server, saved: "STALEkey000000000000000000000004")
        let offers = try await source.searchOffers("one more time")
        #expect(!offers.isEmpty)
        let searches = server.urls.filter { $0.path() == "/search/tracks" }.map { FakeHTTP.query($0, "client_id") }
        #expect(searches == ["STALEkey000000000000000000000004", SoundCloudServer.key])
        #expect(server.count(host: "soundcloud.com") == 1)
        // Дальше — новым ключом, без страницы.
        _ = try await source.resolve(providerID: "199428706")
        #expect(server.count(host: "soundcloud.com") == 1)
    }

    @Test func secondRefusalIsRejected() async throws {
        let server = SoundCloudServer(Self.api(accepted: { _ in false }))
        await #expect(throws: SourceAccessError.rejected(.soundcloud, "доступ запрещён — ключ веб-клиента не подошёл")) {
            try await source(server).searchOffers("one more time")
        }
        #expect(server.urls.filter { $0.path() == "/search/tracks" }.count == 2)
    }

    @Test func badIDIsGone() async throws {
        let server = SoundCloudServer(Self.api())
        await #expect(throws: SourceAccessError.gone(.soundcloud)) { try await source(server).resolve(providerID: "abc") }
        #expect(server.urls.isEmpty)                                                       // ни карточки, ни ссылки
    }

    @Test func networkErrorCarriesNoLink() async throws {
        let source = SoundCloudSource(clientID: SoundCloudClientID(load: { SoundCloudServer.key }), transport: { request in
            throw URLError(.timedOut, userInfo: [NSURLErrorFailingURLErrorKey: request.url!])
        })
        do {
            _ = try await source.searchOffers("x")
            Issue.record("ожидали ошибку")
        } catch let error as URLError {
            #expect(error.code == .timedOut)
            #expect(error.failingURL == nil)
        }
    }

    // MARK: - Поток

    @Test func playableStreamIsPlaylistURL() async throws {
        let server = SoundCloudServer(Self.api())
        let stream = try await source(server).playableStream(providerID: "199428706/daft-punk-id/daft-punk-one-more-time")
        #expect(stream.url.host() == Self.cdn)
        #expect(stream.url.lastPathComponent == "playlist.m3u8")
        #expect(stream.durationSeconds == 322.616)
        #expect(stream.bytes == nil)
    }
}
