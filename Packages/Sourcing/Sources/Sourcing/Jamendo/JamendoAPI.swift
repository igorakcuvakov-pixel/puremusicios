import Foundation
import Core

/// Jamendo API v3 (/tracks): ссылки и разбор ответа. Поток — mp32, скачивание — FLAC.
enum JamendoAPI {
    static let base = URL(string: "https://api.jamendo.com/v3.0/tracks/")!

    static func searchURL(_ query: String, clientID: String) -> URL {
        url(clientID, [("search", query), ("limit", "10"), ("type", "single albumtrack"), ("order", "relevance")])
    }

    static func trackURL(id: String, clientID: String) -> URL {
        url(clientID, [("id", id)])
    }

    /// Проверка ключа: самый дешёвый запрос.
    static func checkURL(clientID: String) -> URL {
        url(clientID, [("limit", "1")])
    }

    private static func url(_ clientID: String, _ extra: [(String, String)]) -> URL {
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "audioformat", value: "mp32"),
            URLQueryItem(name: "audiodlformat", value: "flac"),
            URLQueryItem(name: "imagesize", value: "600"),
        ] + extra.map { URLQueryItem(name: $0.0, value: $0.1) }
        return components.url!
    }

    struct Track: Equatable, Sendable {
        let id: String
        let name: String
        let artist: String?
        let album: String?
        let duration: Int?
        let image: URL?
        /// Поток для прослушки (mp32).
        let audio: URL?
        /// Скачивание в audiodlformat; пусто, если автор запретил.
        let download: URL?
        let downloadAllowed: Bool

        /// Сохранить можно только FLAC, разрешённый автором.
        var flacDownload: URL? {
            guard downloadAllowed, let download, download.pathComponents.contains("flac") else { return nil }
            return download
        }
    }

    /// `headers.status` не «success»: код 5 — ключ не подошёл; прочее — ошибка с текстом Jamendo.
    static func parse(_ data: Data) throws -> [Track] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let headers = root["headers"] as? [String: Any] else {
            throw SourceAccessError.badResponse(.jamendo, "ответ не разобрался")
        }
        guard (headers["status"] as? String) == "success" else {
            if (headers["code"] as? Int) == 5 { throw SourceAccessError.rejected(.jamendo, "ключ не подошёл") }
            throw SourceAccessError.badResponse(.jamendo, JSONField.string(headers["error_message"]) ?? "ошибка без текста")
        }
        let results = root["results"] as? [[String: Any]] ?? []
        return results.compactMap { result in
            guard let id = JSONField.string(result["id"]), let name = JSONField.string(result["name"]) else { return nil }
            return Track(id: id, name: name, artist: JSONField.string(result["artist_name"]),
                         album: JSONField.string(result["album_name"]), duration: JSONField.int(result["duration"]),
                         image: JSONField.url(result["album_image"]), audio: JSONField.url(result["audio"]),
                         download: JSONField.url(result["audiodownload"]),
                         downloadAllowed: result["audiodownload_allowed"] as? Bool ?? false)
        }
    }
}
