import Foundation
import Core

/// Строка «Плейлиста дня» (план 22) в базе: что это за трек и снимок, по которому его можно сыграть потоком, если в
/// библиотеке его нет (новое) или больше нет (удалили). kind — корзина подбора (`familiar`, `gem`, `library`, `fresh`).
public struct DailyRecord: Equatable, Sendable {
    public var kind: String
    /// Трек библиотеки, если строка была им при сборке.
    public var trackID: String?
    /// «<provider>:<id>»: ключ источника трека или строки (`Candidate.id`).
    public var sourceKey: String
    public var title: String
    public var artist: String?
    public var album: String?
    public var artworkURL: URL?
    public var durationSeconds: Double?
    public var albumBrowseID: String?
    public var artists: [ArtistCredit]

    public init(kind: String, trackID: String?, sourceKey: String, title: String, artist: String?, album: String?,
                artworkURL: URL?, durationSeconds: Double?, albumBrowseID: String? = nil, artists: [ArtistCredit] = []) {
        self.kind = kind
        self.trackID = trackID
        self.sourceKey = sourceKey
        self.title = title
        self.artist = artist
        self.album = album
        self.artworkURL = artworkURL
        self.durationSeconds = durationSeconds
        self.albumBrowseID = albumBrowseID
        self.artists = artists
    }
}

/// Строка дня при чтении: снимок и трек библиотеки, если он есть сейчас (по id или по ключу источника — новое, которое
/// с тех пор сохранили); nil — играть потоком.
public struct DailyEntry: Equatable, Sendable {
    public var record: DailyRecord
    public var track: LibraryTrack?

    public init(record: DailyRecord, track: LibraryTrack?) {
        self.record = record
        self.track = track
    }
}

/// Сохранённый «Плейлист дня»: день (`yyyy-MM-dd`, локальный), когда собран, строки по порядку.
public struct StoredDailyMix: Equatable, Sendable {
    public var day: String
    public var createdAt: Date
    public var entries: [DailyEntry]

    public init(day: String, createdAt: Date, entries: [DailyEntry]) {
        self.day = day
        self.createdAt = createdAt
        self.entries = entries
    }
}

/// Журнал по одному треку или потоку (план 22): сколько звучал, дослушан, пропущен, когда последний раз. Поток, который
/// потом сохранили, и его трек — одна строка (ключ источника); trackID — трек библиотеки, если он есть сейчас.
public struct JournalTally: Equatable, Sendable {
    public var trackID: String?
    /// «<provider>:<id>».
    public var key: String
    public var title: String
    public var artist: String?
    public var plays: Int
    public var finished: Int
    public var skipped: Int
    public var lastPlayedAt: Date

    public init(trackID: String?, key: String, title: String, artist: String?, plays: Int, finished: Int, skipped: Int,
                lastPlayedAt: Date) {
        self.trackID = trackID
        self.key = key
        self.title = title
        self.artist = artist
        self.plays = plays
        self.finished = finished
        self.skipped = skipped
        self.lastPlayedAt = lastPlayedAt
    }
}
