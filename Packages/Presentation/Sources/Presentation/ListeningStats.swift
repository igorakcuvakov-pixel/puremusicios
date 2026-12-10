import Foundation
import Library

/// Строка топа «Итогов»: исполнитель, трек, альбом или открытие. Одинаковое число прослушиваний — одинаковое место.
public struct StatsRank: Equatable, Identifiable, Sendable {
    /// Ключ группы: источник трека, исполнитель или альбом без регистра.
    public var id: String
    public var rank: Int
    public var title: String
    public var subtitle: String?
    public var coverSHA256: String?
    public var artworkURL: URL?
    public var count: Int
    public var seconds: Double
}

/// Столбик: подпись и величина (секунды или число).
public struct StatsBar: Equatable, Identifiable, Sendable {
    public var label: String
    public var value: Double
    public var id: String { label }
}

/// Когда слушаешь: 7 строк (дни недели с первого дня календаря) × 24 часа, прослушанные секунды.
public struct StatsHeatmap: Equatable, Sendable {
    public struct Cell: Equatable, Sendable {
        public var row: Int
        public var hour: Int
    }

    public var cells: [[Double]]
    /// Подписи строк: «Пн» … «Вс» (по первому дню недели календаря).
    public var rowTitles: [String]
    public var maxSeconds: Double
    public var peak: Cell?
    /// «Чаще всего — по пятницам около 22:00»; nil — пусто.
    public var peakText: String?
}

/// Серия дней с музыкой подряд: сколько, первый и последний день (их начала).
public struct StatsStreak: Equatable, Sendable {
    public var days: Int
    public var first: Date
    public var last: Date
}

/// Пропуски за период: сколько из скольких стартов и где в среднем пропускаешь.
public struct StatsSkips: Equatable, Sendable {
    public var skipped: Int
    public var plays: Int
    /// Средняя позиция пропуска, с; nil — позиции не записывались (строки до v12).
    public var averagePosition: Double?
    public var rate: Double { plays > 0 ? Double(skipped) / Double(plays) : 0 }
}

/// Откуда звучало, секунды: файлы библиотеки, потоки, радио и волна.
public struct StatsSources: Equatable, Sendable {
    public var library: Double
    public var stream: Double
    public var radio: Double
    public var total: Double { library + stream + radio }
}

/// Звук по анализу (план 17): темп и тональность засчитанных прослушиваний с анализом.
public struct StatsSound: Equatable, Sendable {
    /// Засчитанных за период и из них с темпом, с тональностью.
    public var listens: Int
    public var withTempo: Int
    public var withKey: Int
    public var averageBPM: Double?
    /// «< 90», «90–109», «110–129», «130–149», «150+»: число прослушиваний.
    public var tempoBins: [StatsBar]
    /// Камелот по частоте (до 5): «8A» — число прослушиваний.
    public var topKeys: [StatsBar]
    /// Доля минора среди прослушиваний с тональностью.
    public var minorShare: Double?
}

/// Выход звука и прослушанные через него секунды.
public struct StatsOutput: Equatable, Sendable {
    public var route: ListeningRoute
    public var seconds: Double
}

/// «Итоги» периода (план 21): только настоящие числа. Блок без данных — nil или пусто, экран его не показывает.
public struct StatsReport: Equatable, Sendable {
    public var period: StatsPeriod
    /// Прослушано всего (все строки, пропуски тоже), с.
    public var totalSeconds: Double
    /// Стартов (строк журнала) и засчитанных прослушиваний (дослушано или ≥ 30 с).
    public var playCount: Int
    public var listenCount: Int
    public var trackCount: Int
    public var artistCount: Int
    public var topArtists: [StatsRank]
    public var topTracks: [StatsRank]
    public var topAlbums: [StatsRank]
    /// Исполнители, впервые услышанные в этом периоде; nil — до периода истории нет (всё было бы «новым»).
    public var discoveries: [StatsRank]?
    public var heatmap: StatsHeatmap
    public var activeDays: Int
    public var longestStreak: StatsStreak?
    /// Дней подряд по сегодня (или по вчера, если сегодня ещё не слушал); только у периода, в котором сегодня.
    public var currentStreak: Int?
    public var skips: StatsSkips?
    public var sources: StatsSources
    public var sound: StatsSound?
    /// Выходы по прослушанным секундам, больше первым; пусто — не записывались.
    public var outputs: [StatsOutput]
    /// По дням недели, по дням месяца, по месяцам года, по годам — прослушанные секунды.
    public var bars: [StatsBar]
    /// План 26: подкасты — отдельной строкой «Подкасты: N ч»; в остальных числах и топах их нет.
    public var podcastSeconds: Double = 0

    /// Совсем нечего показать: ни одного засчитанного прослушивания.
    public var isEmpty: Bool { listenCount == 0 }
}

/// Счёт «Итогов» — чистая функция над журналом (план 21).
public enum ListeningStats {
    /// Засчитанное прослушивание: дослушано или прослушано столько секунд.
    public static let minimumListenSeconds = 30.0
    public static let topLimit = 10
    /// Доля пропусков — от стольких стартов.
    public static let minimumPlaysForSkips = 5
    /// Профиль звука — от стольких прослушиваний с анализом.
    public static let minimumAnalyzed = 3

    public static func isListen(_ play: StatsPlay) -> Bool {
        play.endReason == .finished || play.playedSeconds >= minimumListenSeconds
    }

    /// Исполнитель без регистра и лишних пробелов; пустой — nil.
    static func artistKey(_ artist: String?) -> String? {
        guard let artist else { return nil }
        let key = artist.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
        return key.isEmpty ? nil : key
    }

    public static func report(journal all: StatsJournal, period: StatsPeriod, calendar: Calendar,
                              now: Date) -> StatsReport {
        // План 26: «Итоги» — про музыку; подкасты — только их время.
        var journal = all
        journal.plays = all.plays.filter { !$0.isPodcast }
        let podcastSeconds = all.plays.filter { $0.isPodcast && period.contains($0.startedAt) }
            .reduce(0) { $0 + $1.playedSeconds }
        let rows = journal.plays.filter { period.contains($0.startedAt) }
        let listens = rows.filter(isListen)
        let tracks = groups(listens, key: { $0.itemKey })
        let covers = Dictionary(uniqueKeysWithValues: tracks.map { ($0.key, $0) })
        let artists = artistGroups(listens, covers: covers)
        return StatsReport(
            period: period,
            totalSeconds: rows.reduce(0) { $0 + $1.playedSeconds },
            playCount: rows.count,
            listenCount: listens.count,
            trackCount: tracks.count,
            artistCount: artists.count,
            topArtists: rank(artists, limit: topLimit),
            topTracks: rank(tracks, limit: topLimit),
            topAlbums: rank(groups(listens, key: albumKey, title: { $0.album ?? "" }), limit: topLimit),
            discoveries: discoveries(journal: journal, period: period, artists: artists),
            heatmap: heatmap(rows, calendar: calendar),
            activeDays: Set(listens.map { calendar.startOfDay(for: $0.startedAt) }).count,
            longestStreak: longestStreak(listens, calendar: calendar),
            currentStreak: period.contains(now) ? currentStreak(journal.plays, calendar: calendar, now: now) : nil,
            skips: skips(rows),
            sources: StatsSources(library: seconds(rows, .library), stream: seconds(rows, .stream),
                                  radio: seconds(rows, .radio)),
            sound: sound(listens),
            outputs: outputs(rows),
            bars: bars(rows, period: period, calendar: calendar, firstPlay: journal.plays.first?.startedAt, now: now),
            podcastSeconds: podcastSeconds)
    }

    /// Все исполнители периода местами, как топ отчёта, но без предела 10 (без подкастов): «Любимые исполнители»
    /// в «Моё» целиком.
    public static func artistRanking(journal: StatsJournal, period: StatsPeriod) -> [StatsRank] {
        let listens = journal.plays.filter { !$0.isPodcast && period.contains($0.startedAt) && isListen($0) }
        let tracks = groups(listens, key: { $0.itemKey })
        let covers = Dictionary(uniqueKeysWithValues: tracks.map { ($0.key, $0) })
        return rank(artistGroups(listens, covers: covers), limit: .max)
    }

    // MARK: - Топы

    struct Group {
        var key: String
        var title: String
        var subtitle: String?
        var coverSHA256: String?
        var artworkURL: URL?
        var count = 0
        var seconds = 0.0
    }

    /// Группы по ключу; название, подпись и обложка — из самого свежего прослушивания (обложка библиотеки важнее
    /// картинки потока). Строки идут по времени.
    static func groups(_ listens: [StatsPlay], key: (StatsPlay) -> String?,
                       title: (StatsPlay) -> String = { $0.title }) -> [Group] {
        var byKey: [String: Group] = [:]
        for play in listens {
            guard let k = key(play) else { continue }
            var group = byKey[k] ?? Group(key: k, title: title(play))
            group.title = title(play)
            group.subtitle = play.artist ?? group.subtitle
            if let sha = play.coverSHA256 { group.coverSHA256 = sha }
            if let url = play.artworkURL { group.artworkURL = url }
            group.count += 1
            group.seconds += play.playedSeconds
            byKey[k] = group
        }
        return Array(byKey.values)
    }

    static func albumKey(_ play: StatsPlay) -> String? {
        guard let album = play.album?.trimmingCharacters(in: .whitespacesAndNewlines), !album.isEmpty else { return nil }
        return album.lowercased() + "\u{1}" + (artistKey(play.artist) ?? "")
    }

    /// Исполнители: название — свежее написание, обложка — их самого слушаемого трека.
    static func artistGroups(_ listens: [StatsPlay], covers: [String: Group]) -> [Group] {
        var result = groups(listens, key: { artistKey($0.artist) }, title: { $0.artist ?? "" })
        var topItem: [String: (key: String, count: Int)] = [:]
        var itemCounts: [String: [String: Int]] = [:]
        for play in listens {
            guard let artist = artistKey(play.artist) else { continue }
            let count = (itemCounts[artist]?[play.itemKey] ?? 0) + 1
            itemCounts[artist, default: [:]][play.itemKey] = count
            if count >= (topItem[artist]?.count ?? 0) { topItem[artist] = (play.itemKey, count) }
        }
        for i in result.indices {
            result[i].subtitle = nil
            guard let item = topItem[result[i].key].flatMap({ covers[$0.key] }) else { continue }
            result[i].coverSHA256 = item.coverSHA256
            result[i].artworkURL = item.artworkURL
        }
        return result
    }

    /// Число прослушиваний ↓, секунды ↓, название, ключ. Место — по числу: 5, 5, 3 → 1, 1, 3.
    static func rank(_ groups: [Group], limit: Int) -> [StatsRank] {
        let sorted = groups.sorted { a, b in
            if a.count != b.count { return a.count > b.count }
            if a.seconds != b.seconds { return a.seconds > b.seconds }
            let (ta, tb) = (a.title.lowercased(), b.title.lowercased())
            return ta != tb ? ta < tb : a.key < b.key
        }
        var result: [StatsRank] = []
        for (index, group) in sorted.prefix(limit).enumerated() {
            let place = index > 0 && sorted[index - 1].count == group.count ? result[index - 1].rank : index + 1
            result.append(StatsRank(id: group.key, rank: place, title: group.title, subtitle: group.subtitle,
                                    coverSHA256: group.coverSHA256, artworkURL: group.artworkURL, count: group.count,
                                    seconds: group.seconds))
        }
        return result
    }

    /// Первое засчитанное прослушивание исполнителя за всю историю — в периоде. До периода истории нет — nil.
    static func discoveries(journal: StatsJournal, period: StatsPeriod, artists: [Group]) -> [StatsRank]? {
        guard let start = period.start,
              let history = journal.plays.first(where: isListen)?.startedAt, history < start else { return nil }
        var first: [String: Date] = [:]
        for play in journal.plays where isListen(play) {
            guard let key = artistKey(play.artist), first[key] == nil else { continue }
            first[key] = play.startedAt
        }
        let fresh = artists.filter { first[$0.key].map(period.contains) == true }
        return rank(fresh, limit: topLimit)
    }

    // MARK: - Когда

    /// Час и день недели — по смещению пояса в момент прослушивания (строки до v12 — пояс календаря).
    static func heatmap(_ rows: [StatsPlay], calendar: Calendar) -> StatsHeatmap {
        let order = (0..<7).map { (calendar.firstWeekday - 1 + $0) % 7 + 1 }
        var rowOf: [Int: Int] = [:]
        for (row, weekday) in order.enumerated() { rowOf[weekday] = row }
        var cells = Array(repeating: Array(repeating: 0.0, count: 24), count: 7)
        var zoned: [Int: Calendar] = [:]
        for play in rows where play.playedSeconds > 0 {
            var local = calendar
            if let offset = play.utcOffset {
                if let cached = zoned[offset] {
                    local = cached
                } else if let zone = TimeZone(secondsFromGMT: offset) {
                    local.timeZone = zone
                    zoned[offset] = local
                }
            }
            let parts = local.dateComponents([.weekday, .hour], from: play.startedAt)
            guard let weekday = parts.weekday, let row = rowOf[weekday], let hour = parts.hour else { continue }
            cells[row][hour] += play.playedSeconds
        }
        var peak: StatsHeatmap.Cell?
        var best = 0.0
        for row in 0..<7 {
            for hour in 0..<24 where cells[row][hour] > best {
                best = cells[row][hour]
                peak = StatsHeatmap.Cell(row: row, hour: hour)
            }
        }
        let text = peak.map {
            "Чаще всего — по \(StatsText.weekdaysDativePlural[order[$0.row] - 1]) около \($0.hour):00"
        }
        return StatsHeatmap(cells: cells, rowTitles: order.map { StatsText.weekdaysShort[$0 - 1] }, maxSeconds: best,
                            peak: peak, peakText: text)
    }

    /// Самая длинная серия дней подряд в периоде; при равных — последняя. Сутки — календарные.
    static func longestStreak(_ listens: [StatsPlay], calendar: Calendar) -> StatsStreak? {
        let days = Set(listens.map { calendar.startOfDay(for: $0.startedAt) }).sorted()
        guard let first = days.first else { return nil }
        var best = StatsStreak(days: 1, first: first, last: first)
        var run = best
        for day in days.dropFirst() {
            if calendar.date(byAdding: .day, value: 1, to: run.last) == day {
                run.days += 1
                run.last = day
            } else {
                run = StatsStreak(days: 1, first: day, last: day)
            }
            if run.days >= best.days { best = run }
        }
        return best
    }

    /// Дней подряд по сегодня; сегодня ещё не слушал — по вчера. Ни вчера, ни сегодня — 0.
    static func currentStreak(_ plays: [StatsPlay], calendar: Calendar, now: Date) -> Int {
        let days = Set(plays.filter(isListen).map { calendar.startOfDay(for: $0.startedAt) })
        var day = calendar.startOfDay(for: now)
        if !days.contains(day) {
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: day) else { return 0 }
            day = yesterday
        }
        var count = 0
        while days.contains(day) {
            count += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: day) else { break }
            day = previous
        }
        return count
    }

    // MARK: - Как

    static func skips(_ rows: [StatsPlay]) -> StatsSkips? {
        guard rows.count >= minimumPlaysForSkips else { return nil }
        let skipped = rows.filter { $0.endReason == .skipped }
        let positions = skipped.compactMap(\.endPosition)
        return StatsSkips(skipped: skipped.count, plays: rows.count,
                          averagePosition: positions.isEmpty ? nil : positions.reduce(0, +) / Double(positions.count))
    }

    static func seconds(_ rows: [StatsPlay], _ source: PlaySource) -> Double {
        rows.filter { $0.source == source }.reduce(0) { $0 + $1.playedSeconds }
    }

    static let tempoBins: [(label: String, range: Range<Double>)] = [
        ("< 90", 0..<90), ("90–109", 90..<110), ("110–129", 110..<130), ("130–149", 130..<150),
        ("150+", 150..<Double.infinity),
    ]

    static func sound(_ listens: [StatsPlay]) -> StatsSound? {
        let tempos = listens.compactMap(\.tempoBPM)
        var keys: [String: Int] = [:]
        var minor = 0
        var keyed = 0
        for play in listens {
            guard let pc = play.keyPitchClass, let isMinor = play.keyMinor else { continue }
            keyed += 1
            if isMinor { minor += 1 }
            keys[StatsText.camelot(pitchClass: pc, minor: isMinor), default: 0] += 1
        }
        guard tempos.count >= minimumAnalyzed || keyed >= minimumAnalyzed else { return nil }
        let bins = tempoBins.map { bin in
            StatsBar(label: bin.label, value: Double(tempos.filter { bin.range.contains($0) }.count))
        }
        let top = keys.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(5).map { StatsBar(label: $0.key, value: Double($0.value)) }
        return StatsSound(listens: listens.count, withTempo: tempos.count, withKey: keyed,
                          averageBPM: tempos.isEmpty ? nil : tempos.reduce(0, +) / Double(tempos.count),
                          tempoBins: tempos.isEmpty ? [] : bins, topKeys: Array(top),
                          minorShare: keyed > 0 ? Double(minor) / Double(keyed) : nil)
    }

    static func outputs(_ rows: [StatsPlay]) -> [StatsOutput] {
        var byRoute: [ListeningRoute: Double] = [:]
        for play in rows where play.playedSeconds > 0 {
            guard let route = play.route else { continue }
            byRoute[route, default: 0] += play.playedSeconds
        }
        return byRoute.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key.rawValue < $1.key.rawValue }
            .map { StatsOutput(route: $0.key, seconds: $0.value) }
    }

    // MARK: - Столбики

    /// Неделя — по дням недели, месяц — по числам, год — по месяцам, всё время — по годам (от первого прослушивания).
    static func bars(_ rows: [StatsPlay], period: StatsPeriod, calendar: Calendar, firstPlay: Date?,
                     now: Date) -> [StatsBar] {
        switch period.kind {
        case .week:
            let order = (0..<7).map { (calendar.firstWeekday - 1 + $0) % 7 + 1 }
            var values = Array(repeating: 0.0, count: 7)
            for play in rows {
                let weekday = calendar.component(.weekday, from: play.startedAt)
                if let i = order.firstIndex(of: weekday) { values[i] += play.playedSeconds }
            }
            return zip(order, values).map { StatsBar(label: StatsText.weekdaysShort[$0 - 1], value: $1) }
        case .month:
            let count = period.start.flatMap { calendar.range(of: .day, in: .month, for: $0)?.count } ?? 31
            var values = Array(repeating: 0.0, count: count)
            for play in rows {
                let day = calendar.component(.day, from: play.startedAt)
                if values.indices.contains(day - 1) { values[day - 1] += play.playedSeconds }
            }
            return values.enumerated().map { StatsBar(label: "\($0.offset + 1)", value: $0.element) }
        case .year:
            var values = Array(repeating: 0.0, count: 12)
            for play in rows { values[calendar.component(.month, from: play.startedAt) - 1] += play.playedSeconds }
            return values.enumerated().map { StatsBar(label: StatsText.monthsShort[$0.offset], value: $0.element) }
        case .all:
            guard let firstPlay else { return [] }
            let first = calendar.component(.year, from: firstPlay)
            let last = max(first, calendar.component(.year, from: now))
            var values = Array(repeating: 0.0, count: last - first + 1)
            for play in rows {
                let i = calendar.component(.year, from: play.startedAt) - first
                if values.indices.contains(i) { values[i] += play.playedSeconds }
            }
            return values.enumerated().map { StatsBar(label: "\(first + $0.offset)", value: $0.element) }
        }
    }
}
