import Core
import Foundation
import Library

/// Трек для прослушки потоком, без сохранения в библиотеку.
public struct StreamItem: Sendable, Equatable {
    public let id: String            // candidate.id, e.g. "youtube:<videoId>"
    public let title: String
    public let artist: String?
    public let album: String?
    public let durationSeconds: Double?
    /// Длительность точная (dur из ссылки YouTube): по ней поток и кончается. AVPlayer у itag 140 считает ~2× неё
    /// и играл бы тишину дальше. Длительность из поиска (целые секунды) не точная — обрезать по ней нельзя.
    public let durationIsExact: Bool
    public let url: URL
    public let artworkURL: URL?
    /// План 19: Opus этого видео в хранилище байтов; есть — прослушка идёт своим движком.
    public let bytes: ByteSource?

    public init(id: String, title: String, artist: String?, album: String? = nil, durationSeconds: Double?,
                durationIsExact: Bool = false, url: URL, artworkURL: URL?, bytes: ByteSource? = nil) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.durationSeconds = durationSeconds
        self.durationIsExact = durationIsExact
        self.url = url
        self.artworkURL = artworkURL
        self.bytes = bytes
    }

    /// Тот же трек по другой ссылке (ссылка из кэша не сыграла — добыли заново).
    public func with(url: URL, durationSeconds: Double?, durationIsExact: Bool) -> StreamItem {
        StreamItem(id: id, title: title, artist: artist, album: album, durationSeconds: durationSeconds,
                   durationIsExact: durationIsExact, url: url, artworkURL: artworkURL, bytes: bytes)
    }
}

/// Откуда картинка «Сейчас играет»: обложка библиотеки (Covers/<sha>), миниатюра по сети или никакой.
public enum NowPlayingArtwork: Sendable, Equatable {
    case library(sha256: String)
    case remote(URL)
    case none
}

/// Что сейчас играет — трек библиотеки или поток; одно описание для экрана и для экрана блокировки.
public struct NowPlayingInfo: Sendable, Equatable {
    public let id: String
    public let title: String
    public let artist: String?
    public let album: String?
    public let durationSeconds: Double?
    public let artwork: NowPlayingArtwork
    public let isStream: Bool

    public init(id: String, title: String, artist: String?, album: String?, durationSeconds: Double?,
                artwork: NowPlayingArtwork, isStream: Bool) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.durationSeconds = durationSeconds
        self.artwork = artwork
        self.isStream = isStream
    }

    /// durationSeconds — длительность по файлу (движок, план 10b); nil — из библиотеки.
    init(track: LibraryTrack, durationSeconds: Double? = nil) {
        self.init(id: track.id, title: track.title, artist: track.artistName, album: track.albumTitle,
                  durationSeconds: durationSeconds ?? Double(track.durationMs) / 1_000,
                  artwork: track.coverSHA256.map { .library(sha256: $0) } ?? .none, isStream: false)
    }

    init(stream: StreamItem) {
        self.init(id: stream.id, title: stream.title, artist: stream.artist, album: stream.album,
                  durationSeconds: stream.durationSeconds, artwork: stream.artworkURL.map { .remote($0) } ?? .none,
                  isStream: true)
    }
}
