import Foundation
import Synchronization
import Testing
import Core
@testable import Sourcing

/// Фикстуры — живые ответы lrclib.net от 2026-12-06 на гимн «Amazing Grace» (общественное достояние):
/// - lrclib-get-amazing-grace: /api/get (Lifeway Worship, «Top 100 Hymns», 213 с), id 13225106 — 23 синхронные строки;
/// - lrclib-search-amazing-grace: /api/search?q=amazing grace how sweet the sound — 5 из 16 записей, порядок ответа;
/// - lrclib-get-not-found: тело ответа 404.
/// Подделка lrclib.net: маршрут по пути и параметрам; запоминает путь, параметры, User-Agent и cookie каждого запроса.
final class LyricsServer: Sendable {
    struct Seen: Equatable, Sendable {
        let path: String
        let query: [String: String]
        let rawQuery: String
        let userAgent: String?
        let handlesCookies: Bool
    }

    typealias Route = @Sendable (_ path: String, _ query: [String: String]) -> (Data, Int)?
    private let route: Route
    private let log = Mutex<[Seen]>([])

    init(_ route: @escaping Route) { self.route = route }

    var seen: [Seen] { log.withLock { $0 } }

    var transport: HTTPTransport {
        { request in
            let url = request.url!
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let query = Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
            let seen = Seen(path: url.path(), query: query, rawQuery: url.query(percentEncoded: true) ?? "",
                            userAgent: request.value(forHTTPHeaderField: "User-Agent"),
                            handlesCookies: request.httpShouldHandleCookies)
            self.log.withLock { $0.append(seen) }
            let (body, status) = self.route(seen.path, query) ?? (Data(), 404)
            return (body, HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }
}

struct LRCLIBTests {
    static let query = LyricsQuery(title: "Amazing Grace", artist: "Charlie Daniels", album: nil, durationSeconds: 235)

    /// Точный запрос: четыре поля, длительность целым, User-Agent «Plastinka», без cookie — и синхронный текст.
    @Test func exactMatchSendsAllFieldsAndReturnsSyncedLyrics() async throws {
        let body = try Fixture.data("lrclib-get-amazing-grace")
        let server = LyricsServer { path, _ in path == "/api/get" ? (body, 200) : nil }
        let record = try await LRCLIB(transport: server.transport).lyrics(for: LyricsQuery(
            title: "Amazing Grace! How Sweet the Sound", artist: "Lifeway Worship", album: "Top 100 Hymns",
            durationSeconds: 212.6))
        #expect(record.lrclibID == 13225106)
        guard case .synced(let lines) = record.content else {
            Issue.record("нет синхронного текста: \(record.content)")
            return
        }
        #expect(lines.count == 23)
        #expect(lines.first == LyricLine(time: 9.08, text: "Amazing grace how sweet the sound"))
        #expect(lines.last == LyricLine(time: 205.39, text: ""))                 // проигрыш в конце
        #expect(lines.filter { $0.text.isEmpty }.count == 3)
        #expect(server.seen.count == 1)
        let seen = try #require(server.seen.first)
        #expect(seen.path == "/api/get")
        #expect(seen.query == ["track_name": "Amazing Grace! How Sweet the Sound", "artist_name": "Lifeway Worship",
                               "album_name": "Top 100 Hymns", "duration": "213"])
        #expect(seen.userAgent == "Plastinka")
        #expect(!seen.handlesCookies)
    }

    /// 404 на точный запрос → поиск по названию без приписок и первому исполнителю; лучшая запись — синхронная.
    @Test func notFoundFallsBackToSearchWithCleanTitleAndFirstArtist() async throws {
        let missing = try Fixture.data("lrclib-get-not-found")
        let found = try Fixture.data("lrclib-search-amazing-grace")
        let server = LyricsServer { path, _ in
            if path == "/api/get" { return (missing, 404) }
            if path == "/api/search" { return (found, 200) }
            return nil
        }
        let record = try await LRCLIB(transport: server.transport).lyrics(for: LyricsQuery(
            title: "Amazing Grace (Remastered 2011)", artist: "Charlie Daniels & Friends", album: nil, durationSeconds: 235))
        #expect(record.lrclibID == 22806393)
        #expect(server.seen.map(\.path) == ["/api/get", "/api/search"])
        #expect(server.seen.first?.query == ["track_name": "Amazing Grace (Remastered 2011)",
                                             "artist_name": "Charlie Daniels & Friends", "duration": "235"])
        #expect(server.seen.last?.query == ["track_name": "Amazing Grace", "artist_name": "Charlie Daniels"])
        #expect(server.seen.allSatisfy { $0.userAgent == "Plastinka" && !$0.handlesCookies })
    }

    /// Точный ответ без слов и без «инструментала» не годится; пустой поиск — «нет текста», а не ошибка.
    @Test func nothingAnywhereIsNotFoundNotAnError() async throws {
        let empty = Data(#"{"id":7,"trackName":"Пустая","artistName":"Никто","albumName":null,"duration":200,"instrumental":false,"plainLyrics":null,"syncedLyrics":null}"#.utf8)
        let server = LyricsServer { path, _ in
            if path == "/api/get" { return (empty, 200) }
            if path == "/api/search" { return (Data("[]".utf8), 200) }
            return nil
        }
        let record = try await LRCLIB(transport: server.transport).lyrics(for: LyricsQuery(
            title: "Пустая", artist: "Никто", album: nil, durationSeconds: 200))
        #expect(record == .notFound)
        #expect(server.seen.map(\.path) == ["/api/get", "/api/search"])
    }

    /// Без исполнителя точный запрос невозможен (artist_name обязателен) — сразу поиск по названию.
    @Test func withoutArtistOnlySearchIsAsked() async throws {
        let found = try Fixture.data("lrclib-search-amazing-grace")
        let server = LyricsServer { path, _ in path == "/api/search" ? (found, 200) : nil }
        let record = try await LRCLIB(transport: server.transport).lyrics(for: LyricsQuery(
            title: "Amazing Grace! How Sweet the Sound", artist: nil, album: nil, durationSeconds: 213))
        #expect(record.lrclibID == 13225106)
        #expect(server.seen.map(\.path) == ["/api/search"])
        #expect(server.seen.first?.query == ["track_name": "Amazing Grace! How Sweet the Sound"])
    }

    /// Решение 2: ±5 с; синхронный → простой → инструментал; ближе по длительности; порядок ответа.
    @Test func bestPrefersSyncedThenPlainThenInstrumentalWithinFiveSeconds() throws {
        let records = try JSONDecoder().decode([LRCLIB.Record].self, from: Fixture.data("lrclib-search-amazing-grace"))
        func best(_ seconds: Double?) -> Int? { LRCLIB.best(records, durationSeconds: seconds)?.id }
        #expect(records.map(\.id) == [20439786, 33109597, 22806393, 4680127, 13225106])
        #expect(best(235) == 22806393)      // 234.85 с: синхронный Charlie Daniels, а не простой The Charlie Daniels Band
        #expect(best(213) == 13225106)
        #expect(best(248) == 4680127)       // только инструментал — тоже ответ
        #expect(best(375) == 33109597)      // только простой текст
        #expect(best(300) == nil)           // ближе 5 с никого
        #expect(best(nil) == 22806393)      // длительность неизвестна: лучший вид, затем порядок ответа
    }

    @Test func statusesAndNetworkBecomeHonestErrors() async throws {
        func ask(_ status: Int, body: Data = Data()) async throws -> LyricsRecord {
            let server = LyricsServer { _, _ in (body, status) }
            return try await LRCLIB(transport: server.transport).lyrics(for: Self.query)
        }
        await #expect(throws: LyricsError.rejected("слишком много запросов — попробуй позже")) { try await ask(429) }
        await #expect(throws: LyricsError.rejected("HTTP 400")) { try await ask(400) }
        await #expect(throws: LyricsError.unavailable(503)) { try await ask(503) }
        await #expect(throws: LyricsError.badResponse("ответ не разобрался")) {
            try await ask(200, body: Data("<html>".utf8))
        }
        #expect(try await ask(404) == .notFound)               // 404 и на get, и на search — просто нет текста
        let offline = LRCLIB(transport: { _ in throw URLError(.notConnectedToInternet) })
        let error = await #expect(throws: URLError.self) { try await offline.lyrics(for: Self.query) }
        #expect(error?.code == .notConnectedToInternet)       // «нет сети» — как есть, слова скажет ErrorText
        let timeout = LRCLIB(transport: { _ in throw URLError(.timedOut) })
        await #expect(throws: LyricsError.unreachable) { try await timeout.lyrics(for: Self.query) }
    }

    @Test func messagesAreRussian() {
        #expect(LyricsError.unreachable.messageRU == "LRCLIB не отвечает — проверь сеть")
        #expect(LyricsError.unavailable(503).messageRU == "LRCLIB временно недоступен (HTTP 503) — попробуй позже")
        #expect(LyricsError.rejected("HTTP 400").messageRU == "LRCLIB отказал: HTTP 400")
        #expect(LyricsError.badResponse("ответ не разобрался").localizedDescription
                == "LRCLIB ответил непонятно: ответ не разобрался")
    }

    /// URLComponents оставляет «+» как есть, а сервер прочёл бы его как пробел.
    @Test func plusAndAmpersandAreEncoded() throws {
        let url = try #require(LRCLIB.getURL(LyricsQuery(title: "Me + You & Them = Us", artist: "A+B", album: nil,
                                                         durationSeconds: 4_000)))
        #expect(url.absoluteString.hasPrefix("https://lrclib.net/api/get?"))
        #expect(url.query(percentEncoded: true) == "track_name=Me%20%2B%20You%20%26%20Them%20%3D%20Us&artist_name=A%2BB")
    }

    @Test func titleLosesYouTubeAdditions() {
        #expect(LRCLIB.searchTitle("Amazing Grace (Remastered 2011)") == "Amazing Grace")
        #expect(LRCLIB.searchTitle("Song [Official Video] (Live) - Remastered") == "Song")
        #expect(LRCLIB.searchTitle("Кукушка") == "Кукушка")
        #expect(LRCLIB.searchTitle("(Intro)") == "(Intro)")                 // от названия ничего не осталось — как было
    }

    @Test func durationIsWholeSecondsWithinTheAPIRange() {
        #expect(LRCLIB.durationText(212.6) == "213")
        #expect(LRCLIB.durationText(3_600.4) == "3600")
        #expect(LRCLIB.durationText(3_600.6) == nil)
        #expect(LRCLIB.durationText(0.3) == nil)
        #expect(LRCLIB.durationText(nil) == nil)
        #expect(LRCLIB.durationText(.nan) == nil)
    }
}
