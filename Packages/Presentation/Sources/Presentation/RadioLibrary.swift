import Foundation
import Core
import Library
import Sourcing

/// Библиотека глазами радио (план 14): строка волны, которая уже скачана, играет файлом. Совпадение — ключ
/// библиотеки строки (свой id или цель псевдонима: `AppModel.libraryKey(for:)`) или тот же трек
/// (`TrackMatcher.isSameTrack`: название, исполнитель, длительность ±4 с) — так находится и трек, сохранённый
/// с другого источника или импортированный. План 26: подкасты в радио не попадают — строка волны с тем же видео
/// играет потоком, не файлом подкаста с его продолжением.
public struct RadioLibrary: Sendable {
    private let byKey: [String: LibraryTrack]
    private let byTitle: [String: [LibraryTrack]]

    public init(_ tracks: [LibraryTrack]) {
        let tracks = tracks.filter { !$0.isPodcast }
        byKey = Dictionary(tracks.map { ($0.sourceKey, $0) }, uniquingKeysWith: { first, _ in first })
        byTitle = Dictionary(grouping: tracks) { TitleMatching.normalized($0.title) }
    }

    /// key — ключ библиотеки строки. Нет совпадения — nil: строка играет потоком.
    public func match(_ candidate: Candidate, key: String) -> LibraryTrack? {
        if let track = byKey[key] { return track }
        return byTitle[TitleMatching.normalized(candidate.title)]?
            .first { TrackMatcher.isSameTrack(Self.candidate(for: $0), candidate) }
    }

    /// Трек библиотеки строкой: для семени радио и сравнения. youtubeAnchor — videoId строки YouTube, с которой
    /// трек сохранён с другого источника (псевдоним): тогда строка — YouTube, волна идёт от неё без поиска.
    public static func candidate(for track: LibraryTrack, youtubeAnchor: String? = nil) -> Candidate {
        Candidate(provider: youtubeAnchor == nil ? track.provider : .youtube,
                  providerID: youtubeAnchor ?? track.providerID, title: track.title, artist: track.artistName,
                  album: track.albumTitle, durationSeconds: Int((Double(track.durationMs) / 1_000).rounded()),
                  thumbnailURL: nil, artists: track.artists)
    }
}
