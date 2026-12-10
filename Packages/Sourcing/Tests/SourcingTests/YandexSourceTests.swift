import Foundation
import Synchronization
import Testing
import Core
@testable import Sourcing

/// Подделка api.music.yandex.net для звука (план 29): путь → (фикстура, статус); журнал запросов целиком (заголовки).
/// Фикстуры — живые ответы без токена 2026-12-06, урезанные; ссылки download-info заменены на `FIXTURE-…`.
final class YandexAudioServer: Sendable {
    typealias Route = @Sendable (URL) -> (Data, Int)?
    private let route: Route
    private let log = Mutex<[URLRequest]>([])

    init(_ route: @escaping Route) { self.route = route }

    /// Обычный Яндекс с Плюсом: поиск, карточка, все варианты, XML.
    static func plus(downloadInfo: String = "yandex-download-info-full", infoStatus: Int = 200) -> YandexAudioServer {
        YandexAudioServer { url in
            switch url.path() {
            case "/search": (try? Fixture.data("yandex-search")).map { ($0, 200) }
            case "/tracks/38633712": (try? Fixture.data("yandex-track")).map { ($0, 200) }
            case "/tracks/38633712/download-info": (try? Fixture.data(downloadInfo)).map { ($0, infoStatus) }
            case let path where path.hasPrefix("/get-mp3/FIXTURE-"): (try? YandexAudioServer.xml()).map { ($0, 200) }
            default: nil
            }
        }
    }

    static func xml() throws -> Data {
        let url = try #require(Bundle.module.url(forResource: "yandex-download-info", withExtension: "xml",
                                                 subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    var requests: [URLRequest] { log.withLock { $0 } }
    var paths: [String] { requests.compactMap { $0.url?.path() } }

    var transport: HTTPTransport {
        { request in
            self.log.withLock { $0.append(request) }
            let url = request.url!
            let (body, status) = self.route(url) ?? (Data(), 404)
            return (body, HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }
}

/// События источника, записанные потокобезопасно.
final class YandexEvents: Sendable {
    private let items = Mutex<[YandexAudioEvent]>([])
    var all: [YandexAudioEvent] { items.withLock { $0 } }
    var sink: @Sendable (YandexAudioEvent) -> Void { { event in self.items.withLock { $0.append(event) } } }
}

/// Звук Яндекса на фикстурах (план 29). В Яндекс тесты не ходят; токен — выдуманный `y0_FIXTURE`.
struct YandexSourceTests {
    static let fixtureLocation = YandexFileLocation(host: "api.music.yandex.net", path: "/U2FsdGVkX1_FIXTURE-path/abc",
                                                    ts: "1a24d19ae92", s: "FIXTUREs0123456789")

    func source(_ server: YandexAudioServer, token: String? = "y0_FIXTURE", events: YandexEvents = YandexEvents())
        -> YandexSource {
        YandexSource(token: { token }, transport: server.transport, events: events.sink)
    }

    // MARK: - Подпись и XML

    @Test func xmlParsesAllFields() throws {
        #expect(try YandexAudio.location(xml: YandexAudioServer.xml()) == Self.fixtureLocation)
    }

    @Test func xmlWithoutPathIsBadResponse() {
        let broken = Data("<download-info><host>api.music.yandex.net</host><ts>1</ts><s>x</s></download-info>".utf8)
        #expect(throws: SourceAccessError.badResponse(.yandex, "адрес файла не разобрался")) {
            try YandexAudio.location(xml: broken)
        }
    }

    /// Ответы посчитаны Python `hashlib.md5` по той же формуле; формула же дала рабочую ссылку на живом отрывке.
    @Test func signMatchesKnownAnswer() {
        #expect(YandexAudio.sign(Self.fixtureLocation) == "3b4cee5f3c57475383afe02a0cb06798")
        let simple = YandexFileLocation(host: "h.yandex.net", path: "/abc/def", ts: "t", s: "xyz")
        #expect(YandexAudio.sign(simple) == "d669f08d97e285698d57eb04a509c1ff")
    }

    @Test func directURLKeepsPathAndTs() throws {
        #expect(try YandexAudio.directURL(Self.fixtureLocation).absoluteString
                == "https://api.music.yandex.net/get-mp3/3b4cee5f3c57475383afe02a0cb06798/1a24d19ae92/U2FsdGVkX1_FIXTURE-path/abc")
        var foreign = Self.fixtureLocation
        foreign.host = "evil.example"
        #expect(throws: SourceAccessError.self) { try YandexAudio.directURL(foreign) }
    }

    // MARK: - Выбор варианта

    @Test func bestPicksMP3320OverAACAndPreview() throws {
        let options = try YandexAudio.options(try #require(Fixture.json("yandex-download-info-full")["result"]))
        #expect(options.count == 5)
        let best = try YandexAudio.best(options)
        #expect(best.codec == "mp3")
        #expect(best.kbps == 320)
        #expect(!best.preview)
        #expect(best.infoURL.path().hasSuffix("FIXTURE-mp3320"))
    }

    @Test func previewOnlyIsSubscriptionRequired() throws {
        let options = try YandexAudio.options(try #require(Fixture.json("yandex-download-info-preview")["result"]))
        #expect(options.map(\.preview) == [true])
        #expect(throws: SourceAccessError.subscriptionRequired(.yandex)) { try YandexAudio.best(options) }
    }

    @Test func nothingUsableIsNoUsableAudio() throws {
        let url = URL(string: "https://api.music.yandex.net/get-mp3/x")!
        let aacOnly = [YandexDownloadOption(codec: "aac", kbps: 192, preview: false, infoURL: url)]
        #expect(throws: SourceAccessError.noUsableAudio(.yandex)) { try YandexAudio.best(aacOnly) }
        #expect(throws: SourceAccessError.noUsableAudio(.yandex)) { try YandexAudio.best([]) }
    }

    // MARK: - Поиск

    @Test func searchParsesTracksAndSkipsUnavailable() async throws {
        let server = YandexAudioServer.plus()
        let offers = try await source(server).searchOffers("кино группа крови")
        #expect(offers.map(\.candidate.providerID) == ["38633712", "147054685"])     // «Ленинград» недоступен
        let first = try #require(offers.first)
        #expect(first.candidate == Candidate(
            provider: .yandex, providerID: "38633712", title: "Группа крови", artist: "КИНО", album: "Легенда",
            durationSeconds: 235,
            thumbnailURL: URL(string: "https://music-avatars.music.yandex.net/get-music-content/95061/4f3808a0.a.5307396-3/400x400"),
            artists: [ArtistCredit(name: "КИНО")]))
        #expect(first.saveQuality?.label == "MP3 ≈ 320")
        #expect(first.streamQuality == .yandexExpected)
        #expect(offers[1].candidate.title == "Группа крови (Live)")
    }

    @Test func searchSendsNoTokenAndNoCookies() async throws {
        let server = YandexAudioServer.plus()
        _ = try await source(server).searchOffers("кино группа крови")
        let request = try #require(server.requests.first)
        #expect(request.url?.host() == "api.music.yandex.net")
        #expect(FakeHTTP.query(request.url!, "type") == "track")
        #expect(FakeHTTP.query(request.url!, "text") == "кино группа крови")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request.httpShouldHandleCookies == false)
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "Plastinka")
        #expect(request.value(forHTTPHeaderField: "X-Yandex-Music-Client") == "YandexMusicAndroid/24023621")
    }

    @Test func emptySearchAnswerIsNoRows() async throws {
        let server = YandexAudioServer { url in url.path() == "/search" ? (try? Fixture.data("yandex-search-empty")).map { ($0, 200) } : nil }
        #expect(try await source(server).searchOffers("zzzz").isEmpty)
        #expect(try await source(server).searchOffers("   ").isEmpty)
        #expect(server.requests.count == 1)
    }

    // MARK: - Файл

    @Test func resolveGivesSignedMP3WithCatalogDuration() async throws {
        let server = YandexAudioServer.plus()
        let events = YandexEvents()
        let stream = try await source(server, events: events).resolve(providerID: "38633712")
        #expect(try stream.url == YandexAudio.directURL(Self.fixtureLocation))
        #expect(stream.source == SourceInfo(codec: .mp3, container: .mp3, kbps: 320, lossless: false, sampleRate: 0))
        #expect(stream.formatID == "mp3-320")
        #expect(stream.fileExtension == "mp3")
        #expect(stream.contentLength == nil)
        #expect(stream.durationSeconds == 235.1)
        #expect(server.paths == ["/tracks/38633712", "/tracks/38633712/download-info", "/get-mp3/FIXTURE-mp3320"])
        #expect(events.all == [.plus(true)])
    }

    /// Токен — только в запросы файла и только хосту Яндекса; карточка каталога — без него; cookie нет нигде.
    @Test func resolveSendsTokenOnlyWhereNeeded() async throws {
        let server = YandexAudioServer.plus()
        _ = try await source(server).resolve(providerID: "38633712")
        let auth = server.requests.map { $0.value(forHTTPHeaderField: "Authorization") }
        #expect(auth == [nil, "OAuth y0_FIXTURE", "OAuth y0_FIXTURE"])
        #expect(server.requests.allSatisfy { !$0.httpShouldHandleCookies })
        #expect(server.requests.allSatisfy { $0.value(forHTTPHeaderField: "User-Agent") == "Plastinka" })
    }

    @Test func durationFromSearchIsNotAskedAgain() async throws {
        let server = YandexAudioServer.plus()
        let yandex = source(server)
        _ = try await yandex.searchOffers("кино группа крови")
        _ = try await yandex.resolve(providerID: "38633712")
        #expect(!server.paths.contains("/tracks/38633712"))
    }

    @Test func resolveWithoutTokenIsSignInRequiredWithoutRequests() async {
        let server = YandexAudioServer.plus()
        await #expect(throws: SourceAccessError.signInRequired(.yandex)) {
            try await source(server, token: nil).resolve(providerID: "38633712")
        }
        await #expect(throws: SourceAccessError.signInRequired(.yandex)) {
            try await source(server, token: "").resolve(providerID: "38633712")
        }
        #expect(server.requests.isEmpty)
    }

    @Test func previewOnlyNeverGivesALink() async {
        let server = YandexAudioServer.plus(downloadInfo: "yandex-download-info-preview")
        let events = YandexEvents()
        await #expect(throws: SourceAccessError.subscriptionRequired(.yandex)) {
            try await source(server, events: events).resolve(providerID: "38633712")
        }
        #expect(!server.paths.contains { $0.hasPrefix("/get-mp3/") })      // за отрывком даже не ходили
        #expect(events.all == [.plus(false)])
    }

    @Test func unauthorizedIsSignInRequiredAndEvent() async {
        let server = YandexAudioServer.plus(infoStatus: 401)
        let events = YandexEvents()
        await #expect(throws: SourceAccessError.signInRequired(.yandex)) {
            try await source(server, events: events).resolve(providerID: "38633712")
        }
        #expect(events.all == [.unauthorized])
    }

    @Test func infoLinkOffYandexIsRefusedWithoutRequest() async throws {
        let foreign = Data(#"{"result":[{"codec":"mp3","bitrateInKbps":320,"preview":false,"downloadInfoUrl":"https://evil.example/x"}]}"#.utf8)
        let server = YandexAudioServer { url in
            switch url.path() {
            case "/tracks/38633712": (try? Fixture.data("yandex-track")).map { ($0, 200) }
            case "/tracks/38633712/download-info": (foreign, 200)
            default: nil
            }
        }
        await #expect(throws: SourceAccessError.badResponse(.yandex, "адрес файла не на Яндексе")) {
            try await source(server).resolve(providerID: "38633712")
        }
        #expect(server.requests.allSatisfy { $0.url?.host() == "api.music.yandex.net" })
    }

    @Test func catalogWithoutDurationOrTrackRefuses() async {
        let noDuration = Data(#"{"result":[{"id":5,"title":"X","artists":[],"albums":[],"durationMs":0}]}"#.utf8)
        let empty = Data(#"{"result":[]}"#.utf8)
        let server = YandexAudioServer { url in
            switch url.path() {
            case "/tracks/5": (noDuration, 200)
            case "/tracks/6": (empty, 200)
            default: nil
            }
        }
        await #expect(throws: SourceAccessError.badResponse(.yandex, "каталог не сообщил длительность — целость не проверить")) {
            try await source(server).resolve(providerID: "5")
        }
        await #expect(throws: SourceAccessError.gone(.yandex)) { try await source(server).resolve(providerID: "6") }
        #expect(!server.paths.contains { $0.hasSuffix("download-info") })
    }

    @Test func playableStreamIsTheSameFile() async throws {
        let stream = try await source(YandexAudioServer.plus()).playableStream(providerID: "38633712")
        #expect(try stream.url == YandexAudio.directURL(Self.fixtureLocation))
        #expect(stream.durationSeconds == 235.1)
        #expect(stream.bytes == nil)
    }

    @Test func messagesAreRussianAndHonest() {
        #expect(SourceAccessError.signInRequired(.yandex).messageRU == "Войди в Яндекс в Настройках")
        #expect(SourceAccessError.subscriptionRequired(.yandex).messageRU
                == "Нужна подписка Плюс — без неё Яндекс отдаёт только 30-секундный отрывок")
        #expect(SourceAccessError.unreachable(.yandex).messageRU == "Яндекс Музыка не отвечает — проверь сеть")
        #expect(Provider.yandex.rawValue == "yandex")
    }
}

/// Место Яндекса в порядке источников и в настройках (план 29, решения 4, 5, 7).
struct YandexOrderTests {
    static let yt = Tracks.yt
    static let ya = Candidate.make(.yandex, "38633712", "True Love Waits", "Radiohead", seconds: 286,
                                   album: "A Moon Shaped Pool")
    static let yaOffer = SourceOffer(candidate: ya, saveQuality: .yandexExpected, streamQuality: .yandexExpected)

    @Test func savingPrefersYandexButLosslessStaysOnTop() {
        let ranked = SourceRanking.forSaving([.youtube(Self.yt), Self.yaOffer, .flac(Tracks.ia)])
        #expect(ranked.map(\.provider) == [.archive, .yandex, .youtube])
        #expect(SourceRanking.forSaving([.youtube(Self.yt), Self.yaOffer]).map(\.provider) == [.yandex, .youtube])
        let unsaveable = SourceOffer(candidate: Self.ya, saveQuality: nil, streamQuality: .yandexExpected)
        #expect(SourceRanking.forSaving([unsaveable, .youtube(Self.yt)]).map(\.provider) == [.youtube, .yandex])
    }

    @Test func streamingStaysYouTubeFirst() {
        #expect(SourceRanking.forStreaming([Self.yaOffer, .youtube(Self.yt)]).map(\.provider) == [.youtube, .yandex])
        // Решение 06 не тронуто: Archive MP3 320 по-прежнему раньше YouTube, Яндекс — после всех.
        let ranked = SourceRanking.forStreaming([Self.yaOffer, .youtube(Self.yt), .flac(Tracks.ia, streamKbps: 320)])
        #expect(ranked.map(\.provider) == [.archive, .youtube, .yandex])
    }

    @Test func yandexNeedsSignInAndPlus() {
        #expect(!SourcePreferences().isActive(.yandex))
        #expect(SourcePreferences(yandex: .ready).isActive(.yandex))
        #expect(!SourcePreferences(yandex: .noPlus).isActive(.yandex))
        #expect(!SourcePreferences(disabled: [.yandex], yandex: .ready).isActive(.yandex))
        #expect(SourcePreferences(disabledRaw: ["yandex"], jamendoClientID: "", yandex: .ready).disabled == [.yandex])
        #expect(YandexAccess.signedOut.refusal == .signInRequired(.yandex))
        #expect(YandexAccess.noPlus.refusal == .subscriptionRequired(.yandex))
        #expect(YandexAccess.ready.refusal == nil)
    }

    func picker(_ sources: [any OfferSource], book: OfferBook = OfferBook(),
                prefs: SourcePreferences = SourcePreferences(yandex: .ready)) -> SourcePicker {
        SourcePicker(sources: sources, preferences: SourcePreferencesBox(prefs), book: book, lookupDeadline: 1)
    }

    /// Строка импорта: точный id Яндекса — ни YouTube, ни Archive заранее не спрашиваются.
    @Test func importedYandexRowIsNotLookedUpUpfront() async throws {
        let youtube = FakeOfferSource(provider: .youtube, lookupOffers: [.youtube(Self.yt)])
        let archive = FakeOfferSource(provider: .archive, lookupOffers: [.flac(Tracks.ia)])
        let attempts = try await picker([youtube, archive]).attempts(for: Self.ya)
        #expect(attempts.map(\.provider) == [.yandex])
        #expect(youtube.lookups.all.isEmpty)
        #expect(archive.lookups.all.isEmpty)
    }

    /// Яндекс не готов (вышли) — строка импорта ищет тот же трек у остальных сразу; нечего — причина Яндекса.
    @Test func signedOutYandexRowLooksElsewhereOrSaysWhy() async throws {
        let youtube = FakeOfferSource(provider: .youtube, lookupOffers: [.youtube(Self.yt)])
        let attempts = try await picker([youtube], prefs: SourcePreferences()).attempts(for: Self.ya)
        #expect(attempts.map(\.provider) == [.youtube])
        #expect(attempts[0].candidate.title == Self.ya.title)
        await #expect(throws: SourceAccessError.signInRequired(.yandex)) {
            try await picker([], prefs: SourcePreferences()).attempts(for: Self.ya)
        }
        await #expect(throws: SourceAccessError.subscriptionRequired(.yandex)) {
            try await picker([], prefs: SourcePreferences(yandex: .noPlus)).attempts(for: Self.ya)
        }
    }

    /// Запасной поиск после сбоя: только неиспробованные источники и только подтверждённое совпадение.
    @Test func fallbacksFindConfirmedTwinOnly() async {
        let live = Candidate.make(.yandex, "999", "True Love Waits", "Radiohead", seconds: 331)
        let yandex = FakeOfferSource(provider: .yandex, lookupOffers: [
            SourceOffer(candidate: live, saveQuality: .yandexExpected, streamQuality: .yandexExpected), Self.yaOffer,
        ])
        let youtube = FakeOfferSource(provider: .youtube, lookupOffers: [.youtube(Self.yt)])
        let more = await picker([youtube, yandex]).fallbacks(for: Self.yt, skipping: [.youtube])
        #expect(more.map(\.candidate.providerID) == ["38633712"])
        #expect(more.first?.candidate.thumbnailURL == Self.yt.thumbnailURL)       // под видом строки
        #expect(youtube.lookups.all.isEmpty)
        // Яндекс не готов — его не спрашивают.
        #expect(await picker([yandex], prefs: SourcePreferences()).fallbacks(for: Self.yt, skipping: [.youtube]).isEmpty)
    }

    @Test func streamFallsBackToYandexAfterYouTube() async throws {
        let mp3 = PlayableStream(url: URL(string: "https://api.music.yandex.net/get-mp3/a/b/c")!, durationSeconds: 286)
        let youtube = FakeOfferSource(provider: .youtube, streamError: SourceError.youtubeExtraction("LOGIN_REQUIRED"))
        let yandex = FakeOfferSource(provider: .yandex, stream: mp3)
        let router = StreamRouter(sources: [youtube, yandex], preferences: SourcePreferencesBox(SourcePreferences(yandex: .ready)),
                                  book: .with(Self.yt, [Self.yaOffer, .youtube(Self.yt)]))
        #expect(router.choices(for: Self.yt).map(\.provider) == [.youtube, .yandex])
        #expect(try await router.playableStream(for: Self.yt) == RoutedStream(stream: mp3, candidate: Self.ya))
        #expect(youtube.streams.all == [Self.yt.providerID])
    }
}
