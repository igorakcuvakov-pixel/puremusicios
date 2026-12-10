import Foundation

/// Точка вкуса (бас, верх), dB.
public struct TastePoint: Hashable, Sendable, CustomStringConvertible {
    public var b: Double
    public var t: Double

    public init(_ b: Double, _ t: Double) {
        self.b = b
        self.t = t
    }

    public init(_ array: [Double]) { self.init(array[0], array[1]) }

    public var array: [Double] { [b, t] }
    public var taste: Taste { Taste(bassDB: b, trebleDB: t) }
    public static let neutral = TastePoint(0, 0)
    public var description: String { "(\(EQFormat.number(b, digits: 0)), \(EQFormat.number(t, digits: 0)))" }

    /// Чебышёв: max(|Δb|, |Δt|).
    public func distance(to other: TastePoint) -> Double { max(abs(b - other.b), abs(t - other.t)) }
}

/// Оси теста (§4.5): сетка 1 dB, b по возрастанию, внутри — t по возрастанию.
public struct TestAxes: Sendable, Equatable {
    public let id: String
    public let bass: ClosedRange<Int>
    public let treble: ClosedRange<Int>

    public static let headphones = TestAxes(id: "headphones2", bass: -6...10, treble: -6...6)
    public static let car = TestAxes(id: "car2", bass: -6...12, treble: -6...4)

    public var grid: [TastePoint] {
        bass.flatMap { b in treble.map { t in TastePoint(Double(b), Double(t)) } }
    }
}

/// Сравнение: d = f(B) − f(A) + ε; answer −2…+2, положительный — за B.
public struct Comparison: Sendable, Equatable {
    public var a: TastePoint
    public var b: TastePoint
    public var answer: Int

    public init(a: TastePoint, b: TastePoint, answer: Int) {
        self.a = a
        self.b = b
        self.answer = answer
    }
}

/// GP-модель предпочтений по парным сравнениям: Лаплас, ordinal-probit (§4.5 спеки).
public struct PreferenceModel: Sendable {
    public static let sigmaF = 1.5
    public static let lengthScale = 4.0
    public static let jitter = 1e-6
    public static let cuts: [Double] = [-.infinity, -1.5, -0.5, 0.5, 1.5, .infinity]

    public let priorScale: Double
    /// Различные показанные точки в порядке появления.
    public let points: [TastePoint]
    /// Мода апостериора f̂ в points.
    public let f: [Double]
    /// ∇ log p(r | f̂).
    public let gradient: [Double]
    public let iterations: Int
    /// (I + WK)⁻¹W — для ковариаций прогноза.
    private let predictive: [[Double]]

    public init(_ comparisons: [Comparison], priorScale: Double = 8) {
        self.priorScale = priorScale
        var points: [TastePoint] = []
        func index(_ p: TastePoint) -> Int {
            if let i = points.firstIndex(of: p) { return i }
            points.append(p)
            return points.count - 1
        }
        let pairs = comparisons.map { (index($0.a), index($0.b), $0.answer) }
        self.points = points
        let n = points.count
        let K = (0..<n).map { i in (0..<n).map { j in Self.kernel(points[i], points[j]) + (i == j ? Self.jitter : 0) } }
        let m = points.map { Self.priorMean($0, scale: priorScale) }
        var f = m
        var iterations = 0
        for _ in 0..<50 {
            iterations += 1
            let (grad, W) = Self.likelihood(f, pairs)
            let WK = Matrix.multiply(W, K)
            let KW = Matrix.multiply(K, W)
            let rhs = zip(Matrix.apply(W, f), grad).map(+)
            let part1 = Matrix.apply(K, Matrix.solve(Matrix.plusIdentity(WK), rhs))
            let part2 = Matrix.solve(Matrix.plusIdentity(KW), m)
            let next = zip(part1, part2).map(+)
            let delta = zip(next, f).map { abs($0 - $1) }.max() ?? 0
            f = next
            if delta < 1e-9 { break }
        }
        let (grad, W) = Self.likelihood(f, pairs)
        self.f = f
        gradient = grad
        self.iterations = iterations
        let IWK = Matrix.plusIdentity(Matrix.multiply(W, K))
        // Столбцы (I + WK)⁻¹W.
        let columns = (0..<n).map { j in Matrix.solve(IWK, (0..<n).map { W[$0][j] }) }
        predictive = (0..<n).map { i in (0..<n).map { j in columns[j][i] } }
    }

    public static func kernel(_ x: TastePoint, _ y: TastePoint) -> Double {
        let db = x.b - y.b, dt = x.t - y.t
        return sigmaF * sigmaF * exp(-0.5 * (db * db + dt * dt) / (lengthScale * lengthScale))
    }

    public static func priorMean(_ x: TastePoint, scale s: Double) -> Double { -(x.b * x.b + x.t * x.t) / (2 * s * s) }

    /// μ(x) = m(x) + k_xᵀ∇.
    public func mean(_ x: TastePoint) -> Double {
        Self.priorMean(x, scale: priorScale) + zip(points, gradient).reduce(0) { $0 + Self.kernel(x, $1.0) * $1.1 }
    }

    /// cov(x, y) = k(x, y) − k_xᵀ(I + WK)⁻¹W k_y.
    public func covariance(_ x: TastePoint, _ y: TastePoint) -> Double {
        let kx = points.map { Self.kernel(x, $0) }
        let ky = points.map { Self.kernel(y, $0) }
        let v = Matrix.apply(predictive, ky)
        return Self.kernel(x, y) - zip(kx, v).reduce(0) { $0 + $1.0 * $1.1 }
    }

    /// Лучший на сетке и кандидат по EI разности (§4.5).
    public struct Choice: Sendable, Equatable {
        public let best: TastePoint
        public let bestMean: Double
        public let candidate: TastePoint?
        public let candidateMean: Double
        public let candidateSigma: Double
        public let ei: Double
    }

    /// asked — уже заданные пары (без порядка): с лучшим они повторно не задаются.
    public func choose(on grid: [TastePoint], asked: [Comparison]) -> Choice {
        let means = grid.map(mean)
        var bestIndex = 0
        for i in grid.indices where means[i] > means[bestIndex] { bestIndex = i }
        let best = grid[bestIndex]
        let bestVariance = covariance(best, best)
        var top: (index: Int, ei: Double, sigma: Double)?
        for (i, x) in grid.enumerated() where i != bestIndex && x.distance(to: best) >= 2 {
            if asked.contains(where: { ($0.a == best && $0.b == x) || ($0.a == x && $0.b == best) }) { continue }
            let variance = covariance(x, x) + bestVariance - 2 * covariance(x, best)
            let sigma = sqrt(max(variance, 1e-12))
            let delta = means[i] - means[bestIndex]
            let z = delta / sigma
            let ei = delta * Normal.cdf(z) + sigma * Normal.pdf(z)
            if top == nil || ei > top!.ei { top = (i, ei, sigma) }
        }
        return Choice(best: best, bestMean: means[bestIndex], candidate: top.map { grid[$0.index] },
                      candidateMean: top.map { means[$0.index] } ?? 0, candidateSigma: top?.sigma ?? 0, ei: top?.ei ?? 0)
    }

    /// ∇ и W = −∇² логарифма правдоподобия в f.
    private static func likelihood(_ f: [Double], _ pairs: [(Int, Int, Int)]) -> ([Double], [[Double]]) {
        let n = f.count
        var grad = [Double](repeating: 0, count: n)
        var W = [[Double]](repeating: [Double](repeating: 0, count: n), count: n)
        for (ia, ib, r) in pairs {
            let (g, h) = terms(d: f[ib] - f[ia], answer: r)
            grad[ib] += g
            grad[ia] -= g
            W[ib][ib] -= h
            W[ia][ia] -= h
            W[ia][ib] += h
            W[ib][ia] += h
        }
        return (grad, W)
    }

    /// d/dd и d²/dd² log P(r | d), P = Φ(c_hi − d) − Φ(c_lo − d).
    static func terms(d: Double, answer r: Int) -> (g: Double, h: Double) {
        terms(z: d, lo: cuts[r + 2], hi: cuts[r + 3])
    }

    /// d/dz и d²/dz² log P, P = Φ(hi − z) − Φ(lo − z): общая часть пробита для теста машины и подбора по линии
    /// (`LineModel`: победа — пороги (0; +∞), ничья — (−0,5; +0,5)).
    static func terms(z: Double, lo cutLo: Double, hi cutHi: Double) -> (g: Double, h: Double) {
        let lo = cutLo - z, hi = cutHi - z
        // Хвост справа считаем через 1 − Φ, чтобы не терять точность.
        let p = max(lo > 0 ? Normal.cdf(-lo) - Normal.cdf(-hi) : Normal.cdf(hi) - Normal.cdf(lo), 1e-300)
        let g = (Normal.pdf(lo) - Normal.pdf(hi)) / p
        let tlo = lo.isFinite ? lo * Normal.pdf(lo) : 0
        let thi = hi.isFinite ? hi * Normal.pdf(hi) : 0
        return (g, (tlo - thi) / p - g * g)
    }
}

enum Normal {
    static func pdf(_ x: Double) -> Double { x.isFinite ? exp(-0.5 * x * x) / (2 * Double.pi).squareRoot() : 0 }
    static func cdf(_ x: Double) -> Double { 0.5 * erfc(-x / 2.0.squareRoot()) }
}

/// Плотные матрицы n ≤ 25: умножение, решение с выбором ведущего элемента.
enum Matrix {
    static func multiply(_ a: [[Double]], _ b: [[Double]]) -> [[Double]] {
        let n = a.count, m = b.first?.count ?? 0, k = b.count
        return (0..<n).map { i in (0..<m).map { j in (0..<k).reduce(0) { $0 + a[i][$1] * b[$1][j] } } }
    }

    static func apply(_ a: [[Double]], _ v: [Double]) -> [Double] {
        a.map { row in zip(row, v).reduce(0) { $0 + $1.0 * $1.1 } }
    }

    static func plusIdentity(_ a: [[Double]]) -> [[Double]] {
        a.enumerated().map { i, row in row.enumerated().map { j, x in i == j ? x + 1 : x } }
    }

    static func solve(_ a: [[Double]], _ b: [Double]) -> [Double] {
        let n = a.count
        var m = a.enumerated().map { $1 + [b[$0]] }
        for c in 0..<n {
            let p = (c..<n).max { abs(m[$0][c]) < abs(m[$1][c]) }!
            m.swapAt(c, p)
            for r in 0..<n where r != c {
                let factor = m[r][c] / m[c][c]
                if factor != 0 { for k in c...n { m[r][k] -= factor * m[c][k] } }
            }
        }
        return (0..<n).map { m[$0][n] / m[$0][$0] }
    }
}
