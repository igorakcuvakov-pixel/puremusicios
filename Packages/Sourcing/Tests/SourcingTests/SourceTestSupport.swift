import Foundation
import Synchronization
import Core
@testable import Sourcing

/// Ответы новых источников (Fixtures/sources), снятые 2026-12-06. Почта загрузчиков в metadata Archive вычищена.
enum SourceFixture {
    struct Missing: Error { let name: String }

    static func data(_ name: String) throws -> Data {
        let ns = name as NSString
        guard let url = Bundle.module.url(forResource: ns.deletingPathExtension, withExtension: ns.pathExtension,
                                          subdirectory: "Fixtures/sources") else { throw Missing(name: name) }
        return try Data(contentsOf: url)
    }
}

/// Фейковый HTTP: маршрут по URL отдаёт (тело, статус) или nil (→ 404). Записывает адреса запросов.
final class FakeHTTP: Sendable {
    typealias Route = @Sendable (URL) -> (Data, Int)?
    private let route: Route
    private let log = Mutex<[URL]>([])

    init(_ route: @escaping Route) { self.route = route }

    var urls: [URL] { log.withLock { $0 } }

    var transport: HTTPTransport {
        { request in
            let url = request.url!
            self.log.withLock { $0.append(url) }
            let (body, status) = self.route(url) ?? (Data(), 404)
            return (body, HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }

    static func query(_ url: URL, _ name: String) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
    }
}

/// Потокобезопасный список вызовов.
final class Calls: Sendable {
    private let items = Mutex<[String]>([])
    func append(_ item: String) { items.withLock { $0.append(item) } }
    var all: [String] { items.withLock { $0 } }
}

extension Candidate {
    static func make(_ provider: Provider, _ id: String, _ title: String, _ artist: String?, seconds: Int? = nil,
                     album: String? = nil, thumbnail: String? = nil) -> Candidate {
        Candidate(provider: provider, providerID: id, title: title, artist: artist, album: album,
                  durationSeconds: seconds, thumbnailURL: thumbnail.flatMap { URL(string: $0) })
    }
}

extension SourceOffer {
    static func youtube(_ candidate: Candidate) -> SourceOffer {
        SourceOffer(candidate: candidate, saveQuality: .youtubeExpected, streamQuality: .youtubeStream)
    }

    static func flac(_ candidate: Candidate, streamKbps: Int = 185) -> SourceOffer {
        SourceOffer(candidate: candidate, saveQuality: SourceQuality(codec: .flac, kbps: 900, lossless: true),
                    streamQuality: SourceQuality(codec: .mp3, kbps: streamKbps))
    }

    static func streamOnly(_ candidate: Candidate) -> SourceOffer {
        SourceOffer(candidate: candidate, saveQuality: nil, streamQuality: SourceQuality(codec: .mp3, kbps: 0))
    }
}
