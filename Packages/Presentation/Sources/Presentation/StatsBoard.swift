import Foundation
import Observation
import Library

/// «Итоги» (план 21): сбор того, что видит только приложение, — откуда начато (книга контекстов), начатые поиски
/// (без текста), откуда сохранено; события уходят в журнал (`record` — очередь записей `JournalWriter`).
/// И отчёты: журнал читается вне главного потока (`load`), отчёт периода считается там же и кэшируется до следующего
/// чтения.
@MainActor @Observable
public final class StatsBoard {
    /// Журнал прочитан недавно — «обновить» без force его не перечитывает.
    public static let freshFor: TimeInterval = 15

    /// Чтение журнала (приложение: `LibraryStore.statsJournal`); вызывается вне главного потока.
    @ObservationIgnored public var load: (@Sendable () throws -> StatsJournal)?
    /// Календарь пользователя: неделя с его первого дня, его сутки.
    @ObservationIgnored public var calendar: Calendar = .autoupdatingCurrent
    /// Прочитанный журнал; nil — ещё не читали.
    public private(set) var journal: StatsJournal?
    /// Почему журнал не читается (по-русски).
    public private(set) var loadError: String?
    /// Номер чтения: новое чтение — отчёты считаются заново.
    public private(set) var revision = 0
    /// Карточка Главной (`homeReport`): nil — показывать нечего.
    public private(set) var home: StatsReport?
    private var reports: [StatsPeriod: StatsReport] = [:]
    @ObservationIgnored private var loadedAt: Date?
    @ObservationIgnored private var loading: Task<Void, Never>?

    /// Место очереди или поток прослушки → экран, с которого встало.
    @ObservationIgnored public let contexts = PlayContextBook()
    /// Запись события (приложение: `ListeningJournal.record`). nil — не пишем.
    @ObservationIgnored public var record: ((StatEvent) -> Void)?
    /// Откуда попросили сохранить: ключ строки → экран в момент ⤓ (nil — не понять).
    @ObservationIgnored private var saveOrigins: [String: PlayContext?] = [:]
    @ObservationIgnored private var queryWasBlank = true
    @ObservationIgnored private let now: () -> Date

    public init(now: @escaping () -> Date = { .now }) {
        self.now = now
    }

    // MARK: - Сбор

    /// Текст поиска сменился. Поиск — это начатый ввод: из пустого стал непустым (правка, ссылка, тап по исполнителю в
    /// подсказках — тот же поиск). Текст не пишется.
    public func queryChanged(_ query: String) {
        let blank = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        defer { queryWasBlank = blank }
        guard queryWasBlank, !blank else { return }
        record?(StatEvent(kind: .search, at: now(), origin: .search))
    }

    /// Новые сохранения встали (`SaveBoard.active`): запомнить, откуда. Уже известные не переписываются.
    public func saveRequested(_ ids: some Sequence<String>, origin: PlayContext?) {
        for id in ids where saveOrigins[id] == nil {
            saveOrigins[id] = .some(origin)
        }
    }

    /// Сохранение готово (`SaveBoard.onSaved`): событие с ключом источника и тем, откуда просили. Начатое до запуска
    /// (очередь загрузок продолжила сама) — без «откуда».
    public func saved(_ id: String) {
        let origin = saveOrigins.removeValue(forKey: id) ?? nil
        record?(StatEvent(kind: .save, at: now(), origin: origin, subject: id))
    }

    // MARK: - Отчёты

    /// Перечитать журнал вне главного потока: прочитан давно (или force). Идёт чтение — дождаться его.
    public func refresh(force: Bool = false) async {
        if let loading {
            await loading.value
            return
        }
        if !force, let loadedAt, now().timeIntervalSince(loadedAt) < Self.freshFor { return }
        guard let load else { return }
        let task = Task {
            do {
                let journal = try await Task.detached(priority: .userInitiated) { try load() }.value
                self.journal = journal
                self.loadError = nil
                self.reports = [:]
                self.revision += 1
                self.loadedAt = self.now()
            } catch {
                self.loadError = ErrorText.describe(error, failed: "Журнал прослушиваний не читается")
            }
        }
        loading = task
        await task.value
        loading = nil
    }

    /// Посчитанный отчёт периода (nil — ещё не считали или журнал перечитан).
    public func cachedReport(_ period: StatsPeriod) -> StatsReport? {
        reports[period]
    }

    /// Отчёт периода: из кэша или посчитать вне главного потока. Журнала ещё нет — nil.
    @discardableResult
    public func report(for period: StatsPeriod) async -> StatsReport? {
        if let cached = reports[period] { return cached }
        guard let journal else { return nil }
        let (calendar, now, revision) = (self.calendar, self.now(), self.revision)
        let report = await Task.detached(priority: .userInitiated) {
            ListeningStats.report(journal: journal, period: period, calendar: calendar, now: now)
        }.value
        guard revision == self.revision else { return reports[period] }      // пока считали, журнал перечитан
        reports[period] = report
        return report
    }

    /// Все исполнители периода местами (`ListeningStats.artistRanking`), вне главного потока. Журнала ещё нет — nil.
    public func artistRanking(for period: StatsPeriod) async -> [StatsRank]? {
        guard let journal else { return nil }
        return await Task.detached(priority: .userInitiated) {
            ListeningStats.artistRanking(journal: journal, period: period)
        }.value
    }

    /// Текущий период вида kind.
    public func currentPeriod(_ kind: StatsPeriodKind) -> StatsPeriod {
        StatsPeriod.containing(now(), kind: kind, calendar: calendar)
    }

    /// Новое прослушивание (приложение: «Недавнее» сменилось) — журнал перечитан, карточка Главной посчитана заново.
    public func updateHome() async {
        await refresh(force: true)
        guard journal != nil else { return }                 // не прочиталось — прежняя карточка остаётся
        home = await homeReport()
    }

    /// Карточка Главной: эта неделя, если в ней что-то слушал; иначе прошлая; иначе этот месяц; иначе карточки нет.
    public func homeReport() async -> StatsReport? {
        let week = currentPeriod(.week)
        var candidates = [week]
        if let last = week.previous(calendar: calendar) { candidates.append(last) }
        candidates.append(currentPeriod(.month))
        for period in candidates {
            guard let report = await report(for: period) else { return nil }
            if !report.isEmpty { return report }
        }
        return nil
    }
}
