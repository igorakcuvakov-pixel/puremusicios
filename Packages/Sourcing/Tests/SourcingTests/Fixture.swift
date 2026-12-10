import Foundation
import Synchronization
import Testing
@testable import Sourcing

/// Живые ответы YouTube Music (WEB_REMIX, hl=ru, 2026-12-06), урезанные: служебные ключи (menu, trackingParams…)
/// выкинуты, структура и порядок элементов не тронуты.
/// - suggestions-radiohe: music/get_search_suggestions {input:"radiohe"} — артист и 4 композиции;
/// - suggestions-ok-compu: то же для «ok compu» — альбом и композиция;
/// - songs-radiohe / songs-radiohead-let-down / songs-radiohead-fitter-happier: /search, фильтр «Песни»;
/// - album-search-okcomputer: /search «Radiohead OK Computer», фильтр «Альбомы»;
/// - album-browse-okcomputer: /browse MPREb_yXhSI4FCUo6 (карусели урезаны до одного элемента).
enum Fixture {
    static func data(_ name: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    static func json(_ name: String) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: data(name)) as? [String: Any])
    }

    static func ok(_ data: Data) -> InnerTubeSearch.Transport {
        { request in (data, response(request, 200)) }
    }

    static func response(_ request: URLRequest, _ status: Int) -> HTTPURLResponse {
        HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
    }

    static func body(_ request: URLRequest) -> [String: Any] {
        (request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
    }
}

/// Транспорт с маршрутами: по пути запроса и телу выбирает ответ; нет маршрута — HTTP 404. Записывает запросы.
final class RoutingTransport: Sendable {
    typealias Route = @Sendable (_ path: String, _ body: [String: Any]) -> Data?
    let route: Route
    private let log = Mutex<[String]>([])

    init(_ route: @escaping Route) { self.route = route }

    /// «search:<query>», «browse:<browseId>», «next:<videoId>», «next:@<плейлист>», «next+:<токен>», «suggest:<input>».
    var requests: [String] { log.withLock { $0 } }

    var transport: InnerTubeSearch.Transport {
        { request in
            let path = request.url?.path() ?? ""
            let body = Fixture.body(request)
            let label = switch path {
            case "/youtubei/v1/search": "search:\(body["query"] as? String ?? "")"
            case "/youtubei/v1/browse": "browse:\(body["browseId"] as? String ?? "")"
            // Радио (план 14): следующая страница — «next+:<8 знаков токена>», волна без видео — «next:@<плейлист>».
            case "/youtubei/v1/next":
                if let token = body["continuation"] as? String {
                    "next+:\(token.prefix(8))"
                } else if let video = body["videoId"] as? String {
                    "next:\(video)"
                } else {
                    "next:@\(body["playlistId"] as? String ?? "")"
                }
            default: "suggest:\(body["input"] as? String ?? "")"
            }
            self.log.withLock { $0.append(label) }
            guard let data = self.route(path, body) else { return (Data(), Fixture.response(request, 404)) }
            return (data, Fixture.response(request, 200))
        }
    }
}
