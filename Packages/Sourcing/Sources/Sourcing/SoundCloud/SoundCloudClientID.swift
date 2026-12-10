import Foundation
import Core

/// Публичный `client_id` веб-клиента SoundCloud (план 30, решение 1) — так же, как его берёт yt-dlp
/// (`SoundcloudBaseIE._update_client_id`): страница `soundcloud.com` → её скрипты с хоста `*.sndcdn.com` с конца →
/// первое `client_id:"<32 знака>"`. Не нашёлся в скриптах — гидрация страницы (`"hydratable":"apiClient"`).
/// Ключ помнится в памяти и снаружи (`load`/`save`: в приложении — UserDefaults), чтобы не тянуть ≈ 3 МБ JS на каждом
/// запуске. 401/403 API → `refresh(stale:)`: новый ключ выбирается один раз, сколько бы запросов ни упало разом.
/// Выборка идёт своей задачей: срок поиска (3 с) её не обрывает — ключ пригодится следующему поиску.
/// Запросы без cookie и с `User-Agent: Plastinka`; сторонние скрипты страницы (cookielaw, dwt) не запрашиваются.
public actor SoundCloudClientID {
    public static let homepage = URL(string: "https://soundcloud.com/")!
    /// Скриптов с конца страницы — не больше (сейчас ключ — в последнем из 9).
    static let maxScripts = 8

    let transport: HTTPTransport
    let load: @Sendable () -> String?
    let save: @Sendable (String) -> Void
    private var value: String?
    private var loaded = false
    private var fetching: Task<String, Error>?

    public init(transport: @escaping HTTPTransport = HTTPGet.urlSession,
                load: @escaping @Sendable () -> String? = { nil }, save: @escaping @Sendable (String) -> Void = { _ in }) {
        self.transport = transport
        self.load = load
        self.save = save
    }

    /// Ключ: из памяти, сохранённый или со страницы (одна выборка на всех ждущих).
    public func current() async throws -> String {
        if let value { return value }
        if !loaded {
            loaded = true
            if let saved = load(), Self.isKey(saved) {
                value = saved
                return saved
            }
        }
        return try await fetchShared()
    }

    /// API отказал с ключом `stale`. Он всё ещё текущий — выбрать новый; уже заменён — отдать текущий.
    public func refresh(stale: String) async throws -> String {
        if let value, value != stale { return value }
        value = nil
        return try await fetchShared()
    }

    private func fetchShared() async throws -> String {
        if let fetching { return try await fetching.value }
        let transport = self.transport
        let task = Task { try await Self.fetch(transport: transport) }
        fetching = task
        do {
            let key = try await task.value
            fetching = nil
            value = key
            save(key)
            return key
        } catch {
            fetching = nil
            throw error
        }
    }

    /// Страница → скрипты с конца → гидрация. Ничего — честная ошибка.
    static func fetch(transport: HTTPTransport) async throws -> String {
        let html = String(decoding: try await get(homepage, transport: transport), as: UTF8.self)
        for script in scriptURLs(html: html).reversed().prefix(maxScripts) {
            guard let data = try? await get(script, transport: transport) else { continue }
            if let key = find(inScript: String(decoding: data, as: UTF8.self)) { return key }
        }
        if let key = find(inHydration: html) { return key }
        throw SourceAccessError.badResponse(.soundcloud, "не нашёл ключ веб-клиента")
    }

    static func get(_ url: URL, transport: HTTPTransport) async throws -> Data {
        let (data, response) = try await transport(SoundCloudSource.request(url))
        try HTTPGet.check((response as? HTTPURLResponse)?.statusCode ?? 0, provider: .soundcloud)
        return data
    }

    /// `<script … src="…">` страницы с хоста `*.sndcdn.com` (https), по порядку страницы.
    static func scriptURLs(html: String) -> [URL] {
        html.matches(of: #/<script[^>]+src="([^"]+)"/#).compactMap { match in
            guard let url = URL(string: String(match.1)), url.scheme == "https",
                  let host = url.host()?.lowercased(), host == "sndcdn.com" || host.hasSuffix(".sndcdn.com")
            else { return nil }
            return url
        }
    }

    /// `client_id:"…"` в JS (то же выражение, что у yt-dlp).
    static func find(inScript script: String) -> String? {
        script.firstMatch(of: #/client_id\s*:\s*"([0-9a-zA-Z]{32})"/#).map { String($0.1) }
    }

    /// Запасной путь: гидрация страницы `{"hydratable":"apiClient","data":{"id":"…"`.
    static func find(inHydration html: String) -> String? {
        html.firstMatch(of: #/"hydratable"\s*:\s*"apiClient"\s*,\s*"data"\s*:\s*\{\s*"id"\s*:\s*"([0-9a-zA-Z]{32})"/#)
            .map { String($0.1) }
    }

    static func isKey(_ text: String) -> Bool {
        text.count == 32 && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }
}
