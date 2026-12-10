import Foundation
import Testing
import Library
@testable import Presentation

/// «Случайное на сегодня»: стабильно в пределах местного дня, своё у каждой плитки, «Недавние» — по-прежнему последнее.
struct DailyPickTests {
    struct Item: Identifiable, Equatable { let id: String }

    static var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(secondsFromGMT: 3 * 3600)!
        return c
    }

    static func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h))!
    }

    static let items = (0..<40).map { Item(id: String(format: "id%02d", $0)) }

    @Test func sameDaySamePickAcrossCallsAndTimesOfDay() {
        let a = DailyPick.pick(Self.items, tile: .albums, now: Self.date(2026, 12, 8, 0), calendar: Self.calendar)
        let b = DailyPick.pick(Self.items.reversed(), tile: .albums, now: Self.date(2026, 12, 8, 23), calendar: Self.calendar)
        #expect(a != nil && a == b)
    }

    @Test func pickFollowsTheFormulaOverStableOrder() {
        let day = "2026-12-08"
        #expect(DailyPick.dayKey(Self.date(2026, 12, 8), calendar: Self.calendar) == day)
        let want = Int(DailyPick.seed(dayKey: day, tile: .tracks) % 40)
        let got = DailyPick.pick(Self.items.shuffled(), tile: .tracks, now: Self.date(2026, 12, 8), calendar: Self.calendar)
        #expect(got?.id == Self.items.sorted { $0.id < $1.id }[want].id)
    }

    @Test func seedIsStableConstant() {
        // FNV-1a/SplitMix64 дают одно и то же значение при любом запуске (Hasher давал бы разное).
        #expect(DailyPick.seed(dayKey: "2026-12-08", tile: .albums) == DailyPick.seed(dayKey: "2026-12-08", tile: .albums))
    }

    @Test func differentDaysGiveDifferentPicks() {
        let picks = (1...20).map {
            DailyPick.pick(Self.items, tile: .albums, now: Self.date(2026, 12, $0), calendar: Self.calendar)?.id
        }
        #expect(Set(picks).count > 5)
        let tomorrow = DailyPick.pick(Self.items, tile: .albums, now: Self.date(2026, 12, 9), calendar: Self.calendar)
        let today = DailyPick.pick(Self.items, tile: .albums, now: Self.date(2026, 12, 8), calendar: Self.calendar)
        #expect(today != tomorrow)
    }

    @Test func tilesHaveDifferentSalts() {
        let seeds = Set(DailyPick.Tile.allCases.map { DailyPick.seed(dayKey: "2026-12-08", tile: $0) })
        #expect(seeds.count == DailyPick.Tile.allCases.count)
        let days = (1...20).map { Self.date(2026, 12, $0) }
        let differing = days.filter {
            DailyPick.pick(Self.items, tile: .albums, now: $0, calendar: Self.calendar) !=
                DailyPick.pick(Self.items, tile: .tracks, now: $0, calendar: Self.calendar)
        }
        #expect(differing.count > 10)
    }

    @Test func deletedPickStillGivesValidPick() {
        let now = Self.date(2026, 12, 8)
        let first = DailyPick.pick(Self.items, tile: .artists, now: now, calendar: Self.calendar)!
        let rest = Self.items.filter { $0 != first }
        let second = DailyPick.pick(rest, tile: .artists, now: now, calendar: Self.calendar)
        #expect(second != nil && second != first && rest.contains(second!))
        #expect(DailyPick.pick(rest, tile: .artists, now: now, calendar: Self.calendar) == second)
    }

    @Test func zeroAndOneItem() {
        let now = Self.date(2026, 12, 8)
        #expect(DailyPick.pick([Item](), tile: .albums, now: now, calendar: Self.calendar) == nil)
        #expect(DailyPick.pick([Item(id: "x")], tile: .albums, now: now, calendar: Self.calendar) == Item(id: "x"))
    }

    @Test func recentStaysTheLatest() {
        func track(_ id: String, _ at: String) -> LibraryTrack {
            LibraryTrack(id: id, title: "T\(id)", artistName: "A", albumTitle: nil, durationMs: 60_000, gainDB: 0,
                         createdAt: at, provider: .youtube, providerID: id, fileRelativePath: "Music/\(id).ogg",
                         codec: .opus, kbps: 160, sizeBytes: 1, coverSHA256: nil, coverTintHex: nil, kind: .music)
        }
        let tracks = [track("a", "2026-12-01T10:00:00Z"), track("z", "2026-12-05T10:00:00Z"),
                      track("m", "2026-12-03T10:00:00Z")]
        let latest = MineModel.recent(albums: [], tracks: tracks, limit: 1).first
        #expect(latest?.id == "track:z")
    }
}
