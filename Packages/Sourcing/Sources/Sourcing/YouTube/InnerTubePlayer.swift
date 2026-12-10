import Foundation
import Synchronization

/// visitorData YouTube — только в памяти, никуда не пишется. Ловится в ответах InnerTube (`InnerTubeSearch.send`,
/// ответ player на проверку бота) и уходит заголовком X-Goog-Visitor-Id в player: без него VISIONOS на песнях
/// отвечает «подтвердите, что вы не бот».
public final class VisitorData: Sendable {
    private let value = Mutex<String?>(nil)

    public init() {}

    var current: String? { value.withLock { $0 } }

    func update(_ visitorData: String) {
        value.withLock { $0 = visitorData }
    }

    /// `responseContext.visitorData` из сырого ответа: ищется в начале (там responseContext), без разбора всего JSON.
    static func find(in data: Data) -> String? {
        let head = String(decoding: data.prefix(32_768), as: UTF8.self)
        guard let match = head.firstMatch(of: #/"visitorData"\s*:\s*"([^"]+)"/#) else { return nil }
        return String(match.1)
    }
}

/// Почему быстрый путь не дал поток. Любая такая ошибка — фолбэк на YouTubeKit (кроме пре-резолва: там фолбэка нет).
public enum FastPathError: Error, Equatable, Sendable {
    /// playabilityStatus не OK (после повтора с новым visitorData).
    case status(String)
    /// player ответил не 2xx.
    case http(Int)
    case notJSON
    /// Нужная ссылка с n= или только signatureCipher — без JS плеера непригодна.
    case ciphered
    /// Проверка конца файла не 206 (0 — проверять нечем: нет clen).
    case probe(Int)
    /// Проверка «вы не бот» не снялась и со свежим visitorData (или ответ ушёл на google.com/sorry): сеть на
    /// подозрении у Google — другие клиенты и YouTubeKit упрутся в ту же стену.
    case botCheck

    /// Стена по IP/сети (бот-проверка или 429): фолбэк на YouTubeKit бесполезен и только добавляет запросов.
    var isBlock: Bool {
        switch self {
        case .botCheck, .http(429): true
        default: false
        }
    }

    /// Короткая причина для журнала: «status-LOGIN_REQUIRED», «http-403», «probe-403».
    var reason: String {
        switch self {
        case .status(let status): "status-\(status)"
        case .http(let code): "http-\(code)"
        case .notJSON: "not-json"
        case .ciphered: "cipher"
        case .probe(let code): "probe-\(code)"
        case .botCheck: "bot-check"
        }
    }
}

/// Прямые ссылки на потоки через InnerTube `player` клиентом VISIONOS 1.02 на music.youtube.com (тот же хост, что поиск:
/// соединение уже тёплое). Ссылки без n и без подписи — JS плеера не нужен; рекламной задержки (availableAt) нет.
/// Поля клиента — как в YouTubeKit 0.4.11 (InnerTube.swift, .visionOS). Ссылки привязаны к IP и живут 6 ч.
/// Замеры и риски — `.superpowers/sdd/p02-resolve-speed-findings.md`.
public struct InnerTubePlayer: Sendable {
    public typealias Transport = InnerTubeSearch.Transport

    static let endpoint = URL(string: "https://music.youtube.com/youtubei/v1/player?prettyPrint=false")!
    static let userAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"
    /// Звуковые форматы, ради которых зовём player: 140 — прослушка AVPlayer'ом, 251/250 — свой движок и сохранение.
    static let audioItags: Set<Int> = [140, 250, 251]

    let transport: Transport
    let visitor: VisitorData

    public init(transport: @escaping Transport = { try await URLSession.shared.data(for: $0) },
                visitor: VisitorData = VisitorData()) {
        self.transport = transport
        self.visitor = visitor
    }

    enum Answer: Equatable {
        case links([URL])
        case loginRequired(visitorData: String?)
    }

    /// Прямые ссылки на форматы видео. Проверка на бота — один повтор со свежим visitorData из её же ответа.
    /// Нет сети → URLError; остальное — FastPathError.
    public func streamURLs(videoID: String) async throws -> [URL] {
        let sent = visitor.current
        let first = try await ask(videoID, visitorData: sent)
        switch first.answer {
        case .links(let urls):
            return urls
        case .loginRequired(let fresh):
            guard let fresh, fresh != sent else { throw Self.loginFailure(bot: first.bot) }
            visitor.update(fresh)
            let second = try await ask(videoID, visitorData: fresh)
            guard case .links(let urls) = second.answer else { throw Self.loginFailure(bot: second.bot) }
            return urls
        }
    }

    /// LOGIN_REQUIRED с причиной «не бот» — стена сети; без неё (возраст, приватное) — обычный отказ статуса.
    private static func loginFailure(bot: Bool) -> FastPathError {
        bot ? .botCheck : .status("LOGIN_REQUIRED")
    }

    private func ask(_ videoID: String, visitorData: String?) async throws -> (answer: Answer, bot: Bool) {
        let (data, response) = try await transport(Self.request(videoID: videoID, visitorData: visitorData))
        // Редирект на google.com/sorry — страница «необычный трафик»: та же стена, что и 429.
        if let url = response.url, url.path.hasPrefix("/sorry") { throw FastPathError.botCheck }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(status) else { throw FastPathError.http(status) }
        return (try Self.parse(data), Self.isBotCheck(data))
    }

    /// playabilityStatus говорит «подтвердите, что вы не бот» (по-русски и по-английски). Возрастное ограничение
    /// («подтвердите возраст») сюда не попадает: ищутся только слова про бота/робота и «необычный трафик».
    static func isBotCheck(_ data: Data) -> Bool {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let playability = root["playabilityStatus"] as? [String: Any],
              playability["status"] as? String == "LOGIN_REQUIRED",
              let json = try? JSONSerialization.data(withJSONObject: playability),
              let text = String(data: json, encoding: .utf8)?.lowercased() else { return false }
        return ["not a bot", "not a robot", "не бот", "не робот", "unusual traffic", "необычный трафик", "/sorry/"]
            .contains { text.contains($0) }
    }

    /// Хвост файла: GET последних 1024 байт по clen. Ловит отказ «первый кусок 206, дальше 403» (PoToken) до AVPlayer.
    /// Возвращает HTTP-статус; нет clen → FastPathError.probe(0).
    public func probeTail(_ url: URL) async throws -> Int {
        guard let clen = YouTubeStreamPicker.query(url)["clen"].flatMap({ Int64($0) }), clen > 0 else {
            throw FastPathError.probe(0)
        }
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.setValue("bytes=\(max(0, clen - 1024))-\(clen - 1)", forHTTPHeaderField: "Range")
        let (_, response) = try await transport(request)
        return (response as? HTTPURLResponse)?.statusCode ?? 0
    }

    static func request(videoID: String, visitorData: String?) -> URLRequest {
        var request = URLRequest(url: endpoint, timeoutInterval: 6)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false // не копим cookie YouTube между запросами
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("https://music.youtube.com", forHTTPHeaderField: "Origin")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("101", forHTTPHeaderField: "X-Youtube-Client-Name")
        request.setValue("1.02", forHTTPHeaderField: "X-Youtube-Client-Version")
        if let visitorData { request.setValue(visitorData, forHTTPHeaderField: "X-Goog-Visitor-Id") }
        let client: [String: Any] = ["clientName": "VISIONOS", "clientVersion": "1.02", "deviceMake": "Apple",
                                     "deviceModel": "RealityDevice17,1", "osName": "visionOS",
                                     "osVersion": "26.5.23O471", "hl": "ru"]
        let body: [String: Any] = ["context": ["client": client], "videoId": videoID,
                                   "contentCheckOk": true, "racyCheckOk": true]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return request
    }

    /// OK → ссылки formats + adaptiveFormats с готовым url, без DRM и без дублированных дорожек; звуковая 140/251 с n=
    /// или только с signatureCipher — FastPathError.ciphered. LOGIN_REQUIRED → свежий visitorData из ответа.
    static func parse(_ data: Data) throws -> Answer {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw FastPathError.notJSON
        }
        let playability = root["playabilityStatus"] as? [String: Any]
        let status = playability?["status"] as? String ?? "нет статуса"
        if status == "LOGIN_REQUIRED" {
            return .loginRequired(visitorData: InnerTubeSearch.value(root, ["responseContext", "visitorData"]) as? String)
        }
        guard status == "OK" else { throw FastPathError.status(status) }
        let streaming = root["streamingData"] as? [String: Any]
        let formats = (streaming?["formats"] as? [[String: Any]] ?? []) + (streaming?["adaptiveFormats"] as? [[String: Any]] ?? [])
        var urls: [URL] = []
        for format in formats {
            if format["drmFamilies"] != nil { continue }
            if let track = format["audioTrack"] as? [String: Any], track["audioIsDefault"] as? Bool == false { continue }
            let url = (format["url"] as? String).flatMap(URL.init(string:))
            if let itag = format["itag"] as? Int, audioItags.contains(itag),
               url == nil || YouTubeStreamPicker.query(url!)["n"] != nil {
                throw FastPathError.ciphered
            }
            if let url { urls.append(url) }
        }
        return .links(urls)
    }
}
