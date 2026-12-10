@testable import Equalizer
import Foundation
import Testing

/// Модельный слушатель Example B: u = −((b − b₀)/4)² − ((t − t₀)/3)², ответ — разность u с порогами ±0,5 и ±1,5.
struct ModelListener {
    var optimum: TastePoint

    func utility(_ x: TastePoint) -> Double {
        -(pow((x.b - optimum.b) / 4, 2) + pow((x.t - optimum.t) / 3, 2))
    }

    func answer(_ a: TastePoint, _ b: TastePoint, noise: Double = 0) -> Int {
        let d = utility(b) - utility(a) + noise
        if d >= 1.5 { return 2 }
        if d >= 0.5 { return 1 }
        if d > -0.5 { return 0 }
        if d > -1.5 { return -1 }
        return -2
    }
}

/// SplitMix64 — воспроизводимый ГСЧ для тестов.
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// N(0, 1) по Боксу — Мюллеру.
    mutating func gaussian() -> Double {
        let u1 = max(Double.ulpOfOne, Double.random(in: 0..<1, using: &self))
        let u2 = Double.random(in: 0..<1, using: &self)
        return (-2 * log(u1)).squareRoot() * cos(2 * .pi * u2)
    }
}

struct PreferenceTests {
    /// Example B, после пробы 1: f̂, ∇, кандидаты и EI.
    @Test func afterTrialOne() {
        let model = PreferenceModel([Comparison(a: .neutral, b: TastePoint(8, -4), answer: -2)])
        #expect(abs(model.f[0] - 0.810) < 1e-3)
        #expect(abs(model.f[1] - -1.435) < 1e-3)
        #expect(abs(model.gradient[0] - 0.392) < 1e-3)
        #expect(model.iterations <= 6)
        let choice = model.choose(on: TestAxes.headphones.grid, asked: [Comparison(a: .neutral, b: TastePoint(8, -4), answer: -2)])
        #expect(choice.best == .neutral)
        #expect(abs(choice.bestMean - 0.810) < 1e-3)
        #expect(choice.candidate == TastePoint(-4, 3))
        #expect(abs(choice.ei - 0.3470) < 1e-4)
        #expect(abs(choice.candidateMean - 0.2064) < 1e-4)
        #expect(abs(choice.candidateSigma - 1.5066) < 1e-4)
    }

    static func run(_ listener: ModelListener, first: TastePoint, axes: TestAxes = .headphones,
                    flipTrial8: Bool = false) -> (TestSession, [TastePoint]) {
        var session = TestSession(axes: axes, firstPoint: first)
        var bests: [TastePoint] = []
        while let plan = session.phase.plan {
            var r = listener.answer(plan.a, plan.b)
            if flipTrial8, plan.number == 8 { r = r != 0 ? -r : 1 }
            session.answer(r)
            if !plan.confirmation, let best = session.lastChoice?.best { bests.append(best) }
        }
        return (session, bests)
    }

    /// Вся сессия Example B: лучшие по пробам, x* = (3, 1), контрольные согласованы, подтверждение +2.
    @Test func exampleBSession() throws {
        let (session, bests) = Self.run(ModelListener(optimum: TastePoint(5, 1)), first: TastePoint(8, -4))
        #expect(bests == [TastePoint(0, 0), TastePoint(1, 0), TastePoint(2, 1), TastePoint(1, 1), TastePoint(2, 1),
                          TastePoint(3, 1), TastePoint(3, 1), TastePoint(3, 1), TastePoint(3, 1), TastePoint(3, 1),
                          TastePoint(3, 1), TastePoint(3, 1)])
        let plans = session.trials.map { (TastePoint($0.a), TastePoint($0.b), $0.answer) }
        #expect(plans[1] == (TastePoint(0, 0), TastePoint(-4, 3), -2))
        #expect(plans[2] == (TastePoint(1, 0), TastePoint(-1, -3), -2))
        #expect(plans[3] == (TastePoint(8, -4), TastePoint(0, 0), 2))
        #expect(plans[7] == (TastePoint(2, 3), TastePoint(3, 1), 1))
        #expect(plans[11] == (TastePoint(3, 1), TastePoint(5, 3), 0))
        #expect(session.trials.map(\.excerpt).prefix(6) == [0, 1, 2, 0, 1, 2])
        #expect(session.trials.filter(\.control).count == 2)
        guard case .finished(let outcome) = session.phase else { Issue.record("не закончилась"); return }
        #expect(outcome.found == TastePoint(3, 1))
        #expect(outcome.controlsInconsistent == 0)
        #expect(outcome.confirmScore == 2)
        #expect(outcome.result == TastePoint(3, 1))
        #expect(session.trials.count == 14)
        let record = try #require(session.record(at: Date(timeIntervalSince1970: 0)))
        #expect(record.axes == "headphones2" && record.result == Taste(bassDB: 3, trebleDB: 1))
    }

    /// Противоречивый контроль в пробе 8: 1 противоречие, s = 4, x* = (3, 2).
    @Test func contradictoryControl() {
        let (session, _) = Self.run(ModelListener(optimum: TastePoint(5, 1)), first: TastePoint(8, -4), flipTrial8: true)
        guard case .finished(let outcome) = session.phase else { Issue.record("не закончилась"); return }
        #expect(outcome.controlsInconsistent == 1)
        #expect(outcome.weakDifferences)
        #expect(outcome.found == TastePoint(3, 2))
    }

    /// Оптимум в нейтрали → (0, 0), подтверждение пропущено.
    @Test func neutralOptimum() {
        let (session, _) = Self.run(ModelListener(optimum: .neutral), first: TastePoint(8, -4))
        guard case .finished(let outcome) = session.phase else { Issue.record("не закончилась"); return }
        #expect(outcome.result == .neutral)
        #expect(outcome.confirmScore == nil)
    }

    /// Машина (оси 19×11): оптимум (9, −2), первая точка (10, 2) → (9, −2).
    @Test func carSession() {
        let (session, _) = Self.run(ModelListener(optimum: TastePoint(9, -2)), first: TastePoint(10, 2), axes: .car)
        guard case .finished(let outcome) = session.phase else { Issue.record("не закончилась"); return }
        #expect(outcome.found == TastePoint(9, -2))
        #expect(TestAxes.car.grid.count == 209 && TestAxes.headphones.grid.count == 221)
    }

    /// Монте-Карло: 120 сессий, сид 7, шум N(0, 1) → u(x*) ≥ −0,5 не реже 0,75, хуже нейтрали ≤ 5 %.
    @Test func monteCarlo() {
        var rng = SplitMix64(state: 7)
        var good = 0, worse = 0
        let grid = TestAxes.headphones.grid
        for _ in 0..<120 {
            let listener = ModelListener(optimum: grid.randomElement(using: &rng)!)
            var session = TestSession(axes: .headphones, firstPoint: TestSession.firstPoint(axes: .headphones, using: &rng))
            while let plan = session.phase.plan {
                session.answer(listener.answer(plan.a, plan.b, noise: rng.gaussian()))
            }
            guard case .finished(let outcome) = session.phase else { continue }
            let u = listener.utility(outcome.found)
            if u >= -0.5 { good += 1 }
            if u < listener.utility(.neutral) { worse += 1 }
        }
        #expect(Double(good) / 120 >= 0.75, "u ≥ −0,5: \(good)/120")
        #expect(Double(worse) / 120 <= 0.05, "хуже нейтрали: \(worse)/120")
        print("MC good \(good)/120 worse \(worse)/120")
    }
}
