import Foundation
import Synchronization
import Testing
@testable import Recognizer

/// Подделка сети для MetadataLookup: ответ по хосту (и пути), журнал запросов с временем.
final class FakeNet: Sendable {
    enum Reply: Sendable {
        case fixture(String)
        case body(String)
        case status(Int)
        case fail(URLError.Code)
        case hang
    }

    struct Logged: Sendable {
        var request: URLRequest
        var at: ContinuousClock.Instant
    }

    private let routes: Mutex<[String: Reply]>
    private let log = Mutex<[Logged]>([])

    /// Ключ — хост или «хост/начало пути» (более длинный ключ важнее).
    init(_ routes: [String: Reply]) {
        self.routes = Mutex(routes)
    }

    static func fixture(_ name: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    /// Все три каталога отвечают фикстурами Example A.
    static func exampleA() -> FakeNet {
        FakeNet([
            "itunes.apple.com/search?entity=song": .fixture("itunes-song"),
            "itunes.apple.com/search?entity=album": .fixture("itunes-album"),
            "musicbrainz.org/ws/2/recording": .fixture("musicbrainz-recording"),
            "musicbrainz.org/ws/2/release-group": .fixture("musicbrainz-release-group"),
            "api.deezer.com/search/album": .fixture("deezer-album"),
            "api.deezer.com/search": .fixture("deezer-track"),
            "coverartarchive.org": .status(200),
        ])
    }

    func set(_ key: String, _ reply: Reply) { routes.withLock { $0[key] = reply } }

    var requests: [Logged] { log.withLock { $0 } }

    func requests(host: String) -> [Logged] { requests.filter { $0.request.url?.host() == host } }

    var transport: Transport {
        { [self] request in try await self.handle(request) }
    }

    private func reply(for url: URL) -> Reply? {
        let host = url.host() ?? ""
        let entity = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first { $0.name == "entity" }?.value
        let keys = routes.withLock { Array($0.keys) }.sorted { $0.count > $1.count }
        for key in keys {
            let parts = key.split(separator: "?", maxSplits: 1)
            let prefix = String(parts[0])
            guard (host + url.path()).hasPrefix(prefix) else { continue }
            if parts.count == 2, parts[1] != "entity=\(entity ?? "")" { continue }
            return routes.withLock { $0[key] }
        }
        return nil
    }

    private func handle(_ request: URLRequest) async throws -> (Data, URLResponse) {
        log.withLock { $0.append(Logged(request: request, at: .now)) }
        let url = try #require(request.url)
        func ok(_ data: Data, _ code: Int = 200) -> (Data, URLResponse) {
            (data, HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil)!)
        }
        switch reply(for: url) {
        case .fixture(let name): return ok(try Self.fixture(name))
        case .body(let text): return ok(Data(text.utf8))
        case .status(let code): return ok(Data(), code)
        case .fail(let code): throw URLError(code)
        case .hang:
            try await Task.sleep(for: .seconds(30))
            return ok(Data())
        case nil: return ok(Data(), 404)
        }
    }
}
