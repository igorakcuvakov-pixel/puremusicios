import Foundation
import Synchronization
import Sourcing

/// Популярность на странице исполнителя (решение пользователя 2026-12-08): «Все треки» — по прослушиваниям, у строк —
/// счётчик и стрелка места с прошлого снимка: зелёная ▲ (поднялась), красная ▼ (опустилась), «новое» (в прошлом
/// снимке песни не было). Снимки — свои, локальные: первый визит стрелок не показывает, истории ещё нет.

/// Изменение места песни с прошлого снимка (≈ сутки назад или раньше).
public enum RankChange: Equatable, Sendable {
    /// Поднялась на столько мест.
    case up(Int)
    /// Опустилась на столько мест.
    case down(Int)
    /// В прошлом снимке её не было.
    case new

    /// Для VoiceOver: «поднялся на 3», «опустился на 2», «новое».
    public var accessibilityLabel: String {
        switch self {
        case .up(let places): "поднялся на \(places)"
        case .down(let places): "опустился на \(places)"
        case .new: "новое"
        }
    }
}

/// Что показать у строки списка исполнителя: прослушивания и стрелку места.
public struct TrackPopularity: Equatable, Sendable {
    public var plays: Int?
    public var change: RankChange?

    public init(plays: Int?, change: RankChange?) {
        self.plays = plays
        self.change = change
    }

    public var isEmpty: Bool { plays == nil && change == nil }
}

/// Снимок мест одного списка исполнителя: ключ песни (`ArtistTrack.key`, нормализованное название) → место (с 1)
/// и прослушивания, если известны.
public struct PopularitySnapshot: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public var rank: Int
        public var plays: Int?

        public init(rank: Int, plays: Int?) {
            self.rank = rank
            self.plays = plays
        }

        enum CodingKeys: String, CodingKey {
            case rank = "r", plays = "p"
        }
    }

    public var takenAt: Date
    public var entries: [String: Entry]
    /// Сколько песен было в списке. Больше, чем `entries`, — хвост за пределом записи не сохранён.
    public var total: Int

    enum CodingKeys: String, CodingKey {
        case takenAt = "at", entries = "e", total = "n"
    }

    /// Снимок списка по порядку: место — позиция с 1; повтор ключа — первое место. Записывается не больше `limit`
    /// первых песен.
    public init(ranking: [(key: String, plays: Int?)], at date: Date,
                limit: Int = ArtistPopularityHistory.entriesLimit) {
        var entries: [String: Entry] = [:]
        for (offset, item) in ranking.prefix(limit).enumerated() where entries[item.key] == nil {
            entries[item.key] = Entry(rank: offset + 1, plays: item.plays)
        }
        self.takenAt = date
        self.entries = entries
        self.total = ranking.count
    }

    /// Хвост списка не записан (список длиннее предела).
    public var isTruncated: Bool { total > entries.count }

    /// Стрелка для песни на месте `rank` относительно этого (прошлого) снимка: выше — ▲, ниже — ▼, на том же — nil.
    /// Песни не было — «новое»; но если хвост прошлого снимка не записан, её отсутствие ничего не значит — nil.
    public func change(of key: String, rank: Int) -> RankChange? {
        guard let before = entries[key] else { return isTruncated ? nil : .new }
        if before.rank > rank { return .up(before.rank - rank) }
        if before.rank < rank { return .down(rank - before.rank) }
        return nil
    }

    /// «Популярное» канала: место — порядок YouTube Music, счётчик — из строки.
    public static func top(of page: ArtistPage, at date: Date) -> PopularitySnapshot {
        PopularitySnapshot(ranking: page.topTracks.map { (TitleMatching.normalized($0.title), page.topPlays[$0.id]) },
                           at: date)
    }

    /// «Все треки» в порядке популярности: только песни с сигналом (счётчик или место в «Популярном») — у остальных
    /// место — это дата релиза, а не популярность.
    public static func allTracks(_ tracks: [ArtistTrack], at date: Date) -> PopularitySnapshot {
        PopularitySnapshot(ranking: tracks.filter(\.isRanked).map { ($0.key, $0.plays) }, at: date)
    }

    /// Стрелки списка относительно этого снимка: id строки → изменение (у кого места не поменялись — нет в словаре).
    public func changes<Item>(of items: [Item], key: (Item) -> String, id: (Item) -> String) -> [String: RankChange] {
        var result: [String: RankChange] = [:]
        for (offset, item) in items.enumerated() {
            if let change = change(of: key(item), rank: offset + 1) { result[id(item)] = change }
        }
        return result
    }
}

/// История мест «Популярного» и «Всех треков» по исполнителям (browseID канала) — для стрелок ▲▼. Свой файл JSON
/// в Application Support, не база: это подсказка, потеря файла — только стрелки пропадут до следующего дня.
///
/// Снимок списка пишется не чаще раза в календарный день (остаётся первый за день: с ним завтрашний визит сравнится
/// через ≈ сутки). Предел: `snapshotsLimit` снимков на список, `entriesLimit` песен в снимке, `artistsLimit`
/// исполнителей (давно не обновлявшиеся уходят первыми). Худший случай ≈ 60 × 4 × 300 записей ≈ 3 МБ, обычно —
/// десятки КБ.
public final class ArtistPopularityHistory: Sendable {
    public enum List: String, Codable, Sendable {
        /// «Популярное» канала (пишется при каждой загрузке страницы — и предзагрузкой тоже).
        case top
        /// «Все треки» (пишется, когда собраны все релизы).
        case all
    }

    public static let snapshotsLimit = 4
    public static let entriesLimit = 300
    public static let artistsLimit = 60
    /// Сравниваем со снимком не моложе этого: ≈ сутки, с запасом на «вчера, но чуть позже».
    public static let baselineAge: TimeInterval = 20 * 3_600

    struct Artist: Codable, Equatable {
        var top: [PopularitySnapshot] = []
        var all: [PopularitySnapshot] = []
        /// Последняя запись — для вытеснения давних исполнителей.
        var touched: Date

        subscript(list: List) -> [PopularitySnapshot] {
            get { list == .top ? top : all }
            set { if list == .top { top = newValue } else { all = newValue } }
        }
    }

    struct Store: Codable, Equatable {
        var version = 1
        var artists: [String: Artist] = [:]
    }

    private let file: URL
    private let calendar: Calendar
    /// nil — файл ещё не читали (читается при первом обращении, не при запуске).
    private let state = Mutex<Store?>(nil)

    public init(file: URL, calendar: Calendar = .current) {
        self.file = file
        self.calendar = calendar
    }

    /// Записать снимок списка, если в этот календарный день его у списка ещё нет. true — записан.
    @discardableResult
    public func record(_ snapshot: PopularitySnapshot, list: List, artist: String) -> Bool {
        guard !snapshot.entries.isEmpty else { return false }
        return state.withLock { cached in
            var store = cached ?? load()
            var entry = store.artists[artist] ?? Artist(touched: snapshot.takenAt)
            if let last = entry[list].last, calendar.isDate(last.takenAt, inSameDayAs: snapshot.takenAt) {
                cached = store
                return false
            }
            entry[list] = Array((entry[list] + [snapshot]).sorted { $0.takenAt < $1.takenAt }.suffix(Self.snapshotsLimit))
            entry.touched = max(entry.touched, snapshot.takenAt)
            store.artists[artist] = entry
            if store.artists.count > Self.artistsLimit {
                let stale = store.artists.sorted { $0.value.touched < $1.value.touched }
                    .prefix(store.artists.count - Self.artistsLimit).map(\.key)
                for key in stale { store.artists[key] = nil }
            }
            cached = store
            save(store)
            return true
        }
    }

    /// Прошлый снимок для стрелок: последний, снятый не позже `now − baselineAge`. nil — истории ещё нет (первый визит
    /// или все снимки сегодняшние): стрелок не показываем.
    public func baseline(list: List, artist: String, now: Date) -> PopularitySnapshot? {
        let edge = now.addingTimeInterval(-Self.baselineAge)
        return snapshots(list: list, artist: artist).last { $0.takenAt <= edge }
    }

    /// Снимки списка, от старых к новым.
    public func snapshots(list: List, artist: String) -> [PopularitySnapshot] {
        state.withLock { cached in
            let store = cached ?? load()
            cached = store
            return store.artists[artist]?[list] ?? []
        }
    }

    /// Исполнители в истории.
    public var artists: Set<String> {
        state.withLock { cached in
            let store = cached ?? load()
            cached = store
            return Set(store.artists.keys)
        }
    }

    private func load() -> Store {
        guard let data = try? Data(contentsOf: file),
              let store = try? JSONDecoder().decode(Store.self, from: data), store.version == 1 else { return Store() }
        return store
    }

    private func save(_ store: Store) {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(store).write(to: file, options: .atomic)
    }
}

extension Formatting {
    /// Прослушивания коротко, для подписи строки: 955 → «955», 8 200 → «8,2 тыс.», 364 000 → «364 тыс.»,
    /// 9 700 000 → «9,7 млн», 2 400 000 000 → «2,4 млрд». Десятые — только меньше 10 единиц и без «,0»;
    /// 999 600 → «1 млн», а не «1000 тыс.». Между числом и единицей — неразрывный пробел.
    public static func plays(_ count: Int) -> String {
        let value = Double(max(count, 0))
        guard value >= 1_000 else { return String(max(count, 0)) }
        let units: [(scale: Double, name: String)] = [(1e9, "млрд"), (1e6, "млн"), (1e3, "тыс.")]
        var index = units.firstIndex { value >= $0.scale } ?? units.count - 1
        if index > 0, (value / units[index].scale).rounded() >= 1_000 { index -= 1 }
        let scaled = value / units[index].scale
        let number: String
        if scaled < 9.95 {
            let tenths = (scaled * 10).rounded()
            number = tenths.truncatingRemainder(dividingBy: 10) == 0 ? String(Int(tenths / 10)) : decimal(tenths / 10)
        } else {
            number = String(Int(scaled.rounded()))
        }
        return number + "\u{00A0}" + units[index].name
    }

    /// «2,4 млрд прослушиваний», «1 прослушивание», «3 прослушивания» — для VoiceOver.
    public static func playsSpoken(_ count: Int) -> String {
        let word = switch (count >= 1_000, count % 10, count % 100) {
        case (true, _, _), (_, _, 11...14): "прослушиваний"
        case (_, 1, _): "прослушивание"
        case (_, 2...4, _): "прослушивания"
        default: "прослушиваний"
        }
        return plays(count) + " " + word
    }
}
