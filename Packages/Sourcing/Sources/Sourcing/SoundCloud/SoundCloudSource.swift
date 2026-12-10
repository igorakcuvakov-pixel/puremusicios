import Foundation
import Core

/// SoundCloud как `OfferSource` (план 30): публичный веб-API v2 с `client_id` веб-клиента (`SoundCloudClientID`), без
/// входа, без cookie, `User-Agent: Plastinka`.
/// - Поиск — `/search/tracks`; строк нет у SNIP (отрывок, целиком — Go+), BLOCK, отрывков по длительности и у треков
///   без годного варианта.
/// - Файл — карточка трека → лучший незашифрованный вариант (`SoundCloudStreams.forSaving`, сегодня AAC 160 по HLS) →
///   ссылка (`client_id`, `track_authorization`) → у HLS плейлист: части (init + сегменты) в `ResolvedStream.parts`,
///   сумма `#EXTINF` сверяется с треком до загрузки. Длительность трека целиком — в `durationSeconds`: `DownloadQueue`
///   сверит с ней упакованный файл. Расшифровки нет.
/// - Поток — тот же путь, ссылка (плейлист HLS или MP3) отдаётся AVPlayer'у.
/// - 401/403 API → ключ обновляется один раз и операция повторяется целиком; второй отказ — `rejected`.
/// Ссылки с ключом и подписью наружу (ошибки, журнал) не уходят: `URLError` пересоздаётся без `userInfo`.
public struct SoundCloudSource: OfferSource {
    public var provider: Provider { .soundcloud }
    public static let api = URL(string: "https://api-v2.soundcloud.com")!
    static let maxOffers = 10
    /// Просим больше, чем показываем: SNIP и BLOCK отбрасываются.
    static let searchLimit = 20
    /// Сумма `#EXTINF` и длительность трека расходятся не больше (у полного трека — доли секунды).
    static let playlistSlackSeconds = 3.0

    let clientID: SoundCloudClientID
    let transport: HTTPTransport

    public init(clientID: SoundCloudClientID = SoundCloudClientID(), transport: @escaping HTTPTransport = HTTPGet.urlSession) {
        self.clientID = clientID
        self.transport = transport
    }

    // MARK: - Поиск

    public func searchOffers(_ query: String) async throws -> [SourceOffer] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }
        return try await withKey { key in
            let object = try await self.json(path: "search/tracks", query: [
                URLQueryItem(name: "q", value: text),
                URLQueryItem(name: "limit", value: String(Self.searchLimit)),
                URLQueryItem(name: "offset", value: "0"),
                URLQueryItem(name: "linked_partitioning", value: "1"),
            ], key: key)
            guard let object = object as? [String: Any] else {
                throw SourceAccessError.badResponse(.soundcloud, "поиск не разобрался")
            }
            let items = object["collection"] as? [[String: Any]] ?? []
            let tracks = items.filter { (JSONField.string($0["kind"]) ?? "track") == "track" }.compactMap(SoundCloudTrack.parse)
            return Array(tracks.compactMap(Self.offer).prefix(Self.maxOffers))
        }
    }

    /// Строка трека: только полный, не закрытый и с годным для сохранения вариантом.
    static func offer(_ track: SoundCloudTrack) -> SourceOffer? {
        guard !track.isBlocked, track.streamable, !track.isPreviewOnly,
              let save = SoundCloudStreams.forSaving(track.transcodings) else { return nil }
        return SourceOffer(candidate: Candidate(soundcloud: track), saveQuality: save.quality,
                           streamQuality: SoundCloudStreams.forStreaming(track.transcodings)?.quality,
                           uploader: track.uploader)
    }

    // MARK: - Файл и поток

    public func resolve(providerID: String) async throws -> ResolvedStream {
        try await withKey { key in
            let track = try await self.track(providerID, key: key)
            let variant = try Self.usable(track, streaming: false)
            let link = try await self.link(variant.transcoding, track: track, key: key)
            // contentLength nil: StreamFetcher режет на куски параметром googlevideo `range=`, SoundCloud его не знает.
            var stream = ResolvedStream(url: link, source: variant.sourceInfo, formatID: variant.transcoding.preset,
                                        contentLength: nil, durationSeconds: track.expectedSeconds,
                                        fileExtension: variant.fileExtension)
            if variant.isHLS {
                let playlist = try await self.playlist(link)
                try Self.checkLength(playlist.hls, track: track)
                stream.url = playlist.url
                stream.parts = playlist.hls.parts
            }
            return stream
        }
    }

    /// Ссылка для AVPlayer: MP3 по прямой ссылке или HLS-плейлист (проверен: без шифрования, полный).
    public func playableStream(providerID: String) async throws -> PlayableStream {
        try await withKey { key in
            let track = try await self.track(providerID, key: key)
            let variant = try Self.usable(track, streaming: true)
            var url = try await self.link(variant.transcoding, track: track, key: key)
            if variant.isHLS {
                let playlist = try await self.playlist(url)
                try Self.checkLength(playlist.hls, track: track)
                url = playlist.url
            }
            return PlayableStream(url: url, durationSeconds: track.expectedSeconds)
        }
    }

    /// Можно ли брать трек и какой вариант. BLOCK → `regionBlocked`; отрывок → `subscriptionRequired` (Go+);
    /// годного нет → `noUsableAudio` (у прослушки, если сохранить можно, — `notStreamable`).
    static func usable(_ track: SoundCloudTrack, streaming: Bool) throws -> SoundCloudVariant {
        if track.isBlocked { throw SourceAccessError.regionBlocked(.soundcloud) }
        if track.isPreviewOnly { throw SourceAccessError.subscriptionRequired(.soundcloud) }
        if streaming {
            if let variant = SoundCloudStreams.forStreaming(track.transcodings) { return variant }
            if SoundCloudStreams.forSaving(track.transcodings) != nil { throw SourceAccessError.notStreamable(.soundcloud) }
        } else if let variant = SoundCloudStreams.forSaving(track.transcodings) {
            return variant
        }
        throw SourceAccessError.noUsableAudio(.soundcloud)
    }

    /// Сумма `#EXTINF` короче трека — это отрывок: не качаем. Длиннее — непонятный ответ.
    static func checkLength(_ hls: SoundCloudHLS, track: SoundCloudTrack) throws {
        let expected = track.expectedSeconds
        guard hls.seconds > 0, expected > 0, abs(hls.seconds - expected) > playlistSlackSeconds else { return }
        if hls.seconds < expected { throw SourceAccessError.subscriptionRequired(.soundcloud) }
        throw SourceAccessError.badResponse(.soundcloud, "плейлист длиннее трека")
    }

    /// Карточка трека: id — число до «/» в providerID.
    func track(_ providerID: String, key: String) async throws -> SoundCloudTrack {
        let id = String(providerID.prefix { $0 != "/" })
        guard !id.isEmpty, id.allSatisfy(\.isNumber) else { throw SourceAccessError.gone(.soundcloud) }
        guard let item = try await json(path: "tracks/\(id)", query: [], key: key) as? [String: Any],
              let track = SoundCloudTrack.parse(item) else {
            throw SourceAccessError.badResponse(.soundcloud, "карточка трека не разобралась")
        }
        return track
    }

    /// Ссылка на поток варианта: `{"url": …}` по адресу варианта с ключом и `track_authorization`. Ключ уходит только
    /// хосту API SoundCloud.
    func link(_ transcoding: SoundCloudTranscoding, track: SoundCloudTrack, key: String) async throws -> URL {
        guard transcoding.url.scheme == "https", transcoding.url.host()?.lowercased() == Self.api.host() else {
            throw SourceAccessError.badResponse(.soundcloud, "адрес варианта не на SoundCloud")
        }
        var query = [URLQueryItem]()
        if let auth = track.trackAuthorization { query.append(URLQueryItem(name: "track_authorization", value: auth)) }
        guard let object = try await json(transcoding.url, query: query, key: key) as? [String: Any],
              let url = JSONField.string(object["url"]).flatMap(URL.init(string:)), url.scheme == "https" else {
            throw SourceAccessError.badResponse(.soundcloud, "ссылка на поток не разобралась")
        }
        return url
    }

    /// Медиаплейлист (мастер — лучший вариант, один шаг) и его адрес.
    func playlist(_ url: URL) async throws -> (url: URL, hls: SoundCloudHLS) {
        let hls = try SoundCloudHLS.parse(String(decoding: try await body(url), as: UTF8.self), base: url)
        guard hls.isMaster else { return (url, hls) }
        guard let variant = hls.bestVariant else { throw SourceAccessError.noUsableAudio(.soundcloud) }
        let media = try SoundCloudHLS.parse(String(decoding: try await body(variant), as: UTF8.self), base: variant)
        guard !media.isMaster else { throw SourceAccessError.badResponse(.soundcloud, "плейлист не разобрался") }
        return (variant, media)
    }

    // MARK: - Сеть

    /// Ключ отказан (401/403 API): обновить и повторить операцию целиком.
    struct KeyRefused: Error {}

    func withKey<T: Sendable>(_ operation: @Sendable (String) async throws -> T) async throws -> T {
        let key = try await clientID.current()
        do {
            return try await operation(key)
        } catch is KeyRefused {
            let fresh = try await clientID.refresh(stale: key)
            do {
                return try await operation(fresh)
            } catch is KeyRefused {
                throw SourceAccessError.rejected(.soundcloud, "доступ запрещён — ключ веб-клиента не подошёл")
            }
        }
    }

    /// Без cookie, `User-Agent: Plastinka` (SoundCloud его принимает), JSON.
    static func request(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: HTTPGet.timeoutSeconds)
        request.httpShouldHandleCookies = false
        request.setValue("Plastinka", forHTTPHeaderField: "User-Agent")
        return request
    }

    func json(path: String, query: [URLQueryItem], key: String) async throws -> Any {
        try await json(Self.api.appending(path: path), query: query, key: key)
    }

    /// JSON API с ключом. 401/403 → `KeyRefused`; прочие статусы — `HTTPGet.check`.
    func json(_ url: URL, query: [URLQueryItem], key: String) async throws -> Any {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw SourceAccessError.badResponse(.soundcloud, "адрес не разобрался")
        }
        components.queryItems = (components.queryItems ?? []) + query + [URLQueryItem(name: "client_id", value: key)]
        guard let full = components.url else { throw SourceAccessError.badResponse(.soundcloud, "адрес не разобрался") }
        var request = Self.request(full)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, status) = try await send(request)
        if status == 401 || status == 403 { throw KeyRefused() }
        try HTTPGet.check(status, provider: .soundcloud)
        guard let object = try? JSONSerialization.jsonObject(with: data) else {
            throw SourceAccessError.badResponse(.soundcloud, "ответ не разобрался")
        }
        return object
    }

    /// Тело 2xx без ключа (плейлист на CDN: ссылку авторизует подпись).
    func body(_ url: URL) async throws -> Data {
        let (data, status) = try await send(Self.request(url))
        try HTTPGet.check(status, provider: .soundcloud)
        return data
    }

    /// В ссылках ключ и подпись: `URLError` — только с кодом.
    func send(_ request: URLRequest) async throws -> (Data, Int) {
        do {
            let (data, response) = try await transport(request)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        } catch let error as URLError {
            throw URLError(error.code)
        }
    }
}
