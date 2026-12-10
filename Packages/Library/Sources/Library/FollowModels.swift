import Foundation

/// Отслеживаемый исполнитель (план 20). Канал YouTube Music может быть ещё неизвестен: из Яндекса приходит только
/// имя, канал ищется при первой проверке.
public struct FollowedArtist: Equatable, Hashable, Sendable, Identifiable {
    public var id: Int64
    /// Канал YouTube Music (UC…); nil — ещё не найден.
    public var browseID: String?
    public var name: String
    public var followedAt: Date
    /// Последняя удачная проверка; nil — не проверялся (следующая проверка — первая: затравка без полки).
    public var checkedAt: Date?
    /// Почему последняя проверка не вышла (по-русски); nil — вышла или не было.
    public var checkError: String?

    public init(id: Int64, browseID: String?, name: String, followedAt: Date, checkedAt: Date?, checkError: String?) {
        self.id = id
        self.browseID = browseID
        self.name = name
        self.followedAt = followedAt
        self.checkedAt = checkedAt
        self.checkError = checkError
    }
}

/// Релиз исполнителя, увиденный проверкой. `isNew` — попадает на полку «Новые релизы» (и в уведомление).
public struct ReleaseRecord: Equatable, Sendable {
    /// MPREb_…
    public var browseID: String
    public var title: String
    public var artist: String?
    /// "album" / "single" / "ep".
    public var kind: String
    public var year: Int?
    public var thumbnailURL: URL?
    /// Точная дата «yyyy-MM-dd» из каталога (Deezer); nil — известен только год.
    public var releaseDate: String?
    public var isNew: Bool
    /// true — уведомлять о нём не нужно: затравка первой проверки (план 20) или не новый.
    public var quiet: Bool

    public init(browseID: String, title: String, artist: String?, kind: String, year: Int?, thumbnailURL: URL?,
                releaseDate: String?, isNew: Bool, quiet: Bool = false) {
        self.browseID = browseID
        self.title = title
        self.artist = artist
        self.kind = kind
        self.year = year
        self.thumbnailURL = thumbnailURL
        self.releaseDate = releaseDate
        self.isNew = isNew
        self.quiet = quiet
    }
}

/// Строка полки «Новые релизы»: релиз, кто его выпустил, когда замечен, открыт ли.
public struct ShelfRelease: Equatable, Hashable, Sendable, Identifiable {
    public var browseID: String
    public var title: String
    /// Исполнитель релиза (или имя отслеживаемого, если у релиза своего нет).
    public var artist: String
    public var kind: String
    public var year: Int?
    public var thumbnailURL: URL?
    public var releaseDate: String?
    public var firstSeenAt: Date
    /// false — метка «новое».
    public var opened: Bool
    /// Уведомление о нём уже было (или не нужно: затравка первой проверки).
    public var notified: Bool

    public var id: String { browseID }

    public init(browseID: String, title: String, artist: String, kind: String, year: Int?, thumbnailURL: URL?,
                releaseDate: String?, firstSeenAt: Date, opened: Bool, notified: Bool) {
        self.browseID = browseID
        self.title = title
        self.artist = artist
        self.kind = kind
        self.year = year
        self.thumbnailURL = thumbnailURL
        self.releaseDate = releaseDate
        self.firstSeenAt = firstSeenAt
        self.opened = opened
        self.notified = notified
    }
}
