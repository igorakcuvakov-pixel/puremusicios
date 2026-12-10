import Foundation
import Library

/// Подписи «Итогов» (план 21) по-русски. Названия месяцев и дней — свои, а не из ICU: строка не меняется от версии iOS.
public enum StatsText {
    static let monthsNominative = ["Январь", "Февраль", "Март", "Апрель", "Май", "Июнь", "Июль", "Август", "Сентябрь",
                                   "Октябрь", "Ноябрь", "Декабрь"]
    static let monthsGenitive = ["января", "февраля", "марта", "апреля", "мая", "июня", "июля", "августа", "сентября",
                                 "октября", "ноября", "декабря"]
    static let monthsShort = ["янв", "фев", "мар", "апр", "май", "июн", "июл", "авг", "сен", "окт", "ноя", "дек"]
    /// По номеру дня недели календаря: 1 — воскресенье.
    static let weekdaysShort = ["Вс", "Пн", "Вт", "Ср", "Чт", "Пт", "Сб"]
    static let weekdaysDativePlural = ["воскресеньям", "понедельникам", "вторникам", "средам", "четвергам", "пятницам",
                                       "субботам"]

    /// 45 600 → «12 ч 40 мин», 2 700 → «45 мин», 3 600 → «1 ч», меньше минуты — «меньше минуты».
    public static func duration(_ seconds: Double) -> String {
        let minutes = Int(max(0, seconds) / 60)
        guard minutes > 0 else { return "меньше минуты" }
        let (h, m) = (minutes / 60, minutes % 60)
        switch (h, m) {
        case (0, _): return "\(m) мин"
        case (_, 0): return "\(h) ч"
        default: return "\(h) ч \(m) мин"
        }
    }

    /// Крупно: «12 ч» или «45 мин» (без минут от 10 часов).
    public static func headline(_ seconds: Double) -> String {
        let minutes = Int(max(0, seconds) / 60)
        if minutes >= 600 { return "\(minutes / 60) ч" }
        return duration(seconds)
    }

    /// 1 день, 2 дня, 5 дней, 11 дней, 21 день.
    public static func count(_ n: Int, _ one: String, _ few: String, _ many: String) -> String {
        let word = switch (n % 10, n % 100) {
        case (_, 11...14): many
        case (1, _): one
        case (2...4, _): few
        default: many
        }
        return "\(n) \(word)"
    }

    public static func days(_ n: Int) -> String { count(n, "день", "дня", "дней") }
    public static func tracks(_ n: Int) -> String { count(n, "трек", "трека", "треков") }
    public static func artists(_ n: Int) -> String { count(n, "исполнитель", "исполнителя", "исполнителей") }
    public static func times(_ n: Int) -> String { count(n, "раз", "раза", "раз") }

    /// 0,234 → «23 %».
    public static func percent(_ fraction: Double) -> String {
        "\(Int((max(0, min(1, fraction)) * 100).rounded())) %"
    }

    /// Камелот: C = 8B, Am = 8A (тот же счёт, что у `MusicalKey.camelot` в Analysis).
    public static func camelot(pitchClass: Int, minor: Bool) -> String {
        let pc = ((pitchClass % 12) + 12) % 12
        let major = minor ? (pc + 3) % 12 : pc
        return "\((major * 7 + 7) % 12 + 1)\(minor ? "A" : "B")"
    }

    /// Выход звука.
    public static func route(_ route: ListeningRoute) -> String {
        switch route {
        case .headphones: "Наушники"
        case .bluetooth: "Bluetooth"
        case .car: "Машина"
        case .airplay: "AirPlay"
        case .speaker: "Динамик"
        case .other: "Другое"
        }
    }

    /// Заголовок периода: «Эта неделя», «Прошлая неделя», «23–29 ноября», «30 ноября – 6 декабря»,
    /// «28 декабря 2025 – 3 января 2026», «Декабрь 2026», «2026», «Всё время».
    public static func title(_ period: StatsPeriod, calendar: Calendar, now: Date) -> String {
        guard let interval = period.interval else { return "Всё время" }
        let start = calendar.dateComponents([.year, .month, .day], from: interval.start)
        switch period.kind {
        case .all:
            return "Всё время"
        case .year:
            return "\(start.year ?? 0)"
        case .month:
            return "\(monthsNominative[(start.month ?? 1) - 1]) \(start.year ?? 0)"
        case .week:
            let current = StatsPeriod.containing(now, kind: .week, calendar: calendar)
            if current == period { return "Эта неделя" }
            if current.previous(calendar: calendar) == period { return "Прошлая неделя" }
            let lastDay = calendar.date(byAdding: .day, value: -1, to: interval.end) ?? interval.start
            let last = calendar.dateComponents([.year, .month, .day], from: lastDay)
            let (d0, m0, y0) = (start.day ?? 1, (start.month ?? 1) - 1, start.year ?? 0)
            let (d1, m1, y1) = (last.day ?? 1, (last.month ?? 1) - 1, last.year ?? 0)
            if y0 != y1 { return "\(d0) \(monthsGenitive[m0]) \(y0) – \(d1) \(monthsGenitive[m1]) \(y1)" }
            if m0 != m1 { return "\(d0) \(monthsGenitive[m0]) – \(d1) \(monthsGenitive[m1])" }
            return "\(d0)–\(d1) \(monthsGenitive[m1])"
        }
    }

    /// Карточка Главной: «Итоги недели» / «Итоги месяца».
    public static func cardTitle(_ kind: StatsPeriodKind) -> String {
        switch kind {
        case .week: "Итоги недели"
        case .month: "Итоги месяца"
        case .year: "Итоги года"
        case .all: "Итоги"
        }
    }
}
