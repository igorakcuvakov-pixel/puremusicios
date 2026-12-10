import Foundation

/// Аккаунт Яндекса: uid нужен в путях API, логин — показать «Аккаунт».
public struct YandexAccount: Equatable, Sendable {
    public var uid: String
    public var login: String
    /// План 29: подписка Плюс (`account/status` → `plus.hasPlus`); nil — ответ про неё молчит. Без Плюса Яндекс отдаёт
    /// только 30-секундные отрывки.
    public var hasPlus: Bool?

    public init(uid: String, login: String, hasPlus: Bool? = nil) {
        self.uid = uid
        self.login = login
        self.hasPlus = hasPlus
    }
}

/// Трек в «Мне нравится», дизлайках или плейлисте: id, альбом (для запроса карточки) и дата добавления.
public struct YandexTrackRef: Equatable, Hashable, Sendable {
    public var id: String
    public var albumID: String?
    public var addedAt: Date?

    public init(id: String, albumID: String?, addedAt: Date?) {
        self.id = id
        self.albumID = albumID
        self.addedAt = addedAt
    }

    /// "id:albumId" — так `POST /tracks` просит трек с альбомом.
    public var requestID: String { albumID.map { "\(id):\($0)" } ?? id }
}

/// Карточка трека Яндекса: то, что видит пользователь, и то, по чему ищется строка YouTube Music.
public struct YandexTrack: Equatable, Hashable, Sendable {
    public var id: String
    public var albumID: String?
    public var title: String
    /// «Remastered», «Live»… — в приложении Яндекса показывается в скобках после названия.
    public var version: String?
    public var artists: [String]
    public var albumTitle: String?
    public var year: Int?
    /// 0 — неизвестна.
    public var durationMs: Int
    public var coverURL: URL?

    public init(id: String, albumID: String?, title: String, version: String?, artists: [String], albumTitle: String?,
                year: Int?, durationMs: Int, coverURL: URL?) {
        self.id = id
        self.albumID = albumID
        self.title = title
        self.version = version
        self.artists = artists
        self.albumTitle = albumTitle
        self.year = year
        self.durationMs = durationMs
        self.coverURL = coverURL
    }

    /// «Airbag (Remastered)».
    public var displayTitle: String { version.map { "\(title) (\($0))" } ?? title }
    /// «Кино», «Radiohead, Thom Yorke».
    public var artistLine: String { artists.joined(separator: ", ") }
}

/// Плейлист Яндекса: владелец и kind — его адрес; свой или лайкнутый чужой.
public struct YandexPlaylistRef: Equatable, Hashable, Sendable {
    public var ownerUID: String
    public var kind: Int
    public var title: String
    public var isOwn: Bool

    public init(ownerUID: String, kind: Int, title: String, isOwn: Bool) {
        self.ownerUID = ownerUID
        self.kind = kind
        self.title = title
        self.isOwn = isOwn
    }

    /// "1001:1003".
    public var key: String { "\(ownerUID):\(kind)" }
}

public struct YandexPlaylist: Equatable, Sendable {
    public var ref: YandexPlaylistRef
    /// По порядку плейлиста.
    public var items: [YandexTrackRef]

    public init(ref: YandexPlaylistRef, items: [YandexTrackRef]) {
        self.ref = ref
        self.items = items
    }
}

/// Лайкнутый альбом, лайкнутый исполнитель или дизлайкнутый трек.
public struct YandexMark: Equatable, Hashable, Sendable {
    public enum Kind: String, Sendable, CaseIterable {
        case album, artist, dislike
    }

    public var kind: Kind
    public var yandexID: String
    /// Альбом, имя исполнителя или название трека.
    public var title: String
    public var artist: String?
    public var coverURL: URL?
    public var at: Date?

    public init(kind: Kind, yandexID: String, title: String, artist: String?, coverURL: URL?, at: Date?) {
        self.kind = kind
        self.yandexID = yandexID
        self.title = title
        self.artist = artist
        self.coverURL = coverURL
        self.at = at
    }
}

/// Всё, что забрал импорт. Треки — карточки лайков и плейлистов без повторов (лайки первыми); в списках — только
/// треки с карточкой (снятые с Яндекса не попадают никуда).
public struct YandexLibrary: Equatable, Sendable {
    public var account: YandexAccount
    public var tracks: [YandexTrack]
    /// Свежие первыми.
    public var liked: [YandexTrackRef]
    /// Свои, затем лайкнутые чужие.
    public var playlists: [YandexPlaylist]
    /// Альбомы, исполнители, дизлайки.
    public var marks: [YandexMark]
    /// Названия плейлистов, которые не открылись (чужой приватный, удалённый).
    public var skippedPlaylists: [String]

    public init(account: YandexAccount, tracks: [YandexTrack], liked: [YandexTrackRef], playlists: [YandexPlaylist],
                marks: [YandexMark], skippedPlaylists: [String]) {
        self.account = account
        self.tracks = tracks
        self.liked = liked
        self.playlists = playlists
        self.marks = marks
        self.skippedPlaylists = skippedPlaylists
    }
}
