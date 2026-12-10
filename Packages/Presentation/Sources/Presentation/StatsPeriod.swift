import Foundation

/// Период «Итогов» (план 21).
public enum StatsPeriodKind: String, CaseIterable, Identifiable, Sendable {
    case week, month, year, all

    public var id: String { rawValue }

    /// Переключатель периода.
    public var title: String {
        switch self {
        case .week: "Неделя"
        case .month: "Месяц"
        case .year: "Год"
        case .all: "Всё время"
        }
    }
}

/// Неделя, месяц или год календаря пользователя (неделя — с его первого дня, сутки — календарные: переход на летнее
/// время даёт 23 или 25 часов, а не сдвиг границы) или всё время.
public struct StatsPeriod: Hashable, Sendable {
    public var kind: StatsPeriodKind
    /// [начало, конец): у «всего времени» — nil.
    public var interval: DateInterval?

    public init(kind: StatsPeriodKind, interval: DateInterval?) {
        self.kind = kind
        self.interval = interval
    }

    /// Период вида kind, в котором лежит date.
    public static func containing(_ date: Date, kind: StatsPeriodKind, calendar: Calendar) -> StatsPeriod {
        let component: Calendar.Component
        switch kind {
        case .week: component = .weekOfYear
        case .month: component = .month
        case .year: component = .year
        case .all: return StatsPeriod(kind: .all, interval: nil)
        }
        return StatsPeriod(kind: kind, interval: calendar.dateInterval(of: component, for: date))
    }

    public var start: Date? { interval?.start }
    public var end: Date? { interval?.end }

    public func contains(_ date: Date) -> Bool {
        guard let interval else { return true }
        return date >= interval.start && date < interval.end
    }

    /// Предыдущий период того же вида; у «всего времени» — nil.
    public func previous(calendar: Calendar) -> StatsPeriod? {
        guard let start, let day = calendar.date(byAdding: .day, value: -1, to: start) else { return nil }
        return Self.containing(day, kind: kind, calendar: calendar)
    }

    /// Следующий период; nil — у «всего времени» и если он ещё не начался (будущего не показываем).
    public func next(calendar: Calendar, now: Date) -> StatsPeriod? {
        guard let end, end <= now else { return nil }
        return Self.containing(end, kind: kind, calendar: calendar)
    }
}
