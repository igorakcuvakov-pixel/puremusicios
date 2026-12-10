import Foundation
import Testing
import Library
@testable import Presentation

/// План 21: счёт «Итогов» на синтетическом журнале — точные числа.
struct ListeningStatsTests {
    static let moscow = StatsPeriodTests.calendar()
    static let berlin = StatsPeriodTests.calendar("Europe/Berlin")

    static func at(_ cal: Calendar, _ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> Date {
        StatsPeriodTests.date(cal, y, m, d, h, min)
    }

    static func at(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> Date {
        at(moscow, y, m, d, h, min)
    }

    static func play(_ id: String, _ key: String, _ title: String, _ artist: String?, album: String? = nil,
                     at: Date, played: Double, _ reason: PlayEndReason = .finished, source: PlaySource = .library,
                     route: ListeningRoute? = nil, offset: Int? = nil, end: Double? = nil, tempo: Double? = nil,
                     key pc: Int? = nil, minor: Bool? = nil, cover: String? = nil) -> StatsPlay {
        StatsPlay(id: id, itemKey: key, title: title, artist: artist, album: album, coverSHA256: cover,
                  startedAt: at, playedSeconds: played, endReason: reason, source: source, route: route,
                  utcOffset: offset, endPosition: end, tempoBPM: tempo, keyPitchClass: pc, keyMinor: minor)
    }

    static func journal(_ plays: [StatsPlay]) -> StatsJournal {
        StatsJournal(plays: plays.sorted { $0.startedAt < $1.startedAt }, marks: [], events: [])
    }

    /// Пример плана: неделя 30.11–06.12.2026, сейчас сб 05.12 12:00.
    static let week: [StatsPlay] = [
        play("p1", "yt:k", "Кукушка", "Кино", at: at(2026, 11, 30, 20), played: 200, cover: "k"),
        play("p2", "yt:k", "Кукушка", "Кино", at: at(2026, 12, 1, 21), played: 200, cover: "k"),
        play("p3", "yt:g", "Группа крови", "Кино", at: at(2026, 12, 2, 8), played: 45, .skipped, end: 45),
        play("p4", "yt:v", "Выхода нет", "Сплин", at: at(2026, 12, 2, 8, 5), played: 12, .skipped, end: 12),
        play("p5", "yt:o", "Орбит без сахара", "Сплин", at: at(2026, 12, 3, 22), played: 180, cover: "o"),
    ]

    func report(_ plays: [StatsPlay], _ kind: StatsPeriodKind = .week, at date: Date = at(2026, 12, 5, 12),
                now: Date = at(2026, 12, 5, 12), calendar: Calendar = moscow) -> StatsReport {
        ListeningStats.report(journal: Self.journal(plays),
                              period: StatsPeriod.containing(date, kind: kind, calendar: calendar),
                              calendar: calendar, now: now)
    }

    /// «Плейлист дня» (`.daily`): откуда звучало считается по файлу/потоку, а не по контексту — плеи дня идут в «Своё» и
    /// «Потоки», не в «Радио и волну», и участвуют в топах как обычные прослушивания.
    @Test func dailyPlaylistPlaysCountBySourceNotContext() {
        func daily(_ id: String, _ key: String, _ title: String, at date: Date, played: Double,
                   source: PlaySource) -> StatsPlay {
            var p = Self.play(id, key, title, "Кино", at: date, played: played, source: source)
            p.context = .daily
            return p
        }
        let plays = [
            daily("d1", "yt:k", "Кукушка", at: Self.at(2026, 12, 3, 9), played: 200, source: .library),
            daily("d2", "yt:g", "Группа крови", at: Self.at(2026, 12, 3, 9, 5), played: 120, source: .stream),
            Self.play("d3", "yt:o", "Орбит", "Сплин", at: Self.at(2026, 12, 3, 10), played: 50, source: .radio),
        ]
        let r = report(plays)
        #expect(r.sources == StatsSources(library: 200, stream: 120, radio: 50))
        #expect(r.playCount == 3 && r.listenCount == 3)
        #expect(r.topTracks.count == 3)
        #expect(r.topArtists.first?.title == "Кино" && r.topArtists.first?.count == 2)
    }

    @Test func weekTotalsTopsSkipsAndDays() {
        let r = report(Self.week)
        #expect(r.totalSeconds == 637 && StatsText.duration(r.totalSeconds) == "10 мин")
        #expect(r.playCount == 5 && r.listenCount == 4)                        // 12 с — не прослушивание
        #expect(r.trackCount == 3 && r.artistCount == 2)
        #expect(r.topTracks.map(\.title) == ["Кукушка", "Орбит без сахара", "Группа крови"])
        #expect(r.topTracks.map(\.rank) == [1, 2, 2])
        #expect(r.topTracks.map(\.count) == [2, 1, 1])
        #expect(r.topTracks.first?.seconds == 400 && r.topTracks.first?.coverSHA256 == "k")
        #expect(r.topArtists.map(\.title) == ["Кино", "Сплин"] && r.topArtists.map(\.count) == [3, 1])
        #expect(r.topArtists.map(\.coverSHA256) == ["k", "o"])                  // обложка самого слушаемого трека
        let skips = r.skips
        #expect(skips?.skipped == 2 && skips?.plays == 5 && skips?.averagePosition == 28.5)
        #expect(StatsText.percent(skips?.rate ?? 0) == "40 %")
        #expect(r.activeDays == 4)
        #expect(r.longestStreak == StatsStreak(days: 4, first: Self.at(2026, 11, 30), last: Self.at(2026, 12, 3)))
        #expect(r.currentStreak == 0)                                           // ни вчера, ни сегодня
        #expect(r.heatmap.peak == StatsHeatmap.Cell(row: 0, hour: 20))         // пн 20 и вт 21 поровну — первый
        #expect(r.heatmap.peakText == "Чаще всего — по понедельникам около 20:00")
        #expect(r.heatmap.rowTitles == ["Пн", "Вт", "Ср", "Чт", "Пт", "Сб", "Вс"])
        #expect(r.heatmap.cells[2][8] == 57)
        #expect(r.bars.map(\.value) == [200, 200, 57, 180, 0, 0, 0])
        #expect(r.sources == StatsSources(library: 637, stream: 0, radio: 0))
        #expect(r.discoveries == nil)                                           // до недели истории нет
        #expect(r.sound == nil && r.outputs.isEmpty && !r.isEmpty)
    }

    @Test func topNWithTiesSharesThePlaceAndCutsExactlyN() {
        typealias G = ListeningStats.Group
        let groups = [G(key: "a", title: "Zeta", count: 5, seconds: 1_000), G(key: "b", title: "Bravo", count: 5, seconds: 900),
                      G(key: "c", title: "alpha", count: 5, seconds: 900), G(key: "d", title: "D", count: 3, seconds: 10),
                      G(key: "e", title: "E", count: 3, seconds: 5), G(key: "f", title: "F", count: 1, seconds: 500)]
        let four = ListeningStats.rank(groups, limit: 4)
        #expect(four.map(\.id) == ["a", "c", "b", "d"])                          // равные секунды — по названию
        #expect(four.map(\.rank) == [1, 1, 1, 4])
        #expect(ListeningStats.rank(groups, limit: 10).map(\.rank) == [1, 1, 1, 4, 4, 6])
    }

    @Test func streamLaterSavedIsOneTrackAndAlbumsGroupByArtist() {
        let plays = [
            Self.play("p1", "yt:k", "Кукушка (клип)", "Кино", at: Self.at(2026, 12, 1, 10), played: 200),
            Self.play("p2", "yt:k", "Кукушка", "Кино", album: "Чёрный альбом", at: Self.at(2026, 12, 2, 10),
                      played: 200),
            Self.play("p3", "yt:x", "Красная-красная кровь", "кино ", album: "Чёрный альбом",
                      at: Self.at(2026, 12, 3, 10), played: 100),
            Self.play("p4", "yt:z", "Другое", "Земфира", album: "Чёрный альбом", at: Self.at(2026, 12, 3, 11),
                      played: 100),
        ]
        let r = report(plays)
        #expect(r.topTracks.first?.title == "Кукушка" && r.topTracks.first?.count == 2)   // свежее название
        #expect(r.artistCount == 2)                                             // «кино » и «Кино» — один
        #expect(r.topAlbums.map(\.title) == ["Чёрный альбом", "Чёрный альбом"])
        #expect(r.topAlbums.map(\.count) == [2, 1])                             // у Кино и у Земфиры — разные
        #expect(r.topAlbums.first?.subtitle == "кино ")
    }

    @Test func discoveriesAreFirstEverListensOfTheWeek() {
        let plays = Self.week + [
            Self.play("old", "yt:k", "Кукушка", "Кино", at: Self.at(2026, 11, 10, 12), played: 200),
            Self.play("z1", "yt:z", "Хочешь", "Земфира", at: Self.at(2026, 12, 4, 9), played: 10, .skipped),
        ]
        let r = report(plays)
        #expect(r.discoveries?.map(\.title) == ["Сплин"])                       // Земфира 10 с — не прослушивание
        #expect(r.discoveries?.first?.count == 1)
        #expect(report(plays, .all).discoveries == nil)
    }

    /// Час и день недели — по поясу в момент прослушивания: 05.12 21:30Z в Москве — вс 00:30, в Нью-Йорке — сб 16:30.
    @Test func heatmapUsesTheZoneOfTheMoment() {
        let instant = Date(timeIntervalSince1970: 1_796_506_200)              // 2026-12-05T21:30:00Z
        let home = report([Self.play("m", "yt:a", "A", "X", at: instant, played: 300, offset: 10_800)])
        #expect(home.heatmap.cells[6][0] == 300)
        let trip = report([Self.play("n", "yt:a", "A", "X", at: instant, played: 300, offset: -18_000)])
        #expect(trip.heatmap.cells[5][16] == 300)
        #expect(trip.heatmap.peakText == "Чаще всего — по субботам около 16:00")
        let old = report([Self.play("o", "yt:a", "A", "X", at: instant, played: 300)])   // строка до v12
        #expect(old.heatmap.cells[6][0] == 300)
    }

    /// Европа/Берлин: 27.03 23:50 и 28.03 00:10 — два дня; 29.03 — переход на летнее время; 30.03 00:30; 01.04.
    @Test func streaksCrossMidnightAndDaylightSaving() {
        let cal = Self.berlin
        let plays = [
            Self.play("a", "k1", "A", "X", at: Self.at(cal, 2026, 3, 27, 23, 50), played: 60),
            Self.play("b", "k1", "A", "X", at: Self.at(cal, 2026, 3, 28, 0, 10), played: 60),
            Self.play("c", "k1", "A", "X", at: Self.at(cal, 2026, 3, 29, 12), played: 60),
            Self.play("d", "k1", "A", "X", at: Self.at(cal, 2026, 3, 30, 0, 30), played: 60),
            Self.play("e", "k1", "A", "X", at: Self.at(cal, 2026, 4, 1, 10), played: 60),
        ]
        let month = report(plays, .month, at: Self.at(cal, 2026, 3, 15), now: Self.at(cal, 2026, 4, 2, 9), calendar: cal)
        #expect(month.longestStreak == StatsStreak(days: 4, first: Self.at(cal, 2026, 3, 27),
                                                   last: Self.at(cal, 2026, 3, 30)))
        #expect(month.activeDays == 4 && month.currentStreak == nil)            // сегодня не в марте
        let april = report(plays, .month, at: Self.at(cal, 2026, 4, 2), now: Self.at(cal, 2026, 4, 2, 9), calendar: cal)
        #expect(april.currentStreak == 1)                                       // вчера было, 31.03 — нет
        let onMonday = report(plays, .week, at: Self.at(cal, 2026, 3, 30, 18), now: Self.at(cal, 2026, 3, 30, 18),
                              calendar: cal)
        #expect(onMonday.currentStreak == 4)
    }

    @Test func skipPositionsSourcesAndOutputs() {
        let plays = [
            Self.play("1", "a", "A", "X", at: Self.at(2026, 12, 1, 9), played: 30, .skipped, route: .headphones, end: 30),
            Self.play("2", "b", "B", "X", at: Self.at(2026, 12, 1, 10), played: 60, .skipped, source: .stream,
                      route: .headphones, end: 60),
            Self.play("3", "c", "C", "X", at: Self.at(2026, 12, 1, 11), played: 20, .skipped, source: .radio),
            Self.play("4", "d", "D", "X", at: Self.at(2026, 12, 1, 12), played: 300, source: .radio, route: .car),
            Self.play("5", "e", "E", "X", at: Self.at(2026, 12, 1, 13), played: 200, source: .stream),
            Self.play("6", "f", "F", "X", at: Self.at(2026, 12, 1, 14), played: 100),
        ]
        let r = report(plays)
        #expect(r.skips == StatsSkips(skipped: 3, plays: 6, averagePosition: 45))   // позиция третьего не записана
        #expect(r.skips?.rate == 0.5)
        #expect(r.sources == StatsSources(library: 130, stream: 260, radio: 320))
        #expect(r.outputs == [StatsOutput(route: .car, seconds: 300), StatsOutput(route: .headphones, seconds: 90)])
        #expect(report(Array(plays.prefix(4))).skips == nil)                    // меньше пяти стартов
    }

    @Test func soundProfileFromAnalysis() {
        let plays = [
            Self.play("1", "a", "A", "X", at: Self.at(2026, 12, 1, 9), played: 200, tempo: 118, key: 9, minor: true),
            Self.play("2", "b", "B", "X", at: Self.at(2026, 12, 1, 10), played: 200, tempo: 120, key: 9, minor: true),
            Self.play("3", "c", "C", "X", at: Self.at(2026, 12, 1, 11), played: 200, tempo: 140, key: 0, minor: false),
            Self.play("4", "d", "D", "X", at: Self.at(2026, 12, 1, 12), played: 200),                 // поток без анализа
            Self.play("5", "e", "E", "X", at: Self.at(2026, 12, 1, 13), played: 5, .skipped, tempo: 60),  // не в счёт
        ]
        let sound = report(plays).sound
        #expect(sound?.listens == 4 && sound?.withTempo == 3 && sound?.withKey == 3)
        #expect(sound?.averageBPM == 126)
        #expect(sound?.tempoBins.map(\.value) == [0, 0, 2, 1, 0])
        #expect(sound?.topKeys == [StatsBar(label: "8A", value: 2), StatsBar(label: "8B", value: 1)])
        #expect(sound?.minorShare == 2.0 / 3.0)
        #expect(report(Array(plays.prefix(2))).sound == nil)                    // мало анализа — блока нет
    }

    @Test func yearHasMonthBarsAndAllTimeHasYears() {
        let plays = [
            Self.play("1", "a", "A", "X", at: Self.at(2025, 6, 1, 9), played: 100),
            Self.play("2", "a", "A", "X", at: Self.at(2026, 1, 15, 9), played: 200),
            Self.play("3", "a", "A", "X", at: Self.at(2026, 12, 1, 9), played: 300),
        ]
        let year = report(plays, .year)
        #expect(year.bars.count == 12 && year.bars[0] == StatsBar(label: "янв", value: 200))
        #expect(year.bars[11].value == 300 && year.totalSeconds == 500)
        let all = report(plays, .all)
        #expect(all.bars == [StatsBar(label: "2025", value: 100), StatsBar(label: "2026", value: 500)])
        let month = report(plays, .month)
        #expect(month.bars.count == 31 && month.bars[0].value == 300)
    }

    @Test func emptyPeriodShowsNothingFake() {
        let r = report(Self.week, .week, at: Self.at(2026, 11, 20), now: Self.at(2026, 12, 5, 12))
        #expect(r.isEmpty && r.totalSeconds == 0 && r.playCount == 0)
        #expect(r.topTracks.isEmpty && r.topArtists.isEmpty && r.topAlbums.isEmpty)
        #expect(r.heatmap.maxSeconds == 0 && r.heatmap.peakText == nil)
        #expect(r.longestStreak == nil && r.currentStreak == nil && r.skips == nil && r.sound == nil)
        #expect(r.outputs.isEmpty && r.activeDays == 0)
    }
}
