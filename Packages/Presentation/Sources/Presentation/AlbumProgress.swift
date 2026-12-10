import Foundation
import Downloader
import Library
import Sourcing

/// Ход альбома (или любой группы треков): «Скачано N из M», «Альбом скачан», полоса хода, «Остановить».
public struct AlbumProgress: Equatable, Sendable {
    /// Что делает главная кнопка: скачать недостающее, остановить идущее или ничего (всё скачано).
    public enum Action: Equatable, Sendable {
        case download, stop, complete
    }

    /// Треки, которые есть на YouTube (их можно скачать); «нет на YouTube» не считаются.
    public var total = 0
    public var saved = 0
    public var active = 0
    public var failed = 0
    public var stopped = 0
    /// Треков нет на YouTube.
    public var unavailable = 0
    /// Доля для полосы хода: скачанные целиком, идущие — по этапу.
    public var fraction = 0.0

    public var isComplete: Bool { total > 0 && saved == total }

    public var action: Action {
        if active > 0 { return .stop }
        return isComplete ? .complete : .download
    }

    /// saved — трек уже в библиотеке (тем же видео или тем же названием, см. LibraryMatch, или только что сохранён);
    /// status — состояние его сохранения.
    public init(tracks: [AlbumTrack], saved: (AlbumTrack) -> Bool, status: (Candidate) -> SaveStatus?) {
        var done = 0.0
        for track in tracks {
            guard let candidate = track.candidate else {
                unavailable += 1
                continue
            }
            total += 1
            if saved(track) {
                self.saved += 1
                done += 1
                continue
            }
            switch status(candidate) {
            case .active(let state):
                active += 1
                done += Self.fraction(state) ?? 0
            case .failed:
                failed += 1
            case .stopped:
                stopped += 1
            case .done, nil:
                break
            }
        }
        fraction = total > 0 ? min(1, done / Double(total)) : 0
    }

    /// Что поставить по «Скачать альбом»: есть на YouTube, не скачан и не идёт — в порядке треклиста.
    public static func missing(_ tracks: [AlbumTrack], saved: (AlbumTrack) -> Bool,
                               status: (Candidate) -> SaveStatus?) -> [Candidate] {
        tracks.compactMap { track in
            guard let candidate = track.candidate, !saved(track), status(candidate)?.isActive != true else { return nil }
            return candidate
        }
    }

    /// Доля готовности трека для кольца и полосы: загрузка — основная часть, упаковка — хвост. Не идёт — nil.
    public static func fraction(_ state: DownloadState) -> Double? {
        switch state {
        case .queued: 0
        case .resolving: 0.02
        case .downloading(let received, let total?) where total > 0:
            0.05 + 0.85 * min(1, Double(received) / Double(total))
        case .downloading: 0.05
        case .packing: 0.93
        case .done: 1
        case .failed, .cancelled: nil
        }
    }
}

/// Какие треки страницы альбома уже лежат в библиотеке.
public enum LibraryMatch {
    /// По номеру трека: тот же videoId, иначе то же нормализованное название в альбоме библиотеки с тем же названием
    /// и исполнителем (трек скачан раньше из поиска другим видео — клип, ремастер).
    public static func tracks(for album: AlbumDetails, in library: [LibraryTrack]) -> [Int: LibraryTrack] {
        let byKey = Dictionary(library.map { ($0.sourceKey, $0) }, uniquingKeysWith: { first, _ in first })
        let albumTitle = TitleMatching.normalized(album.ref.title)
        let albumArtist: String? = album.artist
        let sameAlbum = library.filter { track in
            track.albumTitle.map(TitleMatching.normalized) == albumTitle
                && TitleMatching.sameArtist(track.artistName, albumArtist ?? album.ref.artist)
        }
        let byTitle = Dictionary(sameAlbum.map { (TitleMatching.normalized($0.title), $0) },
                                 uniquingKeysWith: { first, _ in first })
        var result: [Int: LibraryTrack] = [:]
        for track in album.tracks {
            if let candidate = track.candidate, let saved = byKey[candidate.id] {
                result[track.number] = saved
            } else if let saved = byTitle[TitleMatching.normalized(track.title)] {
                result[track.number] = saved
            }
        }
        return result
    }
}
