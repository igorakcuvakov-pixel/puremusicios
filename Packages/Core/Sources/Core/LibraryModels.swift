import Foundation

/// Как получен файл версии (file_version.mode).
public enum PackMode: String, Codable, Sendable {
    case remux, passthrough, encode
}

/// Откуда обложка (cover.source, §4.4). youtube_frame — кадр или миниатюра YouTube (в плане 02 — миниатюра YouTube Music).
public enum CoverSource: String, Codable, Sendable {
    case itunes, deezer, musicbrainz, discogs, bandcamp
    case youtubeFrame = "youtube_frame"
    case web, photos, file
    /// План 06: миниатюра элемента Internet Archive и обложка Jamendo.
    case archive, jamendo
    /// Миксапы: коллаж из обложек источников рендера.
    case collage
    /// План 29: обложка каталога Яндекс Музыки (avatars.yandex.net).
    case yandex
    /// План 30: обложка трека SoundCloud (i1.sndcdn.com).
    case soundcloud
}

/// Обложка, уже записанная на диск CoverStore: Covers/<sha256>.heic и <sha256>_t.heic.
public struct CoverRecord: Equatable, Sendable {
    public var sha256: String
    public var source: CoverSource
    public var width: Int
    public var height: Int
    /// Средний цвет обложки "#rrggbb" — подложка стиля B.
    public var tintHex: String

    public init(sha256: String, source: CoverSource, width: Int, height: Int, tintHex: String) {
        self.sha256 = sha256
        self.source = source
        self.width = width
        self.height = height
        self.tintHex = tintHex
    }
}
