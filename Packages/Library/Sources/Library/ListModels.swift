import Foundation
import Core

/// Трек, которого ещё нет в библиотеке: лайкнули или положили в плейлист до скачивания (план 16, решение 3).
/// В базе — строка `track` со статусом 'pending' и строка `track_pending`. Что известно — из строки поиска.
public struct PendingTrack: Equatable, Hashable, Sendable {
    public var provider: Provider
    public var providerID: String
    public var title: String
    public var artistName: String?
    public var albumTitle: String?
    public var albumBrowseID: String?
    /// Длительность из поиска; 0 — неизвестна.
    public var durationMs: Int
    public var thumbnailURL: URL?
    public var artists: [ArtistCredit]
    /// Почему не скачался: `DownloadFailure.rawValue`, «stopped», «interrupted»; nil — ещё в пути.
    public var failReason: String?

    public init(provider: Provider, providerID: String, title: String, artistName: String?, albumTitle: String?,
                albumBrowseID: String? = nil, durationMs: Int, thumbnailURL: URL?, artists: [ArtistCredit] = [],
                failReason: String? = nil) {
        self.provider = provider
        self.providerID = providerID
        self.title = title
        self.artistName = artistName
        self.albumTitle = albumTitle
        self.albumBrowseID = albumBrowseID
        self.durationMs = durationMs
        self.thumbnailURL = thumbnailURL
        self.artists = artists
        self.failReason = failReason
    }

    /// "<provider>:<providerID>" — тот же ключ, что `Candidate.id` и `LibraryTrack.sourceKey`.
    public var sourceKey: String { "\(provider.rawValue):\(providerID)" }
}

/// Строка списка: скачанный трек или ожидающий.
public struct ListedTrack: Equatable, Identifiable, Sendable {
    public enum Content: Equatable, Sendable {
        case saved(LibraryTrack)
        case pending(PendingTrack)
    }

    /// id строки `track` (у ожидающего — тоже).
    public var id: String
    public var content: Content
    /// Дата лайка (`LibraryStore.likeStamp`); nil — не лайкнут.
    public var likedAt: String?

    public init(id: String, content: Content, likedAt: String?) {
        self.id = id
        self.content = content
        self.likedAt = likedAt
    }

    public var title: String {
        switch content {
        case .saved(let track): track.title
        case .pending(let pending): pending.title
        }
    }

    public var sourceKey: String {
        switch content {
        case .saved(let track): track.sourceKey
        case .pending(let pending): pending.sourceKey
        }
    }

    public var isPending: Bool { pendingTrack != nil }

    public var savedTrack: LibraryTrack? {
        if case .saved(let track) = content { track } else { nil }
    }

    public var pendingTrack: PendingTrack? {
        if case .pending(let pending) = content { pending } else { nil }
    }
}

/// Плейлист со строками по позициям.
public struct PlaylistSummary: Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var createdAt: String
    public var items: [ListedTrack]

    public init(id: String, name: String, createdAt: String, items: [ListedTrack]) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.items = items
    }
}

/// Снимок списков: «Мне нравится» (новые лайки сверху) и плейлисты (новые сверху).
public struct Shelf: Equatable, Sendable {
    public var liked: [ListedTrack]
    public var playlists: [PlaylistSummary]

    public static let empty = Shelf(liked: [], playlists: [])

    public init(liked: [ListedTrack], playlists: [PlaylistSummary]) {
        self.liked = liked
        self.playlists = playlists
    }

    public func playlist(_ id: String) -> PlaylistSummary? {
        playlists.first { $0.id == id }
    }
}

/// Куда положить трек.
public enum Placement: Equatable, Hashable, Sendable {
    case liked
    case playlist(String)
}

/// Итог «положить»: строка трека, ожидающий ли он, положен ли (false — уже был там).
public struct Placed: Equatable, Sendable {
    public var trackID: String
    public var isPending: Bool
    public var added: Bool

    public init(trackID: String, isPending: Bool, added: Bool) {
        self.trackID = trackID
        self.isPending = isPending
        self.added = added
    }
}
