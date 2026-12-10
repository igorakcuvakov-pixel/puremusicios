import Foundation
import Library
import Core

/// Фильтр строк плейлиста и «Мне нравится»: скачанные или ожидающие (они играют потоком). Оба или ни одного — все.
public enum ListFilter: String, Sendable, Hashable, CaseIterable {
    case saved
    case streams

    public var title: String {
        switch self {
        case .saved: "Скачано"
        case .streams: "Потоком"
        }
    }
}

/// Сортировка списков, которые уже в памяти и собраны в Swift (план 27): исполнители (из кредитов треков), плейлисты
/// и строки списков (из `Shelf`). Строки сравниваются `LibraryCollation` — так же, как SQL «Треков»; ничьи — по имени
/// или названию (А → Я), потом id; нет значения — в конце при любом направлении.
public enum LibrarySorting {
    /// Порядок по ключу с «нет значения — в конце» и ничьей `tie` (всегда по возрастанию).
    static func ordered<Item, Value>(_ items: [Item], ascending: Bool, value: (Item) -> Value?,
                                     before: (Value, Value) -> Bool, tie: (Item, Item) -> Bool) -> [Item] {
        let keyed = items.map { (item: $0, value: value($0)) }
        return keyed.sorted { lhs, rhs in
            switch (lhs.value, rhs.value) {
            case (nil, nil): return tie(lhs.item, rhs.item)
            case (nil, _): return false
            case (_, nil): return true
            case let (left?, right?):
                if before(left, right) { return ascending }
                if before(right, left) { return !ascending }
                return tie(lhs.item, rhs.item)
            }
        }.map(\.item)
    }

    static func text(_ lhs: String, _ rhs: String) -> Bool { LibraryCollation.precedes(lhs, rhs) }

    // MARK: - Исполнители

    /// Исполнители библиотеки: имя, число треков, засчитанные прослушивания и последнее — по их трекам (кредиты
    /// трека, как у `LibrarySearch.artists`).
    public static func artists(_ artists: [LibraryArtist], tracks: [LibraryTrack], plays: [String: TrackPlays],
                               by choice: SortChoice<ArtistSortKey>) -> [LibraryArtist] {
        let tie: (LibraryArtist, LibraryArtist) -> Bool = { lhs, rhs in
            let order = LibraryCollation.compare(lhs.name, rhs.name)
            return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
        }
        switch choice.key {
        case .name:
            return ordered(artists, ascending: choice.ascending, value: { $0.name }, before: text, tie: { $0.id < $1.id })
        case .trackCount:
            return ordered(artists, ascending: choice.ascending, value: { $0.trackCount }, before: <, tie: tie)
        case .mostPlayed:
            let stats = artistPlays(tracks: tracks, plays: plays)
            return ordered(artists, ascending: choice.ascending, value: { stats[$0.id]?.listens ?? 0 }, before: <,
                           tie: tie)
        case .recentlyPlayed:
            let stats = artistPlays(tracks: tracks, plays: plays)
            return ordered(artists, ascending: choice.ascending, value: { stats[$0.id]?.lastPlayedAt }, before: <,
                           tie: tie)
        }
    }

    /// Прослушивания исполнителя: сумма засчитанных и последнее по всем его трекам. Ключ — `LibraryArtist.id`.
    public static func artistPlays(tracks: [LibraryTrack], plays: [String: TrackPlays]) -> [String: TrackPlays] {
        var result: [String: TrackPlays] = [:]
        for track in tracks {
            guard let own = plays[track.id] else { continue }
            var keys = Set<String>()
            for credit in ArtistCredit.choices(artist: track.artistName, credits: track.artists) {
                let key = LibrarySearch.normalized(credit.name)
                guard !key.isEmpty, keys.insert(key).inserted else { continue }
                var sum = result[key] ?? TrackPlays(listens: 0, lastPlayedAt: nil)
                sum.listens += own.listens
                sum.lastPlayedAt = latest(sum.lastPlayedAt, own.lastPlayedAt)
                result[key] = sum
            }
        }
        return result
    }

    static func latest(_ lhs: String?, _ rhs: String?) -> String? {
        switch (lhs, rhs) {
        case let (l?, r?): max(l, r)
        default: lhs ?? rhs
        }
    }

    // MARK: - Плейлисты

    /// Плейлисты: дата создания, название, последнее прослушивание любого трека, число треков.
    public static func playlists(_ playlists: [PlaylistSummary], plays: [String: TrackPlays],
                                 by choice: SortChoice<PlaylistSortKey>) -> [PlaylistSummary] {
        let tie: (PlaylistSummary, PlaylistSummary) -> Bool = { lhs, rhs in
            let order = LibraryCollation.compare(lhs.name, rhs.name)
            return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
        }
        switch choice.key {
        case .dateCreated:
            return ordered(playlists, ascending: choice.ascending, value: { $0.createdAt }, before: <, tie: tie)
        case .name:
            return ordered(playlists, ascending: choice.ascending, value: { $0.name }, before: text,
                           tie: { $0.id < $1.id })
        case .recentlyPlayed:
            return ordered(playlists, ascending: choice.ascending, value: { playlist in
                playlist.items.reduce(nil) { latest($0, plays[$1.id]?.lastPlayedAt) }
            }, before: <, tie: tie)
        case .trackCount:
            return ordered(playlists, ascending: choice.ascending, value: { $0.items.count }, before: <, tie: tie)
        }
    }

    // MARK: - Строки списков

    /// Строки плейлиста или «Мне нравится». «Мой порядок» — как пришли (позиции плейлиста), по убыванию — задом
    /// наперёд; дата ♥ без лайка, исполнитель и длительность без значения — в конце.
    public static func items(_ items: [ListedTrack], by choice: SortChoice<ListSortKey>) -> [ListedTrack] {
        let tie: (ListedTrack, ListedTrack) -> Bool = { lhs, rhs in
            let order = LibraryCollation.compare(lhs.title, rhs.title)
            return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
        }
        switch choice.key {
        case .manual:
            return choice.ascending ? items : items.reversed()
        case .dateLiked:
            return ordered(items, ascending: choice.ascending, value: { $0.likedAt }, before: <, tie: tie)
        case .title:
            return ordered(items, ascending: choice.ascending, value: { $0.title }, before: text,
                           tie: { $0.id < $1.id })
        case .artist:
            return ordered(items, ascending: choice.ascending, value: artistName, before: text, tie: tie)
        case .duration:
            return ordered(items, ascending: choice.ascending, value: durationMs, before: <, tie: tie)
        }
    }

    /// Фильтр «Скачано» / «Потоком»: ровно один выбран — только он; иначе все.
    public static func filter(_ items: [ListedTrack], _ filters: Set<ListFilter>) -> [ListedTrack] {
        guard filters.count == 1, let only = filters.first else { return items }
        return items.filter { only == .saved ? !$0.isPending : $0.isPending }
    }

    /// В списке есть и скачанные, и ожидающие — фильтр имеет смысл.
    public static func mixes(_ items: [ListedTrack]) -> Bool {
        items.contains { $0.isPending } && items.contains { !$0.isPending }
    }

    /// Исполнитель для сравнения — как `artist.sort_name` в SQL: без регистра, ё = е («Radiohead» = «radiohead»).
    static func artistName(_ item: ListedTrack) -> String? {
        let name = switch item.content {
        case .saved(let track): track.artistName
        case .pending(let pending): pending.artistName
        }
        return name.map(LibrarySearch.normalized).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Длительность; у ожидающего 0 — неизвестна.
    static func durationMs(_ item: ListedTrack) -> Int? {
        switch item.content {
        case .saved(let track): track.durationMs
        case .pending(let pending): pending.durationMs > 0 ? pending.durationMs : nil
        }
    }
}
