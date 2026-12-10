import Foundation
import Observation
import Core
import Library

/// Что выполняет прогон: настоящий `RepackRunner` или подставной в тестах.
public protocol RepackRunning: Sendable {
    func run(_ jobs: [RepackJob], snapshotFirst: Bool,
             progress: @escaping @Sendable (_ handled: Int, _ total: Int) -> Void) async -> RepackRunner.Report
}

extension RepackRunner: RepackRunning {}

/// Состояние перепаковки для «Качество и память» (план 07). Намерение «перепаковать» хранится в UserDefaults
/// (`plastinka.repack.target`: ступень или `evacuate`): остановка, сбой, закрытие приложения оставляют его —
/// экран показывает «Прервано: осталось N» и «Продолжить» (автозапуска нет). Чистится, когда прогон дошёл до конца.
@MainActor @Observable
public final class RepackBoard {
    public enum State: Equatable, Sendable {
        case idle
        case planning
        case running(done: Int, total: Int)
        case finished(RepackRunner.Report)
        case failed(String)
    }

    /// Что делает прогон: перепаковка всей библиотеки в ступень, «Освободить место» или «Ужать подкасты» (план 26:
    /// только подкасты, ступень «Эконом»; уже не выше — не трогаются).
    public enum Goal: Equatable, Sendable {
        case step(QualityStep)
        case evacuate
        case podcasts

        var rawValue: String {
            switch self {
            case .step(let step): step.rawValue
            case .evacuate: Self.evacuateRaw
            case .podcasts: Self.podcastsRaw
            }
        }

        init?(rawValue: String) {
            if rawValue == Self.evacuateRaw {
                self = .evacuate
            } else if rawValue == Self.podcastsRaw {
                self = .podcasts
            } else if let step = QualityStep(rawValue: rawValue) {
                self = .step(step)
            } else {
                return nil
            }
        }

        static let evacuateRaw = "evacuate"
        static let podcastsRaw = "podcasts"
    }

    /// План 26: ступень «Ужать подкасты».
    public nonisolated static let podcastStep = QualityStep.economy

    public nonisolated static let targetKey = "plastinka.repack.target"
    public nonisolated static let stoppedByUserKey = "plastinka.repack.stoppedByUser"

    public private(set) var state: State = .idle
    /// Прогноз для выбранной ступени («340 треков · освободится 0,39 ГБ»).
    public private(set) var forecast: RepackPlan?
    /// План «Освободить место» для текущего бюджета; nil — бюджет не задан или не превышен.
    public private(set) var evacuation: EvacuationPlan?
    /// План 26: «Ужать подкасты» — сколько подкастов выше «Эконома» и сколько освободится; пусто — нечего ужимать.
    public private(set) var podcastForecast: RepackPlan?
    /// Σ текущих версий — «Занято 3,2 ГБ».
    public private(set) var usedBytes: Int64?
    /// Прерванный прогон: цель и сколько осталось по свежему плану.
    public private(set) var interrupted: (goal: Goal, remaining: Int)?
    public private(set) var readError: String?
    public var isRunning: Bool {
        switch state {
        case .planning, .running: true
        default: false
        }
    }

    @ObservationIgnored let store: LibraryStore
    @ObservationIgnored let runner: any RepackRunning
    @ObservationIgnored let defaults: UserDefaults
    @ObservationIgnored let budgetBytes: @MainActor () -> Int64
    @ObservationIgnored private var task: Task<RepackRunner.Report?, Never>?
    /// Есть ли недоделанная работа после прогона (`true`) — приложение ставит фоновую задачу.
    @ObservationIgnored public var onWorkLeft: (@MainActor (_ left: Bool, _ byUser: Bool) -> Void)?

    public init(store: LibraryStore, runner: any RepackRunning, defaults: UserDefaults = .standard,
                budgetBytes: @escaping @MainActor () -> Int64) {
        self.store = store
        self.runner = runner
        self.defaults = defaults
        self.budgetBytes = budgetBytes
    }

    /// Сохранённое намерение (прерванный прогон); nil — нет.
    public var pendingGoal: Goal? {
        defaults.string(forKey: Self.targetKey).flatMap(Goal.init(rawValue:))
    }

    /// Пользователь нажал «Остановить»: фоновая задача прогон не продолжает.
    public var stoppedByUser: Bool { defaults.bool(forKey: Self.stoppedByUserKey) }

    // MARK: - Прогноз

    /// Прогноз для ступени, занятое место, план эвакуации и прерванный прогон — чтение базы вне главного потока.
    public func refresh(step: QualityStep) async {
        let store = self.store
        let budget = budgetBytes()
        let goal = pendingGoal
        do {
            let snapshot = try await Task.detached(priority: .userInitiated) {
                let candidates = try store.repackCandidates()
                let total = try store.totalCurrentBytes()
                let stats = budget > 0 && total > budget ? try store.listeningStats() : [:]
                return (candidates, total, stats)
            }.value
            let (candidates, total, stats) = snapshot
            forecast = RepackPlanner.plan(to: step, candidates: candidates)
            podcastForecast = RepackPlanner.plan(to: Self.podcastStep, candidates: candidates.filter(\.isPodcast))
            usedBytes = total
            evacuation = budget > 0 && total > budget
                ? Evacuation.plan(candidates: candidates, stats: stats, budgetBytes: budget, totalBytes: total) : nil
            if let goal, !isRunning {
                interrupted = (goal, Self.jobs(for: goal, candidates: candidates, stats: stats, budget: budget,
                                               total: total).count)
            } else {
                interrupted = nil
            }
            readError = nil
        } catch {
            readError = "Библиотека не читается: \(error.localizedDescription)"
        }
    }

    nonisolated static func jobs(for goal: Goal, candidates: [RepackCandidate], stats: [String: ListenStat], budget: Int64,
                     total: Int64) -> [RepackJob] {
        switch goal {
        case .step(let step):
            RepackPlanner.plan(to: step, candidates: candidates).jobs
        case .evacuate:
            Evacuation.plan(candidates: candidates, stats: stats, budgetBytes: budget, totalBytes: total).jobs
        case .podcasts:
            RepackPlanner.plan(to: podcastStep, candidates: candidates.filter(\.isPodcast)).jobs
        }
    }

    // MARK: - Прогон

    /// «Перепаковать» в ступень. Во время прогона повторный запуск игнорируется.
    @discardableResult
    public func start(step: QualityStep) -> Task<RepackRunner.Report?, Never>? {
        begin(.step(step))
    }

    /// «Освободить место»: перепаковать редко слушаемые ступенью ниже до бюджета.
    @discardableResult
    public func startEvacuation() -> Task<RepackRunner.Report?, Never>? {
        begin(.evacuate)
    }

    /// План 26: «Ужать подкасты» — только подкасты, в «Эконом».
    @discardableResult
    public func startPodcasts() -> Task<RepackRunner.Report?, Never>? {
        begin(.podcasts)
    }

    /// «Продолжить» прерванный прогон (и фоновая задача): план строится заново из базы.
    @discardableResult
    public func resume() -> Task<RepackRunner.Report?, Never>? {
        guard let goal = pendingGoal else { return nil }
        return begin(goal)
    }

    /// «Остановить»: трек в работе дописывается, остальное ждёт «Продолжить». Намерение остаётся.
    public func cancel(byUser: Bool = true) {
        if byUser { defaults.set(true, forKey: Self.stoppedByUserKey) }
        task?.cancel()
    }

    /// Ждать текущий прогон (фоновая задача).
    public func wait() async -> RepackRunner.Report? {
        await task?.value
    }

    private func begin(_ goal: Goal) -> Task<RepackRunner.Report?, Never>? {
        guard !isRunning else { return nil }
        defaults.set(goal.rawValue, forKey: Self.targetKey)
        defaults.removeObject(forKey: Self.stoppedByUserKey)
        state = .planning
        interrupted = nil
        let store = self.store
        let runner = self.runner
        let budget = budgetBytes()
        let task = Task { [weak self] () -> RepackRunner.Report? in
            let jobs: [RepackJob]
            do {
                jobs = try await Task.detached(priority: .utility) {
                    let candidates = try store.repackCandidates()
                    let total = try store.totalCurrentBytes()
                    let stats = goal == .evacuate ? try store.listeningStats() : [:]
                    return Self.jobs(for: goal, candidates: candidates, stats: stats, budget: budget, total: total)
                }.value
            } catch {
                self?.state = .failed("Библиотека не читается: \(error.localizedDescription)")
                return nil
            }
            self?.state = .running(done: 0, total: jobs.count)
            let report = await runner.run(jobs, snapshotFirst: true) { [weak self] handled, total in
                Task { @MainActor in
                    guard let self, case .running = self.state else { return }
                    self.state = .running(done: handled, total: total)
                }
            }
            self?.finish(report)
            return report
        }
        self.task = task
        onWorkLeft?(true, false)
        return task
    }

    private func finish(_ report: RepackRunner.Report) {
        state = .finished(report)
        let left = report.cancelled || report.stopReason != nil || report.deferred > 0
        if !left { defaults.removeObject(forKey: Self.targetKey) }
        onWorkLeft?(left, stoppedByUser)
        task = nil
    }
}
