import Foundation

/// Песня, узнанная с микрофона («Распознанное», схема v14): когда, что сказал сервис распознавания и какая строка
/// нашего приложения ей соответствует.
public struct RecognizedSong: Equatable, Hashable, Sendable, Identifiable {
    public var id: Int64
    public var recognizedAt: Date
    public var title: String
    public var artist: String
    public var album: String?
    public var coverURL: URL?
    public var isrc: String?
    public var appleMusicURL: URL?
    /// Ключ трека у сервиса распознавания.
    public var shazamKey: String?
    /// Строка YouTube Music, найденная по названию и исполнителю (`Candidate.id`, «youtube:<videoId>»); nil — не нашли
    /// или ещё ищем.
    public var itemID: String?

    public init(id: Int64, recognizedAt: Date, title: String, artist: String, album: String? = nil,
                coverURL: URL? = nil, isrc: String? = nil, appleMusicURL: URL? = nil, shazamKey: String? = nil,
                itemID: String? = nil) {
        self.id = id
        self.recognizedAt = recognizedAt
        self.title = title
        self.artist = artist
        self.album = album
        self.coverURL = coverURL
        self.isrc = isrc
        self.appleMusicURL = appleMusicURL
        self.shazamKey = shazamKey
        self.itemID = itemID
    }
}

/// Новая строка «Распознанного» (id и время даёт база).
public struct NewRecognizedSong: Equatable, Sendable {
    public var title: String
    public var artist: String
    public var album: String?
    public var coverURL: URL?
    public var isrc: String?
    public var appleMusicURL: URL?
    public var shazamKey: String?
    public var itemID: String?

    public init(title: String, artist: String, album: String? = nil, coverURL: URL? = nil, isrc: String? = nil,
                appleMusicURL: URL? = nil, shazamKey: String? = nil, itemID: String? = nil) {
        self.title = title
        self.artist = artist
        self.album = album
        self.coverURL = coverURL
        self.isrc = isrc
        self.appleMusicURL = appleMusicURL
        self.shazamKey = shazamKey
        self.itemID = itemID
    }
}
