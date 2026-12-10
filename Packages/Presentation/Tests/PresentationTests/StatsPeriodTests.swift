import Foundation
import Testing
@testable import Presentation

/// План 21: периоды в календаре пользователя — неделя с его первого дня, месяц, год, всё время; границы — полночь
/// календаря, переход на летнее время не сдвигает их.
struct StatsPeriodTests {
    static func calendar(_ zone: String = "Europe/Moscow", firstWeekday: Int = 2) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        calendar.firstWeekday = firstWeekday
        return calendar
    }

    static func date(_ calendar: Calendar, _ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0,
                     _ s: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min, second: s))!
    }

    @Test func weekStartsOnMondayInRussianCalendar() {
        let cal = Self.calendar()
        let now = Self.date(cal, 2026, 12, 5, 18)                                  // суббота
        let week = StatsPeriod.containing(now, kind: .week, calendar: cal)
        #expect(week.start == Self.date(cal, 2026, 11, 30))
        #expect(week.end == Self.date(cal, 2026, 12, 7))
        #expect(week.contains(Self.date(cal, 2026, 11, 30)))                       // начало — в периоде
        #expect(week.contains(Self.date(cal, 2026, 12, 6, 23, 59, 59)))
        #expect(!week.contains(Self.date(cal, 2026, 12, 7)))                        // конец — уже нет
        #expect(StatsText.title(week, calendar: cal, now: now) == "Эта неделя")
        let last = week.previous(calendar: cal)!
        #expect(last.start == Self.date(cal, 2026, 11, 23))
        #expect(StatsText.title(last, calendar: cal, now: now) == "Прошлая неделя")
        #expect(StatsText.title(last.previous(calendar: cal)!, calendar: cal, now: now) == "16–22 ноября")
        #expect(week.next(calendar: cal, now: now) == nil)                          // будущего нет
        #expect(last.next(calendar: cal, now: now) == week)
        let later = Self.date(cal, 2027, 2, 1)
        #expect(StatsText.title(week, calendar: cal, now: later) == "30 ноября – 6 декабря")
        let newYear = StatsPeriod.containing(Self.date(cal, 2027, 1, 1), kind: .week, calendar: cal)
        #expect(StatsText.title(newYear, calendar: cal, now: later) == "28 декабря 2026 – 3 января 2027")
    }

    @Test func sundayFirstCalendarShiftsTheWeek() {
        let cal = Self.calendar("America/New_York", firstWeekday: 1)
        let week = StatsPeriod.containing(Self.date(cal, 2026, 12, 5, 18), kind: .week, calendar: cal)
        #expect(week.start == Self.date(cal, 2026, 11, 29))
        #expect(week.end == Self.date(cal, 2026, 12, 6))
    }

    @Test func monthYearAndAllTime() {
        let cal = Self.calendar()
        let now = Self.date(cal, 2026, 12, 5, 18)
        let month = StatsPeriod.containing(now, kind: .month, calendar: cal)
        #expect(month.start == Self.date(cal, 2026, 12, 1) && month.end == Self.date(cal, 2027, 1, 1))
        #expect(StatsText.title(month, calendar: cal, now: now) == "Декабрь 2026")
        #expect(StatsText.title(month.previous(calendar: cal)!, calendar: cal, now: now) == "Ноябрь 2026")
        #expect(month.next(calendar: cal, now: now) == nil)
        let year = StatsPeriod.containing(now, kind: .year, calendar: cal)
        #expect(year.start == Self.date(cal, 2026, 1, 1) && year.end == Self.date(cal, 2027, 1, 1))
        #expect(StatsText.title(year, calendar: cal, now: now) == "2026")
        #expect(StatsText.title(year.previous(calendar: cal)!, calendar: cal, now: now) == "2025")
        let all = StatsPeriod.containing(now, kind: .all, calendar: cal)
        #expect(all.interval == nil && all.contains(.distantPast) && all.contains(now))
        #expect(all.previous(calendar: cal) == nil && all.next(calendar: cal, now: now) == nil)
        #expect(StatsText.title(all, calendar: cal, now: now) == "Всё время")
    }

    /// Европа/Берлин, 29.03.2026 — переход на летнее время: неделя 23–29 марта длится 167 часов, граница — полночь.
    @Test func daylightSavingWeekKeepsMidnightBoundaries() {
        let cal = Self.calendar("Europe/Berlin")
        let week = StatsPeriod.containing(Self.date(cal, 2026, 3, 29, 12), kind: .week, calendar: cal)
        #expect(week.start == Self.date(cal, 2026, 3, 23))
        #expect(week.end == Self.date(cal, 2026, 3, 30))
        #expect(week.interval.map { Int($0.duration.rounded()) } == 167 * 3_600)
        #expect(week.contains(Self.date(cal, 2026, 3, 29, 23, 30)))
        #expect(!week.contains(Self.date(cal, 2026, 3, 30, 0, 10)))
        let next = StatsPeriod.containing(Self.date(cal, 2026, 3, 30, 0, 10), kind: .week, calendar: cal)
        #expect(week.next(calendar: cal, now: Self.date(cal, 2026, 4, 2)) == next)
    }
}
