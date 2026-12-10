import Foundation
import Testing
import Core
import Library
import Sourcing
@testable import Presentation

/// Синтетика «Плейлиста дня»: библиотека, ♥, журнал, новое.
enum DailyFixtures {
    /// 2026-12-06 09:00 UTC = 12:00 по Москве.
    static let now = Date(timeIntervalSince1970: 1_796_547_600)
    static let day: TimeInterval = 86_400
    static var moscow: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Moscow")!
        return calendar
    }

    static func track(_ n: Int, artist: String? = nil, savedDaysAgo: Double = 100, seconds: Int = 200) -> LibraryTrack {
        LibraryTrack(id: "t\(n)", title: "Песня \(n)", artistName: artist ?? "Исполнитель \(n)", albumTitle: nil,
                     durationMs: seconds * 1_000, gainDB: 0,
                     createdAt: now.addingTimeInterval(-savedDaysAgo * day).formatted(.iso8601),
                     provider: .youtube, providerID: "vid\(n)", fileRelativePath: "Music/t\(n).caf", codec: .opus,
                     kbps: 137, sizeBytes: 1_000, coverSHA256: "sha\(n)", coverTintHex: nil)
    }

    static func tally(_ track: LibraryTrack, finished: Int = 0, skipped: Int = 0, plays: Int? = nil,
                      daysAgo: Double) -> JournalTally {
        JournalTally(trackID: track.id, key: track.sourceKey, title: track.title, artist: track.artistName,
                     plays: plays ?? finished + skipped, finished: finished, skipped: skipped,
                     lastPlayedAt: now.addingTimeInterval(-daysAgo * day))
    }

    static func liked(_ tracks: [LibraryTrack]) -> [ListedTrack] {
        tracks.map { ListedTrack(id: $0.id, content: .saved($0), likedAt: "2026-11-01T00:00:00.000Z") }
    }

    static func fresh(_ id: String, title: String? = nil, artist: String? = nil, seconds: Int = 200) -> Candidate {
        Candidate(provider: .youtube, providerID: id, title: title ?? "Новая \(id)", artist: artist ?? "Артист \(id)",
                  album: nil, durationSeconds: seconds, thumbnailURL: URL(string: "https://i.ytimg.com/vi/\(id)/hq.jpg"))
    }

    static func inputs(tracks: [LibraryTrack], liked: [ListedTrack] = [], tallies: [JournalTally] = [],
                       yesterday: [DailyRecord] = [], replaced: [DailyRecord] = [],
                       releases: [ShelfRelease] = []) -> DailyInputs {
        DailyInputs(day: "2026-12-06", now: now, tracks: tracks, liked: liked, tallies: tallies, yesterday: yesterday,
                    replaced: replaced, releases: releases)
    }

    static func kinds(_ items: [DailyItem]) -> String {
        String(items.map { item -> Character in
            switch item.kind {
            case .familiar: "F"
            case .fresh: "N"
            case .gem: "G"
            case .library: "L"
            }
        })
    }

    static func count(_ items: [DailyItem], _ kind: DailyItem.Kind) -> Int { items.filter { $0.kind == kind }.count }
}

/// Подбор дня (план 22): числа корзин, исключения, ярусы, мало данных, чередование, семена, день.
struct DailyPlanTests {
    typealias F = DailyFixtures

    /// Пример плана: 20 знакомых, 6 забытых, 4 «скипаемых», 10 новых → 12 + 5 + 8 = 25, чередованием.
    @Test func mixTakesExactNumbers() {
        let familiar = (1...20).map { F.track($0) }
        let gems = (21...26).map { F.track($0, savedDaysAgo: 90) }
        let skippers = (27...30).map { F.track($0) }
        let tallies = familiar.map { F.tally($0, finished: 1, daysAgo: 20) }
            + skippers.map { F.tally($0, skipped: 2, daysAgo: 3) }
        let inputs = F.inputs(tracks: familiar + gems + skippers, liked: F.liked(familiar + skippers), tallies: tallies)
        let fresh = (1...10).map { F.fresh("n\($0)") }

        let items = DailyPlan.select(inputs, fresh: fresh)

        #expect(items.count == 25)
        #expect(F.kinds(items) == "FNGFNFFGNFNFGFNFNGFFNFGNF")
        #expect(Set(items.filter { $0.kind == .gem }.map(\.id)).isSubset(of: Set(gems.map(\.id))))
        #expect(Set(items.filter { $0.kind == .familiar }.map(\.id)).isSubset(of: Set(familiar.map(\.id))))
        #expect(items.filter { $0.kind == .fresh }.map(\.id) == (1...8).map { "youtube:n\($0)" })
        #expect(items.allSatisfy { !skippers.map(\.id).contains($0.id) })
        // Тот же день — тот же выбор; другой день — другой.
        #expect(DailyPlan.select(inputs, fresh: fresh) == items)
        var tomorrow = inputs
        tomorrow.day = "2026-12-07"
        #expect(DailyPlan.select(tomorrow, fresh: fresh).map(\.id) != items.map(\.id))
    }

    /// Недавно звучавшее — после всего остального, вчерашнее — только если иначе не набрать (здесь — не нужно);
    /// новое без библиотеки, журнала, вчерашнего и повторов.
    @Test func exclusionsAndTiers() {
        let older = (1...14).map { F.track($0, savedDaysAgo: 30) }
        let fromYesterday = (15...16).map { F.track($0, savedDaysAgo: 30) }
        let recent = (17...20).map { F.track($0, savedDaysAgo: 30) }
        let skippers = (21...22).map { F.track($0, savedDaysAgo: 30) }
        let own = older + fromYesterday + recent
        let tallies = (older + fromYesterday).map { F.tally($0, finished: 1, daysAgo: 20) }
            + recent.map { F.tally($0, finished: 1, daysAgo: 3) }
            + skippers.map { F.tally($0, finished: 1, skipped: 3, daysAgo: 20) }
            + [JournalTally(trackID: nil, key: "youtube:heard", title: "Слышал", artist: "Х", plays: 1, finished: 0,
                            skipped: 0, lastPlayedAt: F.now - 3 * F.day)]
        let yesterday = fromYesterday.map { DailyItem(kind: .familiar, content: .track($0)).record }
            + [DailyItem(kind: .fresh, content: .stream(F.fresh("yfresh"))).record]
        let inputs = F.inputs(tracks: own + skippers, liked: F.liked(own + skippers), tallies: tallies,
                              yesterday: yesterday)
        let good = (1...8).map { F.fresh("n\($0)") }
        let inLibrary = F.fresh("vid1")                                          // ключ трека t1
        let sameSong = F.fresh("heard2", title: "Слышал", artist: "Х")          // песня из журнала
        let repeated = F.fresh("n1")
        let fresh = [inLibrary, good[0], sameSong, good[1], F.fresh("yfresh"), good[2], repeated] + good[3...]

        let items = DailyPlan.select(inputs, fresh: fresh)

        #expect(items.count == 25)
        let ids = Set(items.map(\.id))
        #expect(ids.isSuperset(of: older.map(\.id)))
        #expect(recent.filter { ids.contains($0.id) }.count == 3)               // добор 5: 2 из яруса 0, 3 из яруса 1
        #expect(ids.isDisjoint(with: (fromYesterday + skippers).map(\.id)))
        #expect(items.filter { $0.kind == .fresh }.map(\.id) == good.map(\.id))
        #expect(F.count(items, .familiar) == 17)
    }

    /// Мало журнала и ♥ — библиотека и новое поочерёдно; нет сети — всё своим; пусто — пусто (не выдумывается).
    @Test func lowDataLeansOnLibraryAndNew() {
        let library = (1...10).map { F.track($0, savedDaysAgo: 5) }
        let fresh = (1...30).map { F.fresh("n\($0)") }
        let mixed = DailyPlan.select(F.inputs(tracks: library), fresh: fresh)
        #expect(mixed.count == 25)
        #expect(F.count(mixed, .library) == 9)
        #expect(F.count(mixed, .fresh) == 16)

        let offline = DailyPlan.select(F.inputs(tracks: (1...40).map { F.track($0, savedDaysAgo: 5) }), fresh: [])
        #expect(offline.count == 25)
        #expect(F.count(offline, .library) == 25)

        #expect(DailyPlan.select(F.inputs(tracks: []), fresh: []).isEmpty)
        #expect(DailyPlan.select(F.inputs(tracks: (1...3).map { F.track($0) }), fresh: []).count == 3)

        let onlyNew = DailyPlan.select(F.inputs(tracks: []), fresh: fresh)
        #expect(onlyNew.map(\.id) == fresh.prefix(25).map(\.id))
    }

    /// Не дольше 100 минут: 12-минутные треки — девять (девятый переходит порог).
    @Test func durationCapStopsAtHundredMinutes() {
        let long = (1...30).map { F.track($0, savedDaysAgo: 5, seconds: 720) }
        #expect(DailyPlan.select(F.inputs(tracks: long), fresh: []).count == 9)
    }

    /// Семена: топ исполнителей журнала по дослушанным (их лучший трек), «скипаемых» — нет; потом ♥ (исполнитель уже
    /// был — пропуск); потом библиотека, новые первыми.
    @Test func seedsComeFromTopArtistsThenLikesThenLibrary() {
        let kino = F.track(1, artist: "Кино")
        let splin = F.track(2, artist: "Сплин")
        let zemfira = F.track(3, artist: "Земфира")
        let skipped = F.track(4, artist: "Мимо")
        let aquarium = F.track(5, artist: "Аквариум")
        let ddt = F.track(6, artist: "ДДТ", savedDaysAgo: 1)
        let stream = JournalTally(trackID: nil, key: "youtube:kinoLive", title: "Кукушка", artist: "Кино", plays: 5,
                                  finished: 5, skipped: 0, lastPlayedAt: F.now - F.day)
        let tallies = [F.tally(kino, finished: 3, daysAgo: 2), stream, F.tally(splin, finished: 4, daysAgo: 2),
                       F.tally(zemfira, plays: 6, daysAgo: 1), F.tally(skipped, finished: 9, skipped: 10, daysAgo: 1)]
        let pending = ListedTrack(id: "p1", content: .pending(PendingTrack(
            provider: .youtube, providerID: "pk", title: "Ждёт", artistName: "Кино", albumTitle: nil, durationMs: 0,
            thumbnailURL: nil)), likedAt: "x")
        let inputs = F.inputs(tracks: [ddt, kino, splin, zemfira, skipped, aquarium],
                              liked: [pending] + F.liked([aquarium]), tallies: tallies)
        #expect(DailyPlan.seeds(inputs).map(\.id) == ["youtube:kinoLive", "youtube:vid2", "youtube:vid3",
                                                      "youtube:vid5"])

        let bare = F.inputs(tracks: [F.track(7, savedDaysAgo: 9), F.track(8, savedDaysAgo: 2), F.track(9, savedDaysAgo: 5),
                                     F.track(10, artist: "Исполнитель 8", savedDaysAgo: 1), F.track(11, savedDaysAgo: 7)])
        #expect(DailyPlan.seeds(bare).map(\.id) == ["youtube:vid10", "youtube:vid9", "youtube:vid11", "youtube:vid7"])
    }

    @Test func releasesAreTheTwoFreshestWithinThirtyDays() {
        func release(_ id: String, daysAgo: Double) -> ShelfRelease {
            ShelfRelease(browseID: id, title: id, artist: "A", kind: "single", year: 2026, thumbnailURL: nil,
                         releaseDate: nil, firstSeenAt: F.now - daysAgo * F.day, opened: false, notified: true)
        }
        let inputs = F.inputs(tracks: [], releases: [release("r1", daysAgo: 1), release("r2", daysAgo: 40),
                                                     release("r3", daysAgo: 3), release("r4", daysAgo: 5)])
        #expect(DailyPlan.releases(inputs).map(\.browseID) == ["r1", "r3"])
    }

    @Test func dayChangesAtLocalMidnight() {
        let lastMinute = Date(timeIntervalSince1970: 1_796_590_799)              // 2026-12-06 23:59:59 МСК
        #expect(DailyPlan.dayKey(lastMinute, calendar: F.moscow) == "2026-12-06")
        #expect(DailyPlan.dayKey(lastMinute + 1, calendar: F.moscow) == "2026-12-07")
        #expect(DailyPlan.title(day: "2026-12-06") == "6 декабря")
        #expect(DailyPlan.title(day: "2027-01-01") == "1 января")
        #expect(DailyPlan.playlistName(day: "2026-12-06") == "Плейлист дня — 6 декабря")
    }

    @Test func itemsSurviveTheirRecords() throws {
        let stream = DailyItem(kind: .fresh, content: .stream(F.fresh("abc")))
        #expect(DailyItem(DailyEntry(record: stream.record, track: nil)) == stream)
        let track = DailyItem(kind: .gem, content: .track(F.track(1)))
        #expect(DailyItem(DailyEntry(record: track.record, track: F.track(1))) == track)
        #expect(track.badge == "давно не слушал")
        #expect(stream.badge == "новое")
        // Удалённый трек — потоком того же источника.
        let gone = try #require(DailyItem(DailyEntry(record: track.record, track: nil)))
        #expect(gone.content == .stream(Candidate(provider: .youtube, providerID: "vid1", title: "Песня 1",
                                                   artist: "Исполнитель 1", album: nil, durationSeconds: 200,
                                                   thumbnailURL: nil)))
    }

    @Test func todayCaptionCountsTracksAndTime() {
        let items = (1...25).map { DailyItem(kind: .library, content: .track(F.track($0, seconds: 221))) }
        let today = DailyPlaylist.Today(day: "2026-12-06", items: items, createdAt: F.now)
        #expect(today.caption == "25 треков · 1 ч 32 мин")
        #expect(today.title == "6 декабря")
    }
}
