import Foundation
import Core
import Library

/// План 26: порядок раздела «Подкасты». У каждого ключа своё направление: дата — новые сверху, название и канал —
/// А → Я, длительность — короткие сверху (что успею дослушать).
public enum PodcastSortKey: String, CaseIterable, Identifiable, Sendable {
    case dateAdded, title, duration, channel

    public static let defaultsKey = "plastinka.podcasts.sort"

    public var id: String { rawValue }

    public var titleRU: String {
        switch self {
        case .dateAdded: "Дата добавления"
        case .title: "Название"
        case .duration: "Длительность"
        case .channel: "Канал"
        }
    }
}

/// Подкаст в разделе: трек и его продолжение.
public struct PodcastItem: Identifiable, Equatable, Sendable {
    public var track: LibraryTrack
    /// Где остановились (nil — не начат или прослушан).
    public var position: Double?
    public var isPlayed: Bool
    /// Когда слушали последний раз (позиция или «прослушано»); nil — ни разу.
    public var touchedAt: Date?

    public init(track: LibraryTrack, state: PodcastState?) {
        self.track = track
        isPlayed = state?.played ?? false
        position = isPlayed ? nil : state?.resumeSeconds.flatMap { $0 > 0 ? $0 : nil }
        touchedAt = state?.resumeAt
    }

    public var id: String { track.id }
    public var durationSeconds: Double { Double(track.durationMs) / 1_000 }
    /// Начат и не дослушан.
    public var isInProgress: Bool { position != nil }
    /// Сколько осталось, с: прослушан — 0, не начат — вся длина.
    public var remainingSeconds: Double {
        isPlayed ? 0 : max(0, durationSeconds - (position ?? 0))
    }
    /// Доля прослушанного 0…1 (кольцо): прослушан — 1.
    public var progress: Double {
        if isPlayed { return 1 }
        guard let position, durationSeconds > 0 else { return 0 }
        return min(1, max(0, position / durationSeconds))
    }
}

/// План 26: раздел «Подкасты» — отделить от музыки, порядок, «Продолжить», подписи остатка.
public enum PodcastShelf {
    /// Библиотека → музыка (радио, волна, «Треки», «Исполнители», перемешать) и подкасты; порядок сохраняется.
    public static func split(_ tracks: [LibraryTrack]) -> (music: [LibraryTrack], podcasts: [LibraryTrack]) {
        var music: [LibraryTrack] = []
        var podcasts: [LibraryTrack] = []
        for track in tracks {
            if track.isPodcast { podcasts.append(track) } else { music.append(track) }
        }
        return (music, podcasts)
    }

    /// Подкасты в порядке key; podcasts — как из библиотеки (новые сверху): ничьи — новее выше.
    public static func items(_ podcasts: [LibraryTrack], states: [String: PodcastState],
                             sort key: PodcastSortKey) -> [PodcastItem] {
        let items = podcasts.map { PodcastItem(track: $0, state: states[$0.id]) }
        let rank = Dictionary(uniqueKeysWithValues: items.enumerated().map { ($1.id, $0) })
        func newer(_ a: PodcastItem, _ b: PodcastItem) -> Bool { rank[a.id, default: 0] < rank[b.id, default: 0] }
        switch key {
        case .dateAdded:
            return items
        case .title:
            return items.sorted { a, b in
                let order = compare(a.track.title, b.track.title)
                return order == .orderedSame ? newer(a, b) : order == .orderedAscending
            }
        case .duration:
            return items.sorted { a, b in
                a.track.durationMs == b.track.durationMs ? newer(a, b) : a.track.durationMs < b.track.durationMs
            }
        case .channel:
            return items.sorted { a, b in
                switch (a.track.artistName, b.track.artistName) {
                case (nil, nil): return newer(a, b)
                case (nil, _): return false                          // без канала — в конце
                case (_, nil): return true
                case (let x?, let y?):
                    let order = compare(x, y)
                    return order == .orderedSame ? newer(a, b) : order == .orderedAscending
                }
            }
        }
    }

    /// «Продолжить»: начатый и не дослушанный, который слушали последним.
    public static func continueItem(_ items: [PodcastItem]) -> PodcastItem? {
        items.filter(\.isInProgress).max { ($0.touchedAt ?? .distantPast) < ($1.touchedAt ?? .distantPast) }
    }

    /// Подпись строки: «Прослушано», «Осталось 47 мин», не начат — длина («1 ч 12 мин»).
    public static func caption(_ item: PodcastItem) -> String {
        if item.isPlayed { return "Прослушано" }
        if item.isInProgress { return "Осталось \(StatsText.duration(item.remainingSeconds))" }
        return StatsText.duration(item.durationSeconds)
    }

    static func compare(_ a: String, _ b: String) -> ComparisonResult {
        a.compare(b, options: [.caseInsensitive, .numeric, .diacriticInsensitive], range: nil,
                  locale: Locale(identifier: "ru_RU"))
    }
}
