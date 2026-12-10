import Foundation
import GRDB
import Core

/// Сортировка списков библиотеки (план 27): общие типы для всех экранов — ключ, направление, выбор, экран.
/// Новый список (подкасты) объявляет свой ключ (`SortKey`) и экран (`SortScreen`), меню и память — общие.

/// Направление: по возрастанию (А → Я, старые, короткие) или по убыванию.
public enum SortDirection: String, Sendable, Hashable, CaseIterable {
    case ascending = "asc"
    case descending = "desc"

    public var reversed: SortDirection { self == .ascending ? .descending : .ascending }
}

/// Ключ сортировки экрана. rawValue лежит в UserDefaults — менять нельзя.
public protocol SortKey: RawRepresentable, Hashable, Sendable where RawValue == String {
    /// Направление, с которым ключ выбирают: даты и счётчики — сначала новые и частые, текст — А → Я.
    var naturalDirection: SortDirection { get }
}

/// Выбор на экране: ключ и направление.
public struct SortChoice<Key: SortKey>: Hashable, Sendable {
    public var key: Key
    public var direction: SortDirection

    public init(_ key: Key, _ direction: SortDirection? = nil) {
        self.key = key
        self.direction = direction ?? key.naturalDirection
    }

    public var ascending: Bool { direction == .ascending }

    /// Как лежит в UserDefaults: «title.asc».
    public var stored: String { "\(key.rawValue).\(direction.rawValue)" }

    /// Обратно; чужое или испорченное — nil.
    public init?(stored: String) {
        guard let dot = stored.lastIndex(of: "."),
              let key = Key(rawValue: String(stored[..<dot])),
              let direction = SortDirection(rawValue: String(stored[stored.index(after: dot)...])) else { return nil }
        self.init(key, direction)
    }
}

/// Экран со своей сортировкой: где помнить выбор, какие ключи предлагать, что по умолчанию.
public struct SortScreen<Key: SortKey>: Hashable, Sendable {
    /// Имя в UserDefaults: «plastinka.sort.<id>».
    public var id: String
    public var keys: [Key]
    public var defaultChoice: SortChoice<Key>

    public init(id: String, keys: [Key], defaultChoice: SortChoice<Key>) {
        self.id = id
        self.keys = keys
        self.defaultChoice = defaultChoice
    }
}

// MARK: - Треки

/// «Треки»: по чему сортировать.
public enum TrackSortKey: String, SortKey, CaseIterable {
    /// Когда трек появился в библиотеке (по умолчанию, новые сверху).
    case dateAdded = "added"
    case title
    case artist
    case album
    case duration
    /// Засчитанных прослушиваний (дослушано или ≥ 30 с).
    case mostPlayed = "plays"
    /// Последнее начало прослушивания; не звучавшие — в конце.
    case recentlyPlayed = "played"
    /// Темп с поправкой пользователя; без анализа — в конце.
    case tempo
    /// Тональность по Камелоту (1A, 1B … 12B); без анализа — в конце.
    case key

    public var naturalDirection: SortDirection {
        switch self {
        case .dateAdded, .mostPlayed, .recentlyPlayed: .descending
        case .title, .artist, .album, .duration, .tempo, .key: .ascending
        }
    }

    /// Нужен анализ (track_analysis, план 17).
    public var needsAnalysis: Bool { self == .tempo || self == .key }
}

/// Фильтры «Треков»: применяются все выбранные сразу.
public enum TrackFilter: String, Sendable, Hashable, CaseIterable {
    /// «Только ♥».
    case liked
    /// «Без обложки»: ни у трека, ни у его альбома.
    case noCover
    /// «Не слушал»: ни одного засчитанного прослушивания.
    case unplayed
}

/// Запрос «Треков»: сортировка, фильтры и поиск (FTS, как поиск по библиотеке) одним SQL.
public struct TrackQuery: Hashable, Sendable {
    public var sort: SortChoice<TrackSortKey>
    public var filters: Set<TrackFilter>
    /// Текст поиска; пусто или одни пробелы — без поиска.
    public var search: String
    /// План 26: только музыка или только подкасты; nil — все треки.
    public var kind: TrackKind?

    public init(sort: SortChoice<TrackSortKey> = SortChoice(.dateAdded), filters: Set<TrackFilter> = [],
                search: String = "", kind: TrackKind? = nil) {
        self.sort = sort
        self.filters = filters
        self.search = search
        self.kind = kind
    }

    public var isSearching: Bool { !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

/// Трек в отсортированном списке и то, по чему его сортировали (для подписи строки). Поле есть, только если запрос
/// его читал: прослушивания — при сортировке и фильтре по ним, анализ — при темпе и тональности.
public struct SortedTrack: Equatable, Sendable, Identifiable {
    public var track: LibraryTrack
    /// Засчитанных прослушиваний.
    public var listens: Int?
    /// Последнее начало прослушивания, ISO-8601 UTC с миллисекундами.
    public var lastPlayedAt: String?
    /// Темп с поправкой пользователя.
    public var tempoBPM: Double?
    /// Тональность: высота 0…11 (C = 0) и минор ли.
    public var keyPitchClass: Int?
    public var keyMinor: Bool?

    public init(track: LibraryTrack, listens: Int? = nil, lastPlayedAt: String? = nil, tempoBPM: Double? = nil,
                keyPitchClass: Int? = nil, keyMinor: Bool? = nil) {
        self.track = track
        self.listens = listens
        self.lastPlayedAt = lastPlayedAt
        self.tempoBPM = tempoBPM
        self.keyPitchClass = keyPitchClass
        self.keyMinor = keyMinor
    }

    public var id: String { track.id }
}

/// Сколько треков библиотеки проанализировано: для честной строки «Темп есть у N из M».
public struct AnalysisCoverage: Equatable, Sendable {
    public var total: Int
    public var withTempo: Int
    public var withKey: Int

    public init(total: Int, withTempo: Int, withKey: Int) {
        self.total = total
        self.withTempo = withTempo
        self.withKey = withKey
    }
}

// MARK: - Альбомы

/// «Альбомы»: по чему сортировать.
public enum AlbumSortKey: String, SortKey, CaseIterable {
    /// Последний добавленный трек альбома (по умолчанию, новые сверху).
    case dateAdded = "added"
    case title
    case artist
    /// Год альбома, если известен; без года — в конце.
    case year
    /// Скачанных треков в альбоме.
    case trackCount = "tracks"

    public var naturalDirection: SortDirection {
        switch self {
        case .dateAdded, .year, .trackCount: .descending
        case .title, .artist: .ascending
        }
    }
}

// MARK: - Исполнители, плейлисты, строки списков (сортируются в Presentation)

/// «Исполнители»: по чему сортировать.
public enum ArtistSortKey: String, SortKey, CaseIterable {
    case name
    case trackCount = "tracks"
    case mostPlayed = "plays"
    case recentlyPlayed = "played"

    public var naturalDirection: SortDirection { self == .name ? .ascending : .descending }
}

/// «Плейлисты»: по чему сортировать. Своего порядка у плейлистов нет (в базе нет позиции плейлиста).
public enum PlaylistSortKey: String, SortKey, CaseIterable {
    /// Дата создания (по умолчанию, новые сверху).
    case dateCreated = "created"
    case name
    /// Последнее прослушивание любого трека плейлиста; не звучавшие — в конце.
    case recentlyPlayed = "played"
    case trackCount = "tracks"

    public var naturalDirection: SortDirection { self == .name ? .ascending : .descending }
}

/// Строки плейлиста и «Мне нравится»: по чему сортировать.
public enum ListSortKey: String, SortKey, CaseIterable {
    /// «Мой порядок» — позиции плейлиста (по умолчанию у плейлиста).
    case manual
    /// Дата ♥ (по умолчанию у «Мне нравится», новые сверху).
    case dateLiked = "liked"
    case title
    case artist
    /// Длительность; неизвестная (ожидающий без длительности) — в конце.
    case duration

    public var naturalDirection: SortDirection { self == .dateLiked ? .descending : .ascending }
}

/// Прослушивания трека библиотеки (скачанного или ожидающего) — для исполнителей и плейлистов.
public struct TrackPlays: Equatable, Sendable {
    /// Засчитанных (дослушано или ≥ 30 с).
    public var listens: Int
    /// Последнее начало, ISO-8601 UTC с миллисекундами; nil — не звучал.
    public var lastPlayedAt: String?

    public init(listens: Int, lastPlayedAt: String?) {
        self.listens = listens
        self.lastPlayedAt = lastPlayedAt
    }
}

// MARK: - Сравнение строк

/// Сравнение названий и имён для сортировки: семантика `localizedStandardCompare` (без регистра, числа по значению,
/// ширина знаков) с локалью `ru` — кириллица А–Я, затем латиница A–Z, «ё» рядом с «е», «Track 2» < «Track 10».
/// Локаль фиксирована, чтобы порядок не зависел от региона телефона и совпадал в SQL и в Swift.
public enum LibraryCollation {
    /// Имя collation в SQL: `ORDER BY t.title COLLATE plastinka_ru`.
    public static let name = "plastinka_ru"

    private static let locale = NSLocale(localeIdentifier: "ru")
    private static let options: NSString.CompareOptions = [.caseInsensitive, .numeric, .widthInsensitive,
                                                           .forcedOrdering]

    public static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let left = lhs as NSString
        return left.compare(rhs, options: options, range: NSRange(location: 0, length: left.length), locale: locale)
    }

    /// lhs раньше rhs.
    public static func precedes(_ lhs: String, _ rhs: String) -> Bool {
        compare(lhs, rhs) == .orderedAscending
    }

    /// Для соединений базы (`LibraryStore.configuration`).
    static let collation = DatabaseCollation(name) { compare($0, $1) }
}
