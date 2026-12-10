import Foundation

/// Чем кончилось прослушивание (план 03, G9). rawValue лежит в `plays.end_reason`.
public enum PlayEndReason: String, Sendable, CaseIterable {
    /// Дослушал: ≥ 90 % длительности или трек доиграл до конца сам.
    case finished
    /// Перешёл к другому, не дослушав.
    case skipped
    /// Перебил звонок или Siri (или отключился выход звука), и дальше не дослушал.
    case interrupted
    /// Остановилось: очередь кончилась, пауза дольше 30 мин, приложение закрыли.
    case stopped
}

/// Откуда звучало (rawValue лежит в `plays.source`): файл библиотеки, поток, поставленное радио.
public enum PlaySource: String, Sendable, CaseIterable {
    case library, stream, radio
}

/// Начало прослушивания: строка журнала пишется сразу (played 0, end_reason `stopped`) и уточняется по ходу —
/// закрытое приложение оставляет честную строку «остановлено».
public struct PlayStart: Equatable, Sendable {
    public var id: String
    /// Трек библиотеки (файл) — или nil у потока.
    public var trackID: String?
    /// Поток: Candidate.id («youtube:<videoId>»); у трека библиотеки — nil.
    public var streamID: String?
    /// Что звучало — снимок: у потока больше негде взять, у трека — на случай его удаления.
    public var title: String
    public var artist: String?
    public var album: String?
    public var artworkURL: URL?
    public var durationSeconds: Double?
    public var startedAt: Date
    public var source: PlaySource
    /// План 21: откуда начато; nil — не понять (пишется NULL, не выдумывается).
    public var context: PlayContext?
    /// План 21: выход звука в начале.
    public var route: ListeningRoute?
    /// План 21: смещение часового пояса в начале, с (час и день недели «Итогов» — по нему).
    public var utcOffset: Int?

    public init(id: String, trackID: String?, streamID: String?, title: String, artist: String?, album: String?,
                artworkURL: URL?, durationSeconds: Double?, startedAt: Date, source: PlaySource,
                context: PlayContext? = nil, route: ListeningRoute? = nil, utcOffset: Int? = nil) {
        self.id = id
        self.trackID = trackID
        self.streamID = streamID
        self.title = title
        self.artist = artist
        self.album = album
        self.artworkURL = artworkURL
        self.durationSeconds = durationSeconds
        self.startedAt = startedAt
        self.source = source
        self.context = context
        self.route = route
        self.utcOffset = utcOffset
    }
}

/// Откуда начато прослушивание (план 21): экран, с которого встала очередь, или радио. rawValue лежит в
/// `plays.context` и `stat_event.origin`.
public enum PlayContext: String, Sendable, CaseIterable {
    /// «Моё»: треки, сетка альбомов, исполнители, недавно добавленные.
    case library
    case search
    /// Радио по треку или исполнителю (план 14).
    case radio
    /// «Моя волна» (план 18).
    case wave
    case playlist
    /// «Мне нравится».
    case liked
    case album
    case artist
    /// Трек-миксап (рендер «Миксапов»).
    case mashup
    /// «Перемешать всё» или включённое перемешивание.
    case shuffle
    /// «Недавнее» на Главной.
    case recent
    /// «Сейчас играет»: меню, очередь.
    case nowPlaying
    /// «Плейлист дня» (план 22): «Слушать», «Перемешать» или строка его экрана.
    case daily
}

/// Выход звука (план 21), по типу порта и привязке эквалайзера. rawValue лежит в `plays.route`.
public enum ListeningRoute: String, Sendable, CaseIterable {
    /// Проводные и USB.
    case headphones
    /// Bluetooth: наушники или колонка.
    case bluetooth
    /// CarPlay или выход, привязанный как машина.
    case car
    case airplay
    /// Динамик телефона.
    case speaker
    case other
}

/// Ход прослушивания (план 21): прослушано, чем кончилось (или «остановлено», пока идёт), где позиция в конце,
/// сколько перемоток, ушёл ли в следующий переходом по битам.
public struct PlayProgress: Equatable, Sendable {
    public var id: String
    public var playedSeconds: Double
    public var endReason: PlayEndReason
    public var endPosition: Double?
    public var seekCount: Int
    public var beatTransition: Bool

    public init(id: String, playedSeconds: Double, endReason: PlayEndReason, endPosition: Double? = nil,
                seekCount: Int = 0, beatTransition: Bool = false) {
        self.id = id
        self.playedSeconds = playedSeconds
        self.endReason = endReason
        self.endPosition = endPosition
        self.seekCount = seekCount
        self.beatTransition = beatTransition
    }
}

/// Поток из журнала: снимок строки, по которому его можно включить снова.
public struct PlayedStream: Equatable, Hashable, Sendable {
    /// Candidate.id: «<provider>:<providerID>».
    public var id: String
    public var title: String
    public var artist: String?
    public var album: String?
    public var artworkURL: URL?
    public var durationSeconds: Double?

    public init(id: String, title: String, artist: String?, album: String?, artworkURL: URL?, durationSeconds: Double?) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.artworkURL = artworkURL
        self.durationSeconds = durationSeconds
    }
}

/// «Недавнее»: последнее звучавшее без повторов — трек библиотеки (живые данные) или поток (снимок).
public struct RecentPlay: Equatable, Identifiable, Sendable {
    public enum Item: Equatable, Sendable {
        case track(LibraryTrack)
        case stream(PlayedStream)
    }

    public var item: Item
    /// Когда начали слушать в последний раз (ISO-8601 UTC).
    public var lastPlayedAt: String

    public init(item: Item, lastPlayedAt: String) {
        self.item = item
        self.lastPlayedAt = lastPlayedAt
    }

    /// id трека библиотеки или Candidate.id потока.
    public var id: String {
        switch item {
        case .track(let track): track.id
        case .stream(let stream): stream.id
        }
    }

    public var title: String {
        switch item {
        case .track(let track): track.title
        case .stream(let stream): stream.title
        }
    }

    public var artist: String? {
        switch item {
        case .track(let track): track.artistName
        case .stream(let stream): stream.artist
        }
    }
}

/// Что уже звучало — для «Моей волны» в режиме «Новое»: ключи источников («<provider>:<id>») и снимки (название,
/// исполнитель), чтобы узнать ту же песню с другого видео.
public struct JournalHistory: Equatable, Sendable {
    public var keys: Set<String>
    public var songs: [(title: String, artist: String?)]

    public init(keys: Set<String>, songs: [(title: String, artist: String?)]) {
        self.keys = keys
        self.songs = songs
    }

    public static func == (lhs: JournalHistory, rhs: JournalHistory) -> Bool {
        lhs.keys == rhs.keys && lhs.songs.map(\.title) == rhs.songs.map(\.title)
            && lhs.songs.map(\.artist) == rhs.songs.map(\.artist)
    }
}

/// Поиск по библиотеке (FTS5 `track_fts`): id треков с текущим файлом, лучшие совпадения первыми.
public struct LibraryMatches: Equatable, Sendable {
    /// Совпало где угодно: название, исполнитель или альбом.
    public var tracks: [String]
    /// Совпало в названии альбома.
    public var albumTracks: [String]
    /// Совпало в исполнителе.
    public var artistTracks: [String]

    public static let empty = LibraryMatches(tracks: [], albumTracks: [], artistTracks: [])

    public init(tracks: [String], albumTracks: [String], artistTracks: [String]) {
        self.tracks = tracks
        self.albumTracks = albumTracks
        self.artistTracks = artistTracks
    }
}
