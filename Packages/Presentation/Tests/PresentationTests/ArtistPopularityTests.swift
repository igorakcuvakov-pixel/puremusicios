import Foundation
import Testing
import Sourcing
@testable import Presentation

/// Популярность на странице исполнителя: счётчик по-русски, снимки мест в своём файле (раз в день, с пределами) и
/// стрелки ▲▼ / «новое» от снимка ≈ сутки назад; первый визит — без стрелок.
@Suite(.cleansTemp)
struct ArtistPopularityTests {
    /// Сутки по UTC — границы дня не зависят от пояса машины тестов.
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    /// 8 декабря 2026, `hour`:00 UTC, плюс `days`.
    static func date(day: Int = 0, hour: Int = 10) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: 8 + day, hour: hour))!
    }

    static func history() -> ArtistPopularityHistory {
        ArtistPopularityHistory(file: TempFiles.url("artist-popularity", suffix: ".json"), calendar: calendar)
    }

    static func snapshot(_ keys: [String], at date: Date, limit: Int = ArtistPopularityHistory.entriesLimit)
        -> PopularitySnapshot {
        PopularitySnapshot(ranking: keys.map { ($0, nil) }, at: date, limit: limit)
    }

    // MARK: - Счётчик

    @Test func playsAreShortAndRussian() {
        let nbsp = "\u{00A0}"
        #expect(Formatting.plays(0) == "0")
        #expect(Formatting.plays(955) == "955")
        #expect(Formatting.plays(999) == "999")
        #expect(Formatting.plays(1_000) == "1\(nbsp)тыс.")
        #expect(Formatting.plays(8_200) == "8,2\(nbsp)тыс.")
        #expect(Formatting.plays(9_960) == "10\(nbsp)тыс.")
        #expect(Formatting.plays(340_000) == "340\(nbsp)тыс.")
        #expect(Formatting.plays(999_600) == "1\(nbsp)млн")
        #expect(Formatting.plays(9_700_000) == "9,7\(nbsp)млн")
        #expect(Formatting.plays(648_000_000) == "648\(nbsp)млн")
        #expect(Formatting.plays(1_200_000_000) == "1,2\(nbsp)млрд")
        #expect(Formatting.plays(2_400_000_000) == "2,4\(nbsp)млрд")
        #expect(Formatting.playsSpoken(1) == "1 прослушивание")
        #expect(Formatting.playsSpoken(3) == "3 прослушивания")
        #expect(Formatting.playsSpoken(11) == "11 прослушиваний")
        #expect(Formatting.playsSpoken(2_400_000_000) == "2,4\(nbsp)млрд прослушиваний")
    }

    // MARK: - Стрелки

    @Test func arrowsComparePlacesWithThePreviousSnapshot() {
        let before = Self.snapshot(["a", "b", "c", "d"], at: Self.date())
        #expect(before.change(of: "c", rank: 1) == .up(2))
        #expect(before.change(of: "a", rank: 3) == .down(2))
        #expect(before.change(of: "b", rank: 2) == nil)            // на том же месте — без стрелки
        #expect(before.change(of: "e", rank: 4) == .new)
        #expect(RankChange.up(3).accessibilityLabel == "поднялся на 3")
        #expect(RankChange.down(2).accessibilityLabel == "опустился на 2")
        #expect(RankChange.new.accessibilityLabel == "новое")

        let items = ["c", "a", "b", "e"]
        #expect(before.changes(of: items, key: { $0 }, id: { "id-\($0)" })
                    == ["id-c": .up(2), "id-a": .down(1), "id-b": .down(1), "id-e": .new])
    }

    /// Хвост длинного списка не записан: отсутствие песни в снимке — «не знаем», а не «новое».
    @Test func truncatedSnapshotDoesNotInventNewSongs() {
        let before = Self.snapshot(["a", "b", "c", "d", "e"], at: Self.date(), limit: 3)
        #expect(before.entries.count == 3 && before.total == 5 && before.isTruncated)
        #expect(before.change(of: "e", rank: 2) == nil)
        #expect(before.change(of: "c", rank: 1) == .up(2))
        // Повтор ключа — первое место.
        #expect(Self.snapshot(["a", "b", "a"], at: Self.date()).entries["a"]?.rank == 1)
    }

    // MARK: - История

    @Test func snapshotsSurviveARestart() throws {
        let file = TempFiles.url("artist-popularity", suffix: ".json")
        let history = ArtistPopularityHistory(file: file, calendar: Self.calendar)
        var top = Self.snapshot(["creep", "no surprises"], at: Self.date())
        top.entries["creep"]?.plays = 2_400_000_000
        #expect(history.record(top, list: .top, artist: "UCr"))
        #expect(history.record(Self.snapshot(["airbag"], at: Self.date()), list: .all, artist: "UCr"))
        #expect(FileManager.default.fileExists(atPath: file.path()))

        let reopened = ArtistPopularityHistory(file: file, calendar: Self.calendar)
        #expect(reopened.snapshots(list: .top, artist: "UCr") == [top])
        #expect(reopened.snapshots(list: .all, artist: "UCr").map { $0.entries.keys.sorted() } == [["airbag"]])
        #expect(reopened.snapshots(list: .top, artist: "UCother").isEmpty)
        // Битый файл — пустая история, не сбой.
        try Data("{".utf8).write(to: file)
        #expect(ArtistPopularityHistory(file: file, calendar: Self.calendar).artists.isEmpty)
    }

    /// Раз в календарный день: остаётся первый снимок дня; пустой снимок не пишется.
    @Test func oneSnapshotPerDay() {
        let history = Self.history()
        #expect(history.record(Self.snapshot(["a", "b"], at: Self.date(hour: 9)), list: .top, artist: "UCr"))
        #expect(!history.record(Self.snapshot(["b", "a"], at: Self.date(hour: 23)), list: .top, artist: "UCr"))
        #expect(history.snapshots(list: .top, artist: "UCr").map(\.takenAt) == [Self.date(hour: 9)])
        // Другой список того же дня — свой.
        #expect(history.record(Self.snapshot(["a"], at: Self.date(hour: 23)), list: .all, artist: "UCr"))
        // Следующий день — новый снимок, даже через час после полуночи.
        #expect(history.record(Self.snapshot(["b", "a"], at: Self.date(day: 1, hour: 0)), list: .top, artist: "UCr"))
        #expect(history.snapshots(list: .top, artist: "UCr").count == 2)
        #expect(!history.record(Self.snapshot([], at: Self.date(day: 2)), list: .top, artist: "UCr"))
    }

    /// Пределы: снимков на список, исполнителей (давно не обновлявшиеся уходят первыми), песен в снимке.
    @Test func historyIsCapped() {
        let history = Self.history()
        for day in 0..<6 {
            history.record(Self.snapshot(["a"], at: Self.date(day: day)), list: .all, artist: "UCr")
        }
        #expect(history.snapshots(list: .all, artist: "UCr").map(\.takenAt)
                    == (2..<6).map { Self.date(day: $0) })

        let limit = ArtistPopularityHistory.artistsLimit
        for index in 0..<limit {
            history.record(Self.snapshot(["a"], at: Self.date(day: 10, hour: 0).addingTimeInterval(Double(index))),
                           list: .top, artist: "UC\(index)")
        }
        #expect(history.artists.count == limit)
        #expect(!history.artists.contains("UCr"))           // самый давний ушёл
        history.record(Self.snapshot(["a"], at: Self.date(day: 11)), list: .top, artist: "UCnew")
        #expect(history.artists.count == limit)
        #expect(history.artists.contains("UCnew") && !history.artists.contains("UC0"))

        let long = (0..<(ArtistPopularityHistory.entriesLimit + 50)).map { "song \($0)" }
        #expect(PopularitySnapshot(ranking: long.map { ($0, nil) }, at: Self.date()).entries.count
                    == ArtistPopularityHistory.entriesLimit)
    }

    /// Прошлый снимок — последний не моложе ≈ суток (20 ч); сегодняшний и вчерашний поздний — нет.
    @Test func baselineIsAtLeastADayOld() {
        let history = Self.history()
        #expect(history.baseline(list: .top, artist: "UCr", now: Self.date()) == nil)   // истории нет
        history.record(Self.snapshot(["a"], at: Self.date(day: 0, hour: 9)), list: .top, artist: "UCr")
        history.record(Self.snapshot(["b"], at: Self.date(day: 1, hour: 20)), list: .top, artist: "UCr")
        #expect(history.baseline(list: .top, artist: "UCr", now: Self.date(day: 0, hour: 20)) == nil)
        #expect(history.baseline(list: .top, artist: "UCr", now: Self.date(day: 1, hour: 22))?.takenAt
                    == Self.date(day: 0, hour: 9))
        #expect(history.baseline(list: .top, artist: "UCr", now: Self.date(day: 2, hour: 17))?.takenAt
                    == Self.date(day: 1, hour: 20))
        #expect(history.baseline(list: .all, artist: "UCr", now: Self.date(day: 5)) == nil)
    }

    // MARK: - Страница исполнителя

    static func candidate(_ title: String, _ video: String) -> Candidate {
        Candidate(provider: .youtube, providerID: video, title: title, artist: "Кино", album: nil, durationSeconds: nil,
                  thumbnailURL: nil)
    }

    static func page(top: [(String, String, Int)], release: AlbumRef) -> ArtistPage {
        ArtistPage(browseID: "UCkino", name: "Кино", audience: nil, photoURL: nil,
                   topTracks: top.map { candidate($0.0, $0.1) }, albums: [release], singles: [],
                   topPlays: Dictionary(uniqueKeysWithValues: top.map { ("youtube:\($0.1)", $0.2) }))
    }

    static func album(_ ref: AlbumRef, _ songs: [(String, Int?)]) -> AlbumDetails {
        AlbumDetails(ref: ref, artist: "Кино", year: ref.year, trackCount: songs.count, totalSeconds: nil, coverURL: nil,
                     tracks: songs.enumerated().map { index, song in
                         AlbumTrack(number: index + 1, title: song.0, durationSeconds: 200,
                                    candidate: candidate(song.0, "alb-\(index + 1)"), matchedBySearch: false,
                                    plays: song.1)
                     })
    }

    /// Первый визит: «Все треки» по прослушиваниям, счётчик у строк, стрелок нет. Через сутки места сменились —
    /// ▲ / ▼ / «новое» у «Популярного» и у «Всех треков»; повторный визит в тот же день снимок не пишет.
    @Test @MainActor func artistPageShowsArrowsFromTheSecondDay() async {
        let history = Self.history()
        let ref = AlbumRef(browseID: "MPRE1", title: "Группа крови", artist: "Кино", year: 1988, kind: .album,
                           thumbnailURL: nil)
        let dayOne = FakeArtistSource(
            page: .success(Self.page(top: [("Группа крови", "t1", 123_000_000), ("Кукушка", "t2", 90_000_000),
                                           ("Звезда", "t3", 60_000_000)], release: ref)),
            albums: ["MPRE1": Self.album(ref, [("Группа крови", 120_000_000), ("Кукушка", 90_000_000),
                                               ("Звезда", 50_000_000), ("Тихая", nil)])])
        let first = ArtistModel(artists: dayOne, albums: dayOne, target: .browseID("UCkino", name: nil),
                                history: history, now: { Self.date(hour: 9) })
        await first.load()
        await first.loadTracks()
        #expect(first.tracks.map(\.track.title) == ["Группа крови", "Кукушка", "Звезда", "Тихая"])
        #expect(first.tracks.map(\.plays) == [123_000_000, 90_000_000, 60_000_000, nil])
        #expect(first.topChanges.isEmpty && first.trackChanges.isEmpty)        // истории ещё нет — честно без стрелок
        #expect(first.popularity(of: first.tracks[0]) == TrackPopularity(plays: 123_000_000, change: nil))
        #expect(first.popularity(ofTop: Self.candidate("Кукушка", "t2"))
                    == TrackPopularity(plays: 90_000_000, change: nil))
        #expect(history.snapshots(list: .top, artist: "UCkino").count == 1)
        #expect(history.snapshots(list: .all, artist: "UCkino").first?.total == 3)    // «Тихая» без сигнала — не в счёт

        // Тот же день, вечер: стрелок нет, снимок дня — прежний.
        let evening = ArtistModel(artists: dayOne, albums: dayOne, target: .browseID("UCkino", name: nil),
                                  history: history, now: { Self.date(hour: 21) })
        await evening.load()
        await evening.loadTracks()
        #expect(evening.topChanges.isEmpty && evening.trackChanges.isEmpty)
        #expect(history.snapshots(list: .top, artist: "UCkino").count == 1)

        // Назавтра: «Звезда» обогнала всех, вышла «Новая».
        let dayTwo = FakeArtistSource(
            page: .success(Self.page(top: [("Звезда", "t3", 200_000_000), ("Группа крови", "t1", 124_000_000),
                                           ("Новая", "t4", 1_000_000)], release: ref)),
            albums: ["MPRE1": Self.album(ref, [("Группа крови", 124_000_000), ("Кукушка", 90_000_000),
                                               ("Звезда", 200_000_000), ("Тихая", nil), ("Новая", 1_000_000)])])
        let second = ArtistModel(artists: dayTwo, albums: dayTwo, target: .browseID("UCkino", name: nil),
                                 history: history, now: { Self.date(day: 1, hour: 10) })
        await second.load()
        #expect(second.topChanges == ["youtube:t3": .up(2), "youtube:t1": .down(1), "youtube:t4": .new])
        #expect(second.trackChanges.isEmpty)                    // «Все треки» ещё не собраны
        await second.loadTracks()
        #expect(second.tracks.map(\.track.title) == ["Звезда", "Группа крови", "Кукушка", "Новая", "Тихая"])
        let changes = Dictionary(uniqueKeysWithValues: second.tracks.map { ($0.track.title, second.trackChanges[$0.id]) })
        #expect(changes == ["Звезда": .up(2), "Группа крови": .down(1), "Кукушка": .down(1), "Новая": .new,
                            "Тихая": RankChange?.none])
        #expect(second.popularity(of: second.tracks[0]) == TrackPopularity(plays: 200_000_000, change: .up(2)))
        #expect(history.snapshots(list: .all, artist: "UCkino").count == 2)
    }

    /// Без истории (как раньше) — сортировка есть, стрелок нет, файл не нужен.
    @Test @MainActor func withoutHistoryThereAreNoArrows() async {
        let ref = AlbumRef(browseID: "MPRE1", title: "Группа крови", artist: "Кино", year: 1988, kind: .album,
                           thumbnailURL: nil)
        let source = FakeArtistSource(page: .success(Self.page(top: [("Кукушка", "t2", 90_000_000)], release: ref)),
                                      albums: ["MPRE1": Self.album(ref, [("Группа крови", 1), ("Кукушка", nil)])])
        let model = ArtistModel(artists: source, albums: source, target: .browseID("UCkino", name: nil))
        await model.load()
        await model.loadTracks()
        #expect(model.tracks.map(\.track.title) == ["Кукушка", "Группа крови"])
        #expect(model.topChanges.isEmpty && model.trackChanges.isEmpty)
    }
}
