import AVFoundation
import Foundation

/// Название, артист, альбом и картинка файла пользователя: теги (ID3, iTunes, Vorbis comment) или имя файла.
public struct ImportTags: Equatable, Sendable {
    public var title: String
    public var artist: String?
    public var album: String?
    /// Картинка из тегов как есть (станет обложкой с cover.source = file).
    public var artwork: Data?

    public init(title: String, artist: String?, album: String?, artwork: Data?) {
        self.title = title
        self.artist = artist
        self.album = album
        self.artwork = artwork
    }

    /// Теги через AVURLAsset (commonMetadata). Нет названия — название и артист из имени файла.
    public static func read(_ url: URL, originalName: String) async -> ImportTags {
        let fromName = fromFileName(originalName)
        guard let items = try? await AVURLAsset(url: url).load(.commonMetadata) else { return fromName }
        let wanted: [AVMetadataKey] = [.commonKeyTitle, .commonKeyArtist, .commonKeyAlbumName]
        var text: [AVMetadataKey: String] = [:]
        var artwork: Data?
        for item in items {
            guard let key = item.commonKey else { continue }
            if key == .commonKeyArtwork {
                if artwork == nil, let data = try? await item.load(.dataValue) { artwork = data }
                continue
            }
            // `try?` сплющивает String? из load(.stringValue): loaded — уже String.
            guard wanted.contains(key), text[key] == nil, let loaded = try? await item.load(.stringValue) else { continue }
            let value = loaded.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { continue }
            text[key] = value
        }
        guard let title = text[.commonKeyTitle] else {
            return ImportTags(title: fromName.title, artist: text[.commonKeyArtist] ?? fromName.artist,
                              album: text[.commonKeyAlbumName], artwork: artwork)
        }
        return ImportTags(title: title, artist: text[.commonKeyArtist], album: text[.commonKeyAlbumName], artwork: artwork)
    }

    /// «Кино - Группа крови.flac» → артист «Кино», название «Группа крови»; без « - » — всё имя названием;
    /// пустое — «Без названия».
    public static func fromFileName(_ name: String) -> ImportTags {
        let stem = (name as NSString).deletingPathExtension.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = stem.components(separatedBy: " - ")
        if parts.count >= 2 {
            let artist = parts[0].trimmingCharacters(in: .whitespaces)
            let title = parts.dropFirst().joined(separator: " - ").trimmingCharacters(in: .whitespaces)
            if !artist.isEmpty, !title.isEmpty { return ImportTags(title: title, artist: artist, album: nil, artwork: nil) }
        }
        return ImportTags(title: stem.isEmpty ? "Без названия" : stem, artist: nil, album: nil, artwork: nil)
    }
}
