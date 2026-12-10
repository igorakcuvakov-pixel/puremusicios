import Foundation
import Observation
import Library
import Sourcing

/// Строки корня «Моё» (план 16, решение 11): каждая открывает свой экран в стеке «Моё».
public enum MineRow: String, CaseIterable, Identifiable, Hashable, Sendable {
    case liked, playlists, artists, albums, tracks

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .liked: "Мне нравится"
        case .playlists: "Плейлисты"
        case .artists: "Исполнители"
        case .albums: "Альбомы"
        case .tracks: "Треки"
        }
    }

    public var systemImage: String {
        switch self {
        case .liked: "heart.fill"
        case .playlists: "music.note.list"
        case .artists: "music.mic"
        case .albums: "square.stack"
        case .tracks: "music.note"
        }
    }
}

/// Плитка «Недавно добавленных»: альбом (дата — последний добавленный трек) или трек вне альбома.
public enum RecentItem: Identifiable, Equatable, Sendable {
    case album(LibraryAlbum)
    case track(LibraryTrack)

    public var id: String {
        switch self {
        case .album(let album): "album:\(album.id)"
        case .track(let track): "track:\(track.id)"
        }
    }

    var addedAt: String {
        switch self {
        case .album(let album): album.lastAddedAt
        case .track(let track): track.createdAt
        }
    }
}

/// Год и browseID альбома библиотеки, узнанные на страницах YouTube Music.
public struct AlbumAnnotation: Equatable, Sendable {
    public var albumID: String
    public var browseID: String?
    public var year: Int?

    public init(albumID: String, browseID: String?, year: Int?) {
        self.albumID = albumID
        self.browseID = browseID
        self.year = year
    }
}

/// «Моё»: «Недавно добавленные» и локальные альбомы.
@MainActor @Observable
public final class MineModel {
    public init() {}

    /// Подпись под обложкой в сетке: «Radiohead · 1997».
    public nonisolated static func caption(_ album: LibraryAlbum) -> String {
        [album.artistName ?? "Неизвестный исполнитель", album.year.map(String.init)]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    /// «Недавно добавленные»: альбомы и треки вне альбомов вперемешку, новые первыми, не больше limit.
    /// Трек альбома библиотеки — внутри плитки альбома. Даты равны — альбомы раньше, дальше прежний порядок.
    public nonisolated static func recent(albums: [LibraryAlbum], tracks: [LibraryTrack], limit: Int = 12) -> [RecentItem] {
        let albumIDs = Set(albums.map(\.id))
        let loose = tracks.filter { track in track.albumID.map { !albumIDs.contains($0) } ?? true }
        let items = albums.map(RecentItem.album) + loose.map(RecentItem.track)
        return items.enumerated()
            .sorted { lhs, rhs in
                lhs.element.addedAt == rhs.element.addedAt ? lhs.offset < rhs.offset
                                                           : lhs.element.addedAt > rhs.element.addedAt
            }
            .prefix(limit)
            .map(\.element)
    }

    /// Под названием локальной страницы альбома: «1997 · 3 трека · 16 мин» — год, скачанные треки, их длительность.
    public nonisolated static func summary(_ album: LibraryAlbum) -> String {
        [album.year.map(String.init), Formatting.trackCount(album.trackCount),
         Formatting.albumLength(album.totalDurationMs / 1000)]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    /// Треки альбома из библиотеки в порядке скачивания (у «Скачать альбом» он совпадает с треклистом).
    public nonisolated static func tracks(of album: LibraryAlbum, in library: [LibraryTrack]) -> [LibraryTrack] {
        library.enumerated()
            .filter { $0.element.albumID == album.id }
            .sorted { ($0.element.createdAt, -$0.offset) < ($1.element.createdAt, -$1.offset) }
            .map(\.element)
    }

    /// Страница альбома из «Моё» не загрузилась — показываем скачанные треки и честную строку почему.
    /// Пока грузится или загрузилась — nil.
    public nonisolated static func fallbackNotice(_ state: AlbumModel.State, offline: Bool) -> String? {
        let tail = " — показаны только скачанные треки"
        switch state {
        case .loading, .loaded: return nil
        case .notFound: return "Альбом не найден на YouTube Music" + tail
        case .failed(let message): return (offline ? "Нет связи" : message) + tail
        }
    }

    /// Альбомы библиотеки, которым релизы YouTube Music (страница альбома, дискография исполнителя) дают недостающие
    /// browseID и год. Совпадение — browseID или нормализованные название и исполнитель. Известное не трогаем.
    public nonisolated static func annotations(for albums: [LibraryAlbum], from refs: [AlbumRef]) -> [AlbumAnnotation] {
        albums.compactMap { album in
            guard album.browseID == nil || album.year == nil else { return nil }
            let title = TitleMatching.normalized(album.title)
            let match = refs.first { $0.browseID == album.browseID }
                ?? refs.first { ref in
                    TitleMatching.normalized(ref.title) == title && TitleMatching.sameArtist(ref.artist, album.artistName)
                }
            guard let match else { return nil }
            let browseID = album.browseID == nil ? match.browseID : nil
            let year = album.year == nil ? match.year : nil
            guard browseID != nil || year != nil else { return nil }
            return AlbumAnnotation(albumID: album.id, browseID: browseID, year: year)
        }
    }
}
