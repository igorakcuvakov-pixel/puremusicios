import Foundation
import Synchronization
import Testing
import Core
@testable import Sourcing

/// Подделка soundcloud.com, CDN скриптов и api-v2 (план 30): маршрут по хосту и пути → (тело, статус); журнал запросов
/// целиком (заголовки). Фикстуры — живые ответы 2026-12-06, урезанные; ключ, подписи и `track_authorization` выдуманы.
final class SoundCloudServer: Sendable {
    typealias Route = @Sendable (URLRequest) -> (Data, Int)?
    private let route: Route
    private let log = Mutex<[URLRequest]>([])

    init(_ route: @escaping Route) { self.route = route }

    static let key = "FIXTUREclient0000000000000000001"
    static let hydrationKey = "FIXTUREhydration0000000000000002"

    /// Страница и скрипты: ключ — в последнем скрипте `sndcdn` (как вживую).
    static func web(scriptKey: Bool = true) -> Route {
        { request -> (Data, Int)? in
            let url = request.url!
            switch (url.host() ?? "", url.path()) {
            case ("soundcloud.com", "/"):
                return (try? SourceFixture.data("soundcloud-home.html")).map { ($0, 200) }
            case ("a-v2.sndcdn.com", "/assets/55-8b11a541.js") where scriptKey:
                return (try? SourceFixture.data("soundcloud-app.js")).map { ($0, 200) }
            case ("a-v2.sndcdn.com", _):
                return (Data("var x=1;".utf8), 200)
            default:
                return nil
            }
        }
    }

    var requests: [URLRequest] { log.withLock { $0 } }
    var urls: [URL] { requests.compactMap(\.url) }
    func count(host: String) -> Int { urls.filter { $0.host() == host }.count }

    var transport: HTTPTransport {
        { request in
            self.log.withLock { $0.append(request) }
            let url = request.url!
            let (body, status) = self.route(request) ?? (Data(), 404)
            return (body, HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }
}

/// Сохранённый ключ для `load`/`save`.
final class KeyBox: Sendable {
    private let value: Mutex<String?>
    init(_ initial: String? = nil) { value = Mutex(initial) }
    var current: String? { value.withLock { $0 } }
    func set(_ key: String) { value.withLock { $0 = key } }
}

/// Ключ веб-клиента SoundCloud — как у yt-dlp: страница → скрипты `*.sndcdn.com` с конца → `client_id:"…"`.
struct SoundCloudClientIDTests {
    @Test func findsClientIDInScriptsFromTheEnd() async throws {
        let server = SoundCloudServer(SoundCloudServer.web())
        let saved = KeyBox()
        let id = SoundCloudClientID(transport: server.transport, load: { saved.current }, save: { saved.set($0) })
        #expect(try await id.current() == SoundCloudServer.key)
        #expect(saved.current == SoundCloudServer.key)
        // Страница, затем последний скрипт sndcdn — и всё: сторонние (cookielaw, dwt) не запрашивались.
        #expect(server.urls.map(\.absoluteString) == ["https://soundcloud.com/",
                                                      "https://a-v2.sndcdn.com/assets/55-8b11a541.js"])
        // Второй раз — из памяти.
        #expect(try await id.current() == SoundCloudServer.key)
        #expect(server.urls.count == 2)
    }

    @Test func scriptsAreOnlySndcdnInPageOrder() throws {
        let html = String(decoding: try SourceFixture.data("soundcloud-home.html"), as: UTF8.self)
        #expect(SoundCloudClientID.scriptURLs(html: html).map(\.lastPathComponent)
                == ["59-ac0a49ce.js", "0-bfa13769.js", "55-8b11a541.js"])
        #expect(SoundCloudClientID.find(inScript: #"a={client_id : "abcdefghijABCDEFGHIJ0123456789xy"}"#)
                == "abcdefghijABCDEFGHIJ0123456789xy")
        #expect(SoundCloudClientID.find(inScript: #"client_id:"short""#) == nil)
    }

    @Test func fallsBackToHydration() async throws {
        let server = SoundCloudServer(SoundCloudServer.web(scriptKey: false))
        let id = SoundCloudClientID(transport: server.transport)
        #expect(try await id.current() == SoundCloudServer.hydrationKey)
        #expect(server.count(host: "a-v2.sndcdn.com") == 3)
        #expect(server.count(host: "cdn.cookielaw.org") == 0)
    }

    @Test func savedKeyNeedsNoNetwork() async throws {
        let server = SoundCloudServer(SoundCloudServer.web())
        let id = SoundCloudClientID(transport: server.transport, load: { "SAVEDkey000000000000000000000003" })
        #expect(try await id.current() == "SAVEDkey000000000000000000000003")
        #expect(server.urls.isEmpty)
    }

    @Test func concurrentCallersShareOneFetch() async throws {
        let server = SoundCloudServer(SoundCloudServer.web())
        let id = SoundCloudClientID(transport: server.transport)
        let keys = try await withThrowingTaskGroup(of: String.self) { group in
            for _ in 0..<5 { group.addTask { try await id.current() } }
            return try await group.reduce(into: []) { $0.append($1) }
        }
        #expect(Set(keys) == [SoundCloudServer.key])
        #expect(server.count(host: "soundcloud.com") == 1)
    }

    @Test func refreshFetchesOnceForStaleKey() async throws {
        let server = SoundCloudServer(SoundCloudServer.web())
        let saved = KeyBox("STALEkey000000000000000000000004")
        let id = SoundCloudClientID(transport: server.transport, load: { saved.current }, save: { saved.set($0) })
        let stale = try await id.current()
        #expect(stale == "STALEkey000000000000000000000004")
        #expect(try await id.refresh(stale: stale) == SoundCloudServer.key)
        // Второй отказ со старым ключом — уже заменён: без сети.
        #expect(try await id.refresh(stale: stale) == SoundCloudServer.key)
        #expect(server.count(host: "soundcloud.com") == 1)
        #expect(saved.current == SoundCloudServer.key)
    }

    @Test func noKeyIsHonestError() async throws {
        let server = SoundCloudServer { request in
            request.url?.host() == "soundcloud.com" ? (Data("<html></html>".utf8), 200) : nil
        }
        let id = SoundCloudClientID(transport: server.transport)
        await #expect(throws: SourceAccessError.badResponse(.soundcloud, "не нашёл ключ веб-клиента")) {
            try await id.current()
        }
    }

    @Test func requestsCarryNoCookiesAndPlastinkaUA() async throws {
        let server = SoundCloudServer(SoundCloudServer.web())
        _ = try await SoundCloudClientID(transport: server.transport).current()
        #expect(!server.requests.isEmpty)
        for request in server.requests {
            #expect(request.httpShouldHandleCookies == false)
            #expect(request.value(forHTTPHeaderField: "User-Agent") == "Plastinka")
            #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
        }
    }
}
