import Foundation

/// Сессия теста подбора вкуса (§3.6, §4.5): 12 проб, контрольные 4 и 8, остановка, подтверждение. Чистая логика.
public struct TestSession: Sendable {
    /// Проба: A — лучший на момент пробы, B — кандидат; порядок на экране случайный (его меняет TestRunner).
    public struct Plan: Sendable, Equatable {
        public let number: Int          // 1…12; подтверждение — 13 и 14
        public let a: TastePoint
        public let b: TastePoint
        public let excerpt: Int         // 0…2
        public let control: Bool
        public let confirmation: Bool
    }

    public struct Outcome: Sendable, Equatable {
        public let result: TastePoint
        public let found: TastePoint
        public let controlsInconsistent: Int
        public let confirmScore: Int?
        /// Было противоречие: «Различия слабые — оставляю ближе к нейтрали».
        public var weakDifferences: Bool { controlsInconsistent > 0 }
        /// Подтверждение проиграло: «Найденное не победило коррекцию».
        public var rejected: Bool { (confirmScore ?? 0) < 0 }
    }

    public enum Phase: Sendable, Equatable {
        case trial(Plan)
        case finished(Outcome)

        public var plan: Plan? { if case .trial(let plan) = self { plan } else { nil } }
    }

    public static let earlyStopEI = 0.05

    public let axes: TestAxes
    public private(set) var phase: Phase
    public private(set) var trials: [Trial] = []
    /// Последний выбор модели (для журнала и тестов).
    public private(set) var lastChoice: PreferenceModel.Choice?
    private var comparisons: [Comparison] = []
    private var bestHistory: [TastePoint] = []
    private var controlSource8 = 0
    private var found = TastePoint.neutral
    private var inconsistent = 0
    private var confirmAnswers: [Int] = []
    private let grid: [TastePoint]

    public init(axes: TestAxes, firstPoint: TastePoint) {
        self.axes = axes
        grid = axes.grid
        phase = .trial(Plan(number: 1, a: .neutral, b: firstPoint, excerpt: 0, control: false, confirmation: false))
    }

    /// Первая точка: случайная точка сетки с max(|b|, |t|) ≥ 4.
    public static func firstPoint(axes: TestAxes, using rng: inout some RandomNumberGenerator) -> TastePoint {
        axes.grid.filter { $0.distance(to: .neutral) >= 4 }.randomElement(using: &rng)!
    }

    /// Ответ на текущую пробу: −2…+2, положительный — за B плана.
    public mutating func answer(_ r: Int) {
        guard case .trial(let plan) = phase else { return }
        let r = max(-2, min(2, r))
        trials.append(Trial(a: plan.a.array, b: plan.b.array, answer: r, excerpt: plan.excerpt, control: plan.control))
        if plan.confirmation {
            confirmAnswers.append(r)
            phase = confirmAnswers.count < 2 ? .trial(confirmPlan(number: 14, excerpt: 1)) : .finished(outcome())
            return
        }
        comparisons.append(Comparison(a: plan.a, b: plan.b, answer: r))
        let model = PreferenceModel(comparisons)
        let choice = model.choose(on: grid, asked: comparisons)
        lastChoice = choice
        bestHistory.append(choice.best)
        let n = plan.number
        let stable = bestHistory.count >= 4 && Set(bestHistory.suffix(4)).count == 1
        if n >= 12 || (n >= 8 && stable && choice.ei < Self.earlyStopEI) || choice.candidate == nil {
            finishTrials(best: choice.best)
            return
        }
        let next = n + 1
        let excerpt = (next - 1) % EQConstants.excerptCount
        switch next {
        case 4:
            let source = comparisons[0]
            phase = .trial(Plan(number: 4, a: source.b, b: source.a, excerpt: excerpt, control: true, confirmation: false))
        case 8:
            // Из проб 5–7 — с самым сильным ответом (при равенстве — последняя), в обратном порядке.
            controlSource8 = [4, 5, 6].max { (abs(comparisons[$0].answer), $0) < (abs(comparisons[$1].answer), $1) }!
            let source = comparisons[controlSource8]
            phase = .trial(Plan(number: 8, a: source.b, b: source.a, excerpt: excerpt, control: true, confirmation: false))
        default:
            phase = .trial(Plan(number: next, a: choice.best, b: choice.candidate!, excerpt: excerpt,
                                control: false, confirmation: false))
        }
    }

    /// Запись для профиля (`EQProfile.lastTest`).
    public func record(at date: Date) -> TestRecord? {
        guard case .finished(let outcome) = phase else { return nil }
        return TestRecord(at: date, axes: axes.id, trials: trials, controlsInconsistent: outcome.controlsInconsistent,
                          confirmScore: outcome.confirmScore, result: outcome.result.taste)
    }

    private mutating func finishTrials(best: TastePoint) {
        var pairs: [(Int, Int)] = []
        if comparisons.count >= 4 { pairs.append((0, 3)) }
        if comparisons.count >= 8 { pairs.append((controlSource8, 7)) }
        // Повтор показан в обратном порядке: согласовано, если ответ за ту же точку.
        inconsistent = pairs.filter { comparisons[$0.0].answer * -comparisons[$0.1].answer < 0 }.count
        found = best
        if inconsistent > 0 {
            found = PreferenceModel(comparisons, priorScale: 4).choose(on: grid, asked: comparisons).best
        }
        if found.distance(to: .neutral) <= 1 {
            phase = .finished(outcome())
        } else {
            phase = .trial(confirmPlan(number: 13, excerpt: 0))
        }
    }

    private func confirmPlan(number: Int, excerpt: Int) -> Plan {
        Plan(number: number, a: .neutral, b: found, excerpt: excerpt, control: false, confirmation: true)
    }

    private func outcome() -> Outcome {
        let score = confirmAnswers.isEmpty ? nil : confirmAnswers.reduce(0, +)
        let result = (score ?? 0) >= 0 ? found : .neutral
        return Outcome(result: result, found: found, controlsInconsistent: inconsistent, confirmScore: score)
    }
}
