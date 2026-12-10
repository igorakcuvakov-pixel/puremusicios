import Foundation
import Core

/// Что ищем в LRCLIB: трек, как он назван у нас.
public struct LyricsQuery: Equatable, Sendable {
    public var title: String
    public var artist: String?
    public var album: String?
    public var durationSeconds: Double?

    public init(title: String, artist: String?, album: String?, durationSeconds: Double?) {
        self.title = title
        self.artist = artist
        self.album = album
        self.durationSeconds = durationSeconds
    }
}

/// Сбой LRCLIB с причиной по-русски. «Нет текста» — не ошибка, а `LyricsRecord.notFound`.
/// «Нет сети» и отмена приходят как `URLError`: слова для них — у `ErrorText.lyrics`.
public enum LyricsError: Error, Equatable, Sendable, LocalizedError {
    /// Сетевой сбой (таймаут, хост не найден, связь оборвалась).
    case unreachable
    /// 5xx.
    case unavailable(Int)
    /// 4xx, кроме 404: причина со строчной буквы.
    case rejected(String)
    /// Ответ не разобрать или неожиданный статус.
    case badResponse(String)

    public var messageRU: String {
        switch self {
        case .unreachable: "LRCLIB не отвечает — проверь сеть"
        case .unavailable(let status): "LRCLIB временно недоступен (HTTP \(status)) — попробуй позже"
        case .rejected(let why): "LRCLIB отказал: \(why)"
        case .badResponse(let why): "LRCLIB ответил непонятно: \(why)"
        }
    }

    public var errorDescription: String? { messageRU }
}

/// Тексты песен из LRCLIB (lrclib.net): открытая база, без ключа (план 13, решения 1–2).
/// Запросы — без cookie, с User-Agent «Plastinka»; уходят только название, исполнитель, альбом и длительность.
/// Сначала точный `/api/get`; не нашлось — `/api/search` по названию без приписок и первому исполнителю, из ответа — `best`.
public struct LRCLIB: Sendable {
    public static let base = URL(string: "https://lrclib.net/api/")!
    /// LRCLIB просит приложения представляться; ни версии, ни устройства, ни личных данных.
    public static let userAgent = "Plastinka"
    /// Насколько длительность записи LRCLIB может отличаться от нашей, чтобы считаться той же песней.
    public static let durationTolerance: Double = 5

    let transport: HTTPTransport

    public init(transport: @escaping HTTPTransport = HTTPGet.urlSession) {
        self.transport = transport
    }

    /// Текст трека: запись LRCLIB или `.notFound`. Сбой — `LyricsError`; «нет сети» и отмена — `URLError` как есть.
    public func lyrics(for query: LyricsQuery) async throws -> LyricsRecord {
        do {
            if let artist = query.artist, !artist.isEmpty, let found = try await exact(query), found.kind != nil {
                return found.record
            }
            let found = try await search(query)
            return Self.best(found, durationSeconds: query.durationSeconds)?.record ?? .notFound
        } catch {
            throw Self.surface(error)
        }
    }

    // MARK: - Запросы

    /// `/api/get`: запись или nil (404).
    func exact(_ query: LyricsQuery) async throws -> Record? {
        guard let url = Self.getURL(query) else { return nil }
        let (data, status) = try await HTTPGet.fetch(url, userAgent: Self.userAgent, transport: transport)
        if status == 404 { return nil }
        try Self.check(status)
        return try Self.decode(Record.self, from: data)
    }

    /// `/api/search`: записи как есть (404 — пусто).
    func search(_ query: LyricsQuery) async throws -> [Record] {
        guard let url = Self.searchURL(query) else { return [] }
        let (data, status) = try await HTTPGet.fetch(url, userAgent: Self.userAgent, transport: transport)
        if status == 404 { return [] }
        try Self.check(status)
        return try Self.decode([Record].self, from: data)
    }

    /// Запись LRCLIB (лишние поля, вроде `lyricsfile`, не читаются).
    struct Record: Decodable, Equatable, Sendable {
        var id: Int
        var trackName: String?
        var artistName: String?
        var duration: Double?
        var instrumental: Bool?
        var plainLyrics: String?
        var syncedLyrics: String?

        var record: LyricsRecord {
            LyricsRecord(lrclibID: id, synced: syncedLyrics, plain: plainLyrics, instrumental: instrumental ?? false)
        }

        /// 0 — синхронный текст, 1 — только простой, 2 — «инструментал»; nil — ни слов, ни отметки (не годится).
        var kind: Int? {
            switch record.content {
            case .synced: 0
            case .plain: 1
            case .instrumental: 2
            case .notFound: nil
            }
        }
    }

    // MARK: - Разбор и выбор

    /// Решение 2: годятся записи не дальше `durationTolerance` (неизвестная длительность — все); среди них — лучший вид,
    /// затем ближе по длительности, затем порядок ответа.
    static func best(_ records: [Record], durationSeconds: Double?) -> Record? {
        let ranked = records.enumerated().compactMap { index, record -> (kind: Int, gap: Double, index: Int, record: Record)? in
            guard let kind = record.kind else { return nil }
            var gap = 0.0
            if let durationSeconds, let duration = record.duration {
                gap = abs(duration - durationSeconds)
                guard gap <= durationTolerance else { return nil }
            }
            return (kind, gap, index, record)
        }
        return ranked.min { ($0.kind, $0.gap, $0.index) < ($1.kind, $1.gap, $1.index) }?.record
    }

    static func getURL(_ query: LyricsQuery) -> URL? {
        var items = [("track_name", query.title), ("artist_name", query.artist ?? "")]
        if let album = query.album, !album.isEmpty { items.append(("album_name", album)) }
        if let duration = durationText(query.durationSeconds) { items.append(("duration", duration)) }
        return url("get", items)
    }

    static func searchURL(_ query: LyricsQuery) -> URL? {
        var items = [("track_name", searchTitle(query.title))]
        if let artist = query.artist.flatMap({ ArtistCredit.split($0).first }) { items.append(("artist_name", artist)) }
        return url("search", items)
    }

    static func url(_ path: String, _ items: [(String, String)]) -> URL? {
        guard var components = URLComponents(url: base.appending(path: path), resolvingAgainstBaseURL: false) else {
            return nil
        }
        components.queryItems = items.map { URLQueryItem(name: $0.0, value: $0.1) }
        // URLComponents оставляет «+» как есть, а сервер читает его как пробел: «Me + You» уехало бы в «Me   You».
        let encoded = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        components.percentEncodedQuery = encoded
        return components.url
    }

    /// Длительность для `/api/get`: целые секунды в 1…3600 (так требует API); иначе параметр не шлётся.
    static func durationText(_ seconds: Double?) -> String? {
        guard let seconds, seconds.isFinite else { return nil }
        let rounded = Int(seconds.rounded())
        return (1...3_600).contains(rounded) ? String(rounded) : nil
    }

    /// Название без приписок YouTube: «(Remastered 2011)», «[Official Video]», хвост после « - ».
    /// От названия ничего не осталось — как было.
    static func searchTitle(_ title: String) -> String {
        var cleaned = title.replacing(#/\s*[(\[][^)\]]*[)\]]/#, with: "")
        if let dash = cleaned.range(of: " - ") { cleaned = String(cleaned[..<dash.lowerBound]) }
        cleaned = cleaned.trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? title : cleaned
    }

    /// 2xx — ничего; 429 и прочие 4xx — rejected; 5xx — unavailable. 404 разбирают вызывающие.
    static func check(_ status: Int) throws {
        switch status {
        case 200...299: return
        case 429: throw LyricsError.rejected("слишком много запросов — попробуй позже")
        case 400...499: throw LyricsError.rejected("HTTP \(status)")
        case 500...599: throw LyricsError.unavailable(status)
        default: throw LyricsError.badResponse("HTTP \(status)")
        }
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw LyricsError.badResponse("ответ не разобрался")
        }
    }

    /// Сетевой сбой → `unreachable`; «нет сети» и отмена — как есть (их слова — у `ErrorText.lyrics`).
    static func surface(_ error: Error) -> Error {
        guard let urlError = error as? URLError else { return error }
        switch urlError.code {
        case .cancelled, .notConnectedToInternet, .dataNotAllowed: return error
        default: return LyricsError.unreachable
        }
    }
}
