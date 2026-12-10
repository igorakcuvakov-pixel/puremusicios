import Foundation
import Core

/// Результат поиска у источника (§3.2 спеки).
public struct Candidate: Equatable, Hashable, Sendable, Identifiable {
    public var provider: Provider
    public var providerID: String
    public var title: String
    public var artist: String?
    public var album: String?
    public var durationSeconds: Int?
    public var thumbnailURL: URL?
    /// Альбом YouTube Music (MPREb_…), если известен: из строки песни, подсказки или треклиста.
    public var albumBrowseID: String?
    /// Исполнители по отдельности, каждый со своим каналом (UC…) — из кусков строки YouTube Music (план 16).
    /// Пусто — источник не сказал (старые треки, другие источники): тогда делится строка `artist`.
    public var artists: [ArtistCredit]
    /// Что источник сам сказал о цензуре (значок «E» YouTube Music, `contentWarning` Яндекса, `explicit` лейбла
    /// SoundCloud); nil — молчит. Для «Скачать из другого источника…»: пометки «без цензуры» / «цензура?».
    public var contentMark: ContentMark?

    public init(provider: Provider, providerID: String, title: String, artist: String?, album: String?,
                durationSeconds: Int?, thumbnailURL: URL?, albumBrowseID: String? = nil,
                artists: [ArtistCredit] = [], contentMark: ContentMark? = nil) {
        self.provider = provider
        self.providerID = providerID
        self.title = title
        self.artist = artist
        self.album = album
        self.durationSeconds = durationSeconds
        self.thumbnailURL = thumbnailURL
        self.albumBrowseID = albumBrowseID
        self.artists = artists
        self.contentMark = contentMark
    }

    /// "<provider>:<providerID>" — тот же ключ, что `LibraryTrack.sourceKey` (план 02, задача 4).
    public var id: String { "\(provider.rawValue):\(providerID)" }
}

/// Пометка источника о цензуре: `explicit` — трек помечен «E» (без цензуры), `clean` — помечен чистой версией.
public enum ContentMark: String, Equatable, Hashable, Sendable {
    case explicit, clean
}

/// Поток, готовый к загрузке: прямая ссылка и что в ней лежит.
public struct ResolvedStream: Equatable, Sendable {
    public var url: URL
    public var source: SourceInfo
    /// Формат у источника: у YouTube — itag ("251", "140").
    public var formatID: String
    /// Точный размер файла, если источник его сообщает (у YouTube — параметр clen).
    public var contentLength: Int64?
    /// Длительность по данным источника (у YouTube — параметр dur), для проверки целостности.
    public var durationSeconds: Double?
    /// Расширение сырого файла в staging: "webm", "m4a".
    public var fileExtension: String
    /// План 30: файл по частям (HLS SoundCloud: init-сегмент и сегменты по порядку) — склеиваются подряд в один файл;
    /// nil — один файл по `url`. `url` тогда — сам плейлист (для журнала и прослушки).
    public var parts: [URL]?
    /// Чем добыта ссылка (для журнала); nil — источник не сообщает.
    public var resolvePath: ResolveLog.Path?
    /// Почему не сработал быстрый путь («status-LOGIN_REQUIRED», «probe-403»…).
    public var fallbackReason: String?
    /// План 19: запись общего хранилища байтов (Opus 251/250 с clen); nil — качать прежним `StreamFetcher`.
    public var bytes: ByteSource?
    /// Источник отдал ДРУГОЙ выпуск той же записи (Яндекс: у запрошенного нет прав — сборник, сингл): его id у источника.
    /// Паспорт трека пишет его; nil — тот же id, что просили.
    public var substitutedProviderID: String?

    public init(url: URL, source: SourceInfo, formatID: String, contentLength: Int64?, durationSeconds: Double?,
                fileExtension: String) {
        self.url = url
        self.source = source
        self.formatID = formatID
        self.contentLength = contentLength
        self.durationSeconds = durationSeconds
        self.fileExtension = fileExtension
    }
}

public enum SourceError: Error, Equatable, Sendable {
    /// YouTubeKit не извлёк потоки: YouTube изменил защиту, видео недоступно и т. п.
    case youtubeExtraction(String)
    /// YouTube не пускает эту сеть: проверка «вы не бот» (LOGIN_REQUIRED) или 429. Не сбой извлечения: обновление
    /// YouTubeKit не поможет, другая сеть или время — да. Фолбэк на YouTubeKit в этом случае не запускается.
    case youtubeBlocked
    /// Нет ни itag 251, ни itag 140.
    case youtubeNoAudioStream
    /// Поиск вернул не 2xx или непонятный ответ.
    case searchFailed(String)
}

/// Источник музыки (§3.2 спеки).
/// Отступление от спеки: resolve принимает providerID. Паспорт (кодек, kbps) известен только после resolve;
/// перекачка по паспорту — `resolve(providerID: passport.providerID)`.
public protocol MusicSource: Sendable {
    var provider: Provider { get }
    /// Не больше 10 результатов.
    func search(_ query: String) async throws -> [Candidate]
    /// Прямой поток. Вызывать прямо перед загрузкой: ссылки YouTube живут около 6 ч.
    func resolve(providerID: String) async throws -> ResolvedStream
}

/// Артист из подсказок («Лучшие совпадения»).
public struct SuggestedArtist: Equatable, Hashable, Sendable {
    public var name: String
    /// Канал артиста YouTube Music (UC…).
    public var browseID: String
    public var thumbnailURL: URL?

    public init(name: String, browseID: String, thumbnailURL: URL?) {
        self.name = name
        self.browseID = browseID
        self.thumbnailURL = thumbnailURL
    }
}

/// «Лучшие совпадения» к началу запроса: артист, альбомы и треки в порядке YouTube Music
/// (композиции раньше клипов). Длительности у треков подсказок нет.
public struct TrackSuggestions: Equatable, Sendable {
    public var artist: SuggestedArtist?
    public var albums: [AlbumRef]
    public var tracks: [Candidate]

    public static let empty = TrackSuggestions(artist: nil, albums: [], tracks: [])

    public init(artist: SuggestedArtist?, albums: [AlbumRef], tracks: [Candidate]) {
        self.artist = artist
        self.albums = albums
        self.tracks = tracks
    }
}

/// Подсказки к началу запроса, пока пользователь печатает.
public protocol SuggestionSource: Sendable {
    /// «Лучшие совпадения» YouTube Music к началу запроса (как в официальном приложении).
    /// Пробел в конце значим: «слово закончено».
    func suggestions(for prefix: String) async throws -> TrackSuggestions
}

/// Поток для прослушки без сохранения.
public struct PlayableStream: Sendable, Equatable {
    public let url: URL               // прямой googlevideo URL, AVPlayer играет его как есть
    /// Длительность по данным YouTube (параметр dur ссылки) — точная; AVPlayer у itag 140 сообщает ~2× неё.
    public let durationSeconds: Double?
    /// Ссылка из кэша: не сыграла — `forgetStream` и добыть заново (403 после смены IP, срок вышел).
    public var fromCache = false
    /// План 19: Opus этого же видео для своего движка (251/250); nil — играть только AVPlayer'ом (`url`, itag 140).
    public var bytes: ByteSource?

    public init(url: URL, durationSeconds: Double?) {
        self.url = url
        self.durationSeconds = durationSeconds
    }
}

/// Источник, который умеет дать поток для прослушки.
public protocol StreamingSource: Sendable {
    /// Поток для прослушки без сохранения: AAC/MP4 (itag 140) — AVPlayer не играет WebM/Opus.
    /// Нет AAC-дорожки → SourceError.youtubeNoAudioStream. Сетевые сбои — URLError (→ «проверь сеть или VPN»).
    func playableStream(providerID: String) async throws -> PlayableStream
}

/// Пре-резолв ссылки потока для прослушки (верхние результаты поиска, пока пользователь смотрит на них): только
/// ссылки, без медиа и без медленного пути (разрешено автором 2026-12-06, спека §8). Тап потом берёт ссылку из кэша.
/// Ошибки не бросает: не вышло — тап добудет ссылку сам.
public protocol StreamPrefetcher: Sendable {
    func prefetchStream(providerID: String) async
    /// План 19: ссылка и первый кусок (голова WebM + Cues + ≈ 4 с звука) в хранилище байтов — тап по строке
    /// стартует с локальных байт. Ошибок не бросает.
    func prefetchHead(providerID: String) async
}

extension StreamPrefetcher {
    /// Без хранилища байтов — только ссылка.
    public func prefetchHead(providerID: String) async {
        await prefetchStream(providerID: providerID)
    }
}

/// Источник, который открывает ссылки: трек по id видео и альбом по альбомному плейлисту.
public protocol LinkSource: Sendable {
    /// Трек по id видео (название, артист, альбом, длительность, обложка). Видео нет или недоступно → nil.
    func track(videoID: String) async throws -> Candidate?
    /// Альбом (browseID MPREb_…) альбомного плейлиста (OLAK5uy_…); не нашёлся → nil.
    func albumBrowseID(playlistID: String) async throws -> String?
}
