import Foundation

/// Событие статистики (план 21, `stat_event`): что сделал пользователь, без текста. Поиск — только факт начатого
/// поиска; сохранение — ключ источника и откуда сохранил.
public enum StatEventKind: String, Sendable, CaseIterable {
    case search, save
}

public struct StatEvent: Equatable, Sendable {
    public var kind: StatEventKind
    public var at: Date
    /// Откуда (экран); nil — не понять.
    public var origin: PlayContext?
    /// Сохранение — ключ источника «<provider>:<id>»; у поиска всегда nil.
    public var subject: String?

    public init(kind: StatEventKind, at: Date, origin: PlayContext? = nil, subject: String? = nil) {
        self.kind = kind
        self.at = at
        self.origin = origin
        self.subject = subject
    }
}

/// Прослушивание глазами «Итогов» (план 21): строка `plays` + живые данные трека того же источника (обложка, анализ,
/// исправленные распознаванием название и исполнитель). nil у подробностей — строка до v12: неизвестно, не ноль.
public struct StatsPlay: Equatable, Sendable {
    public var id: String
    /// Ключ источника «<provider>:<id>»: у трека — по паспорту, у потока — его id. Поток, потом сохранённый, — один ключ.
    public var itemKey: String
    public var title: String
    public var artist: String?
    public var album: String?
    /// Обложка трека библиотеки того же источника (сейчас).
    public var coverSHA256: String?
    /// Снимок картинки потока.
    public var artworkURL: URL?
    public var durationSeconds: Double?
    public var startedAt: Date
    public var playedSeconds: Double
    public var endReason: PlayEndReason
    public var source: PlaySource
    public var context: PlayContext?
    public var route: ListeningRoute?
    public var playedFile: Bool?
    public var utcOffset: Int?
    public var endPosition: Double?
    public var seekCount: Int?
    public var beatTransition: Bool?
    /// Темп текущей версии файла с поправкой пользователя («вдвое», «вполовину»).
    public var tempoBPM: Double?
    /// Тоника 0 = C … 11 = B и лад (true — минор).
    public var keyPitchClass: Int?
    public var keyMinor: Bool?
    /// План 26: трек того же источника сейчас — подкаст: в «Итогах» своя строка, в топы и время музыки не идёт.
    public var isPodcast: Bool

    public init(id: String, itemKey: String, title: String, artist: String? = nil, album: String? = nil,
                coverSHA256: String? = nil, artworkURL: URL? = nil, durationSeconds: Double? = nil, startedAt: Date,
                playedSeconds: Double, endReason: PlayEndReason, source: PlaySource = .library,
                context: PlayContext? = nil, route: ListeningRoute? = nil, playedFile: Bool? = nil,
                utcOffset: Int? = nil, endPosition: Double? = nil, seekCount: Int? = nil, beatTransition: Bool? = nil,
                tempoBPM: Double? = nil, keyPitchClass: Int? = nil, keyMinor: Bool? = nil, isPodcast: Bool = false) {
        self.id = id
        self.itemKey = itemKey
        self.title = title
        self.artist = artist
        self.album = album
        self.coverSHA256 = coverSHA256
        self.artworkURL = artworkURL
        self.durationSeconds = durationSeconds
        self.startedAt = startedAt
        self.playedSeconds = playedSeconds
        self.endReason = endReason
        self.source = source
        self.context = context
        self.route = route
        self.playedFile = playedFile
        self.utcOffset = utcOffset
        self.endPosition = endPosition
        self.seekCount = seekCount
        self.beatTransition = beatTransition
        self.tempoBPM = tempoBPM
        self.keyPitchClass = keyPitchClass
        self.keyMinor = keyMinor
        self.isPodcast = isPodcast
    }
}

/// Лайк или снятие (`journal_mark`, план 16).
public struct StatsMark: Equatable, Sendable {
    public var at: Date
    public var liked: Bool

    public init(at: Date, liked: Bool) {
        self.at = at
        self.liked = liked
    }
}

/// Всё, из чего считаются «Итоги»: прослушивания по времени, лайки, события.
public struct StatsJournal: Equatable, Sendable {
    public var plays: [StatsPlay]
    public var marks: [StatsMark]
    public var events: [StatEvent]

    public static let empty = StatsJournal(plays: [], marks: [], events: [])

    public init(plays: [StatsPlay], marks: [StatsMark], events: [StatEvent]) {
        self.plays = plays
        self.marks = marks
        self.events = events
    }
}
