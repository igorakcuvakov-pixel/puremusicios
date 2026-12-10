import Foundation
import Core

/// Кандидат метаданных из открытого каталога (iTunes, MusicBrainz, Deezer).
public struct MetaCandidate: Equatable, Sendable, Identifiable {
    /// .itunes / .musicbrainz / .deezer — он же источник обложки.
    public var source: CoverSource
    public var title: String
    public var artist: String
    public var album: String?
    public var year: Int?
    public var durationSeconds: Int?
    /// Обложка уже в большом размере (iTunes 3000 px, Deezer 1000 px, Cover Art Archive 1200 px).
    public var coverURL: URL?
    /// Та же обложка маленькой (250–300 px) — для ленты в шторке.
    public var coverPreviewURL: URL?

    public init(source: CoverSource, title: String, artist: String, album: String?, year: Int?,
                durationSeconds: Int?, coverURL: URL?, coverPreviewURL: URL? = nil) {
        self.source = source
        self.title = title
        self.artist = artist
        self.album = album
        self.year = year
        self.durationSeconds = durationSeconds
        self.coverURL = coverURL
        self.coverPreviewURL = coverPreviewURL
    }

    public var id: String { "\(source.rawValue):\(artist)|\(title)|\(album ?? "")" }
}

/// Вариант обложки для шторки «Обложка».
public struct CoverOption: Equatable, Sendable, Identifiable {
    public var source: CoverSource
    /// Маленькая картинка для сетки.
    public var previewURL: URL
    /// Большая — её и скачиваем при выборе.
    public var fullURL: URL
    /// Подпись под картинкой: альбом и артист, как их назвал источник.
    public var caption: String

    public init(source: CoverSource, previewURL: URL, fullURL: URL, caption: String) {
        self.source = source
        self.previewURL = previewURL
        self.fullURL = fullURL
        self.caption = caption
    }

    public var id: String { "\(source.rawValue):\(fullURL.absoluteString)" }
}
