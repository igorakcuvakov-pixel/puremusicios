import Foundation
import Synchronization
import Testing
import Core
@testable import Sourcing

/// Подделка api.music.yandex.net: "GET /users/1001/likes/tracks" → фикстура, прочее — 404; журнал запросов.
final class YandexFakeServer: Sendable {
    let routes: [String: String]
    private let log = Mutex<[URLRequest]>([])

    init(_ routes: [String: String] = YandexFakeServer.library) {
        self.routes = routes
    }

    static let library: [String: String] = [
        "GET /account/status": "yandex-account",
        "GET /users/1001/likes/tracks": "yandex-likes-tracks",
        "GET /users/1001/dislikes/tracks": "yandex-dislikes-tracks",
        "POST /tracks": "yandex-tracks",
        "GET /users/1001/playlists/list": "yandex-playlists-list",
        "GET /users/1001/likes/playlists": "yandex-likes-playlists",
        "GET /users/1001/playlists/1003": "yandex-playlist-1001-1003",
        "GET /users/2002/playlists/1010": "yandex-playlist-2002-1010",
        "GET /users/1001/likes/albums": "yandex-likes-albums",
        "GET /users/1001/likes/artists": "yandex-likes-artists",
    ]

    var requests: [URLRequest] { log.withLock { $0 } }

    var transport: HTTPTransport {
        { [self] request in
            log.withLock { $0.append(request) }
            let key = "\(request.httpMethod ?? "GET") \(request.url?.path() ?? "")"
            guard let name = routes[key] else { return (Data(), Fixture.response(request, 404)) }
            return (try Fixture.data(name), Fixture.response(request, 200))
        }
    }
}

/// Вход (implicit flow) и чтение API Яндекс Музыки на фикстурах (план 09). В Яндекс тесты не ходят.
struct YandexAPITests {
    @Test func redirectGivesTheTokenOnlyFromYandex() throws {
        let ok = try #require(URL(string: "https://music.yandex.ru/#access_token=y0_FIXTURE&token_type=bearer&expires_in=31536000"))
        #expect(YandexOAuth.token(fromRedirect: ok) == "y0_FIXTURE")
        #expect(YandexOAuth.token(fromRedirect: URL(string: "https://music.yandex.com/#access_token=y0_B")!) == "y0_B")
        #expect(YandexOAuth.token(fromRedirect: URL(string: "http://music.yandex.ru/#access_token=x")!) == nil)
        #expect(YandexOAuth.token(fromRedirect: URL(string: "https://evil.example/#access_token=x")!) == nil)
        #expect(YandexOAuth.token(fromRedirect: URL(string: "https://music.yandex.ru/")!) == nil)
        #expect(YandexOAuth.isDenied(URL(string: "https://music.yandex.ru/#error=access_denied")!))
        #expect(!YandexOAuth.isDenied(ok))
        #expect(YandexOAuth.authorizeURL.absoluteString
                == "https://oauth.yandex.ru/authorize?response_type=token&client_id=23cabbbdc6cd418abb4b39c32c41195d")
    }

    @Test func requestsCarryTheTokenAndNoCookies() async throws {
        let server = YandexFakeServer()
        let account = try await YandexMusicAPI(token: "y0_FIXTURE", transport: server.transport).account()
        #expect(account == YandexAccount(uid: "1001", login: "plastinka.test"))
        let request = try #require(server.requests.first)
        #expect(request.url?.absoluteString == "https://api.music.yandex.net/account/status")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "OAuth y0_FIXTURE")
        #expect(request.value(forHTTPHeaderField: "X-Yandex-Music-Client") == "YandexMusicAndroid/24023621")
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "Plastinka")
        #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(request.httpShouldHandleCookies == false)
    }

    @Test func libraryHasLikesWithDatesPlaylistsAndMarks() async throws {
        let server = YandexFakeServer()
        let library = try await YandexMusicAPI(token: "y0_FIXTURE", transport: server.transport).library()
        #expect(library.account.uid == "1001")
        #expect(library.liked.map(\.id) == ["1710811", "33311009", "51385674"])
        #expect(library.liked[0].addedAt == Date(timeIntervalSince1970: 1_796_069_703))
        #expect(abs((library.liked[1].addedAt?.timeIntervalSince1970 ?? 0) - 1_790_841_600.123) < 0.001)
        #expect(library.liked[2].addedAt == Date(timeIntervalSince1970: 1_747_742_400))
        // «Мне нравится» (kind 3) — не плейлист; приватный «Скрытый» не открылся и назван.
        #expect(library.playlists.map(\.ref.key) == ["1001:1003", "2002:1010"])
        #expect(library.playlists.map(\.ref.isOwn) == [true, false])
        #expect(library.playlists[0].items.map(\.id) == ["999", "1710811"])
        #expect(library.playlists[1].items.map(\.id) == ["777"])
        #expect(library.skippedPlaylists == ["Скрытый"])
        #expect(!server.requests.contains { $0.url?.path() == "/users/1001/playlists/3" })
        // Карточки без повторов: лайки, затем плейлисты; дизлайк — только отметкой.
        #expect(library.tracks.map(\.id) == ["1710811", "33311009", "51385674", "999", "777"])
        let airbag = try #require(library.tracks.first { $0.id == "51385674" })
        #expect(airbag.displayTitle == "Airbag (Remastered)")
        #expect(airbag.artistLine == "Radiohead")
        #expect(airbag.durationMs == 287_000)
        #expect(airbag.albumTitle == "OK Computer OKNOTOK 1997 2017")
        #expect(airbag.coverURL?.absoluteString
                == "https://avatars.yandex.net/get-music-content/98892/okc.a.7019257-1/400x400")
        let tatu = try #require(library.tracks.first { $0.id == "777" })
        #expect(tatu.coverURL?.absoluteString                                       // своей нет — альбома
                == "https://avatars.yandex.net/get-music-content/2000/tatu.a.88-1/400x400")
        #expect(library.marks.map(\.kind) == [.album, .artist, .dislike])
        #expect(library.marks.map(\.title) == ["OK Computer OKNOTOK 1997 2017", "Кино", "Пачка сигарет"])
        #expect(library.marks[0].artist == "Radiohead")
        // Недостающие карточки — одним POST, с альбомами.
        let posts = server.requests.filter { $0.httpMethod == "POST" }
        #expect(posts.count == 1)
        let body = String(decoding: try #require(posts.first?.httpBody), as: UTF8.self)
        #expect(body == "track-ids=33311009%3A4180812&track-ids=51385674%3A7019257&track-ids=777%3A88"
                + "&track-ids=12345%3A555&with-positions=true")
    }

    @Test func cardsGoInBatchesOfHundred() async throws {
        let server = YandexFakeServer()
        let refs = (1...150).map { YandexTrackRef(id: "\($0)", albumID: "10", addedAt: nil) }
        _ = try await YandexMusicAPI(token: "y0_FIXTURE", transport: server.transport).tracks(refs)
        let bodies = server.requests.map { String(decoding: $0.httpBody ?? Data(), as: UTF8.self) }
        #expect(bodies.map { $0.components(separatedBy: "track-ids=").count - 1 } == [100, 50])
        #expect(bodies.first?.hasPrefix("track-ids=1%3A10&track-ids=2%3A10&") == true)
    }

    @Test func revokedTokenIsHonest() async {
        let api = YandexMusicAPI(token: "y0_BAD", transport: { request in (Data(), Fixture.response(request, 401)) })
        await #expect(throws: YandexError.unauthorized) { try await api.library() }
        #expect(YandexError.unauthorized.messageRU == "Вход в Яндекс истёк или отозван — войди снова")
        #expect(YandexError.signedOut.messageRU == "Сначала войди в Яндекс")
    }

    @Test func strangeAnswerSaysTheAPIChanged() async {
        let server = YandexFakeServer(["GET /account/status": "yandex-likes-tracks"])
        let api = YandexMusicAPI(token: "y0_FIXTURE", transport: server.transport)
        await #expect(throws: YandexError.badResponse(step: "аккаунт")) { try await api.account() }
        #expect(YandexError.badResponse(step: "аккаунт").messageRU
                == "Яндекс Музыка ответила непонятно (аккаунт) — похоже, API изменилось")
        #expect(YandexError.http(status: 500, step: "плейлисты").messageRU
                == "Яндекс Музыка ответила ошибкой 500 (плейлисты) — попробуй позже")
    }
}
