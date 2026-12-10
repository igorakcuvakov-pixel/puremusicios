import Foundation
import Library

/// Подписи ключа сортировки для меню: название, значок, оба направления словами («Сначала новые»).
public protocol SortLabels {
    var title: String { get }
    var systemImage: String { get }
    func directionTitle(_ direction: SortDirection) -> String
}

/// Тексты сортировки (план 27): общие направления, подписи строк, честные строки про анализ.
public enum SortText {
    static func alphabet(_ direction: SortDirection) -> String { direction == .ascending ? "А → Я" : "Я → А" }
    static func age(_ direction: SortDirection) -> String {
        direction == .ascending ? "Сначала старые" : "Сначала новые"
    }
    static func amount(_ direction: SortDirection) -> String {
        direction == .ascending ? "Сначала меньше" : "Сначала больше"
    }
    static func frequency(_ direction: SortDirection) -> String {
        direction == .ascending ? "Сначала редкие" : "Сначала частые"
    }
    static func recency(_ direction: SortDirection) -> String {
        direction == .ascending ? "Сначала давние" : "Сначала недавние"
    }
    static func length(_ direction: SortDirection) -> String {
        direction == .ascending ? "Сначала короткие" : "Сначала длинные"
    }

    /// «12 прослушиваний».
    public static func listens(_ n: Int) -> String {
        StatsText.count(n, "прослушивание", "прослушивания", "прослушиваний")
    }

    /// Строка над списком и в меню при сортировке по темпу или тональности: сколько треков с ним и куда остальные.
    /// Всё проанализировано — nil.
    public static func analysisNote(_ coverage: AnalysisCoverage, key: TrackSortKey) -> String? {
        guard key.needsAnalysis, coverage.total > 0 else { return nil }
        let known = key == .tempo ? coverage.withTempo : coverage.withKey
        guard known < coverage.total else { return nil }
        if known == 0 {
            return (key == .tempo ? "Темп пока не известен" : "Тональность пока не известна")
                + " ни у одного трека — анализ идёт сам, пока приложение открыто"
        }
        return (key == .tempo ? "Темп" : "Тональность")
            + " есть у \(known) из \(StatsText.tracks(coverage.total)) — остальные в конце списка"
    }

    /// Подпись строки «Треков» к исполнителю: то, по чему отсортировано, если в строке этого не видно.
    /// «Дата добавления», название и исполнитель — nil.
    public static func detail(_ sorted: SortedTrack, key: TrackSortKey, now: Date = .now) -> String? {
        switch key {
        case .dateAdded, .title, .artist: return nil
        case .album: return sorted.track.albumTitle
        case .duration: return Formatting.duration(sorted.track.durationMs / 1000)
        case .mostPlayed:
            guard let count = sorted.listens else { return nil }
            return count == 0 ? "не слушал" : listens(count)
        case .recentlyPlayed:
            guard let stamp = sorted.lastPlayedAt else { return "не слушал" }
            return lastPlayed(stamp, now: now)
        case .tempo:
            guard let bpm = sorted.tempoBPM else { return "темп не известен" }
            return "\(Int(bpm.rounded())) BPM"
        case .key:
            guard let pitch = sorted.keyPitchClass, let minor = sorted.keyMinor else { return "тональность не известна" }
            return StatsText.camelot(pitchClass: pitch, minor: minor)
        }
    }

    nonisolated(unsafe) private static let relative: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "ru_RU")
        formatter.unitsStyle = .full
        formatter.dateTimeStyle = .named
        return formatter
    }()

    /// «слушал вчера», «слушал 3 дня назад»; непонятная дата — «слушал».
    public static func lastPlayed(_ stamp: String, now: Date) -> String {
        guard let date = LibraryStore.journalDate(stamp) else { return "слушал" }
        return "слушал " + relative.localizedString(for: min(date, now), relativeTo: now)
    }
}

extension TrackSortKey: SortLabels {
    public var title: String {
        switch self {
        case .dateAdded: "Дата добавления"
        case .title: "Название"
        case .artist: "Исполнитель"
        case .album: "Альбом"
        case .duration: "Длительность"
        case .mostPlayed: "Часто слушаю"
        case .recentlyPlayed: "Недавно слушал"
        case .tempo: "Темп (BPM)"
        case .key: "Тональность (Камелот)"
        }
    }

    public var systemImage: String {
        switch self {
        case .dateAdded: "calendar"
        case .title: "textformat"
        case .artist: "music.mic"
        case .album: "square.stack"
        case .duration: "timer"
        case .mostPlayed: "flame"
        case .recentlyPlayed: "clock.arrow.circlepath"
        case .tempo: "metronome"
        case .key: "music.quarternote.3"
        }
    }

    public func directionTitle(_ direction: SortDirection) -> String {
        switch self {
        case .dateAdded: SortText.age(direction)
        case .title, .artist, .album: SortText.alphabet(direction)
        case .duration: SortText.length(direction)
        case .mostPlayed: SortText.frequency(direction)
        case .recentlyPlayed: SortText.recency(direction)
        case .tempo: direction == .ascending ? "Сначала медленные" : "Сначала быстрые"
        case .key: direction == .ascending ? "1A → 12B" : "12B → 1A"
        }
    }
}

extension TrackFilter {
    /// Чип над списком.
    public var title: String {
        switch self {
        case .liked: "Только ♥"
        case .noCover: "Без обложки"
        case .unplayed: "Не слушал"
        }
    }
}

extension AlbumSortKey: SortLabels {
    public var title: String {
        switch self {
        case .dateAdded: "Дата добавления"
        case .title: "Название"
        case .artist: "Исполнитель"
        case .year: "Год"
        case .trackCount: "Число треков"
        }
    }

    public var systemImage: String {
        switch self {
        case .dateAdded: "calendar"
        case .title: "textformat"
        case .artist: "music.mic"
        case .year: "calendar.badge.clock"
        case .trackCount: "number"
        }
    }

    public func directionTitle(_ direction: SortDirection) -> String {
        switch self {
        case .dateAdded, .year: SortText.age(direction)
        case .title, .artist: SortText.alphabet(direction)
        case .trackCount: SortText.amount(direction)
        }
    }
}

extension ArtistSortKey: SortLabels {
    public var title: String {
        switch self {
        case .name: "Имя"
        case .trackCount: "Число треков"
        case .mostPlayed: "Часто слушаю"
        case .recentlyPlayed: "Недавно слушал"
        }
    }

    public var systemImage: String {
        switch self {
        case .name: "textformat"
        case .trackCount: "number"
        case .mostPlayed: "flame"
        case .recentlyPlayed: "clock.arrow.circlepath"
        }
    }

    public func directionTitle(_ direction: SortDirection) -> String {
        switch self {
        case .name: SortText.alphabet(direction)
        case .trackCount: SortText.amount(direction)
        case .mostPlayed: SortText.frequency(direction)
        case .recentlyPlayed: SortText.recency(direction)
        }
    }
}

extension PlaylistSortKey: SortLabels {
    public var title: String {
        switch self {
        case .dateCreated: "Дата создания"
        case .name: "Название"
        case .recentlyPlayed: "Недавно слушал"
        case .trackCount: "Число треков"
        }
    }

    public var systemImage: String {
        switch self {
        case .dateCreated: "calendar"
        case .name: "textformat"
        case .recentlyPlayed: "clock.arrow.circlepath"
        case .trackCount: "number"
        }
    }

    public func directionTitle(_ direction: SortDirection) -> String {
        switch self {
        case .dateCreated: SortText.age(direction)
        case .name: SortText.alphabet(direction)
        case .recentlyPlayed: SortText.recency(direction)
        case .trackCount: SortText.amount(direction)
        }
    }
}

extension ListSortKey: SortLabels {
    public var title: String {
        switch self {
        case .manual: "Мой порядок"
        case .dateLiked: "Дата ♥"
        case .title: "Название"
        case .artist: "Исполнитель"
        case .duration: "Длительность"
        }
    }

    public var systemImage: String {
        switch self {
        case .manual: "hand.draw"
        case .dateLiked: "heart"
        case .title: "textformat"
        case .artist: "music.mic"
        case .duration: "timer"
        }
    }

    public func directionTitle(_ direction: SortDirection) -> String {
        switch self {
        case .manual: direction == .ascending ? "Как в плейлисте" : "В обратном порядке"
        case .dateLiked: SortText.age(direction)
        case .title, .artist: SortText.alphabet(direction)
        case .duration: SortText.length(direction)
        }
    }
}
