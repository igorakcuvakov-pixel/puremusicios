@testable import Equalizer
import Foundation
import Testing

/// Медленные и временны́е тесты (решение 9 плана 31) идут только в оптимизированной сборке:
/// `EQ_SLOW=1 swift test --scratch-path .build/opt -Xswiftc -O …` (у `-c release` не собираются DEBUG-тесты пакета).
enum Build {
    static let isOptimized = ProcessInfo.processInfo.environment["EQ_SLOW"] == "1"
}

/// Модельный слушатель §4.4.8: полезность −Σ((g_i − g*_i)/s_i)², s = (3; 2; 2; 2,5; 3) dB. Ответ — argmax по 41 точке
/// линии с шумом η·N(0, 1); промах — случайная точка; разброс полезности на линии < 0,2 — «Разницы не слышу».
struct LineListener {
    static let widths = [3.0, 2, 2, 2.5, 3]
    var optimum: [Double]
    var noise: Double
    var misses = 0.0

    func utility(_ g: [Double]) -> Double {
        -zip(zip(g, optimum), Self.widths).map { pow(($0.0 - $0.1) / $1, 2) }.reduce(0, +)
    }

    func answer(_ line: LineSession.Line, using rng: inout SplitMix64) -> Double? {
        let ts = (0...40).map { Double($0) / 40 }
        let truth = ts.map { utility(line.db(at: $0)) }
        if truth.max()! - truth.min()! < 0.2 { return nil }
        if Double.random(in: 0..<1, using: &rng) < misses { return ts.randomElement(using: &rng)! }
        let noisy = truth.map { $0 + noise * rng.gaussian() }
        return ts[noisy.indices.max { noisy[$0] < noisy[$1] }!]
    }

    /// Сессия до остановки: Чебышёв итога x̂ к оптимуму (dB), регрет −u(x̂), шагов; время шагов (nextLine + answer).
    func run(seed: UInt64) throws -> (chebyshev: Double, regret: Double, steps: Int, time: Duration) {
        var rng = SplitMix64(state: seed)
        var session = LineSession()
        let clock = ContinuousClock()
        var time = Duration.zero
        while !session.isFinished {
            let start = clock.now
            let line = session.nextLine(using: &rng)
            time += clock.now - start
            let t = answer(line, using: &rng)
            let again = clock.now
            try session.answer(t: t)
            time += clock.now - again
        }
        let x = session.resultDB
        return (zip(x, optimum).map { abs($0 - $1) }.max()!, -utility(x), session.stepsDone, time)
    }
}

/// Сценарии §7.2: сиды SplitMix64(state: 1…N); оптимум — из SplitMix64(state: 1000 + сид).
struct LineListenerTests {
    struct Summary {
        var chebyshev: [Double] = [], regret: [Double] = [], steps: [Int] = []
        var time = Duration.zero
        var mean: Double { chebyshev.reduce(0, +) / Double(chebyshev.count) }
        var meanRegret: Double { regret.reduce(0, +) / Double(regret.count) }
        func share(within db: Double) -> Double { Double(chebyshev.filter { $0 <= db }.count) / Double(chebyshev.count) }
    }

    static func scenario(count: Int, noise: Double, misses: Double = 0,
                         optimum: (inout SplitMix64) -> [Double]) throws -> Summary {
        var summary = Summary()
        for seed in 1...count {
            var orng = SplitMix64(state: 1000 + UInt64(seed))
            let listener = LineListener(optimum: optimum(&orng), noise: noise, misses: misses)
            let r = try listener.run(seed: UInt64(seed))
            summary.chebyshev.append(r.chebyshev)
            summary.regret.append(r.regret)
            summary.steps.append(r.steps)
            summary.time += r.time
        }
        return summary
    }

    /// Оптимум равномерно внутри куба с отступом 10 %.
    static func inside(_ rng: inout SplitMix64) -> [Double] {
        EQConstants.lineAxes.map { axis in
            let w = axis.range.upperBound - axis.range.lowerBound
            return Double.random(in: (axis.range.lowerBound + 0.1 * w)...(axis.range.upperBound - 0.1 * w), using: &rng)
        }
    }

    /// S5: оптимум Example A, 10 сессий (обычный `swift test`) — среднее ≤ 1,0 dB.
    @Test func s5ExampleOptimum() throws {
        let s = try Self.scenario(count: 10, noise: 0.25) { _ in [3, -1, 1, -1.5, 1] }
        #expect(s.mean <= 1.0, "среднее \(s.mean)")
        #expect(s.steps.allSatisfy { (12...15).contains($0) })
    }

    /// S1: 100 сессий, η 0,25 — среднее ≤ 1,0; ≥ 95 % в 1,5 dB; 100 % в 2,5 dB; регрет ≤ 0,25; 12–15 шагов.
    @Test(.enabled(if: Build.isOptimized)) func s1Uniform() throws {
        let s = try Self.scenario(count: 100, noise: 0.25, optimum: Self.inside)
        #expect(s.mean <= 1.0, "среднее \(s.mean)")
        #expect(s.share(within: 1.5) >= 0.95, "в 1,5 dB: \(s.share(within: 1.5))")
        #expect(s.share(within: 2.5) == 1)
        #expect(s.meanRegret <= 0.25, "регрет \(s.meanRegret)")
        #expect(s.steps.allSatisfy { (12...15).contains($0) })
    }

    /// S2: η 0,5 и 10 % промахов — ≥ 80 % в 2,0 dB; регрет ≤ 0,8.
    @Test(.enabled(if: Build.isOptimized)) func s2Noisy() throws {
        let s = try Self.scenario(count: 100, noise: 0.5, misses: 0.1, optimum: Self.inside)
        #expect(s.share(within: 2.0) >= 0.8, "в 2 dB: \(s.share(within: 2.0))")
        #expect(s.meanRegret <= 0.8, "регрет \(s.meanRegret)")
    }

    /// S3: оптимум — нейтраль, 40 сессий: среднее ≤ 1,0; ≥ 90 % в 1,5 dB.
    @Test(.enabled(if: Build.isOptimized)) func s3Neutral() throws {
        let s = try Self.scenario(count: 40, noise: 0.25) { _ in [0, 0, 0, 0, 0] }
        #expect(s.mean <= 1.0, "среднее \(s.mean)")
        #expect(s.share(within: 1.5) >= 0.9)
    }

    /// S4: угол (+6; −2,5; +2,5; −3; +3), 40 сессий: 100 % в 2,5 dB; среднее ≤ 1,3.
    @Test(.enabled(if: Build.isOptimized)) func s4Corner() throws {
        let s = try Self.scenario(count: 40, noise: 0.25) { _ in [6, -2.5, 2.5, -3, 3] }
        #expect(s.share(within: 2.5) == 1)
        #expect(s.mean <= 1.3, "среднее \(s.mean)")
    }

    /// Бюджет §4.10: пересчёт модели + поиск линии ≤ 25 мс в среднем на шаг (Mac, -O); 10 сессий S1, среди них есть
    /// сессии на все 15 шагов (n до 36).
    @Test(.enabled(if: Build.isOptimized)) func lineStepBudget() throws {
        let s = try Self.scenario(count: 10, noise: 0.25, optimum: Self.inside)
        let steps = s.steps.reduce(0, +)
        #expect(s.steps.contains(15))
        #expect(s.time / steps <= .milliseconds(25), "среднее \(s.time / steps)")
    }
}
