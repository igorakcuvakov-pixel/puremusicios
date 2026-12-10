import Foundation

/// GP-модель подбора поиском по линии (спека 2026-12-07, §4.4): ARD-SE на кубе [0; 1]⁵, априорное среднее к нейтрали,
/// пробит + ничья, Лаплас (Ньютон), прогноз μ/cov; EI и поиск x^EI — расширение ниже (задача 3 плана 31).
/// Чистая логика: без звука, времени и случайности.
public struct LineModel: Sendable {
    /// Сравнение показанных точек (индексы в `points`): a ≻ b или a ~ b («Разницы не слышу»).
    public struct Comparison: Sendable, Equatable {
        public let a: Int
        public let b: Int
        public let tie: Bool

        public init(_ a: Int, beats b: Int) {
            self.a = a
            self.b = b
            tie = false
        }

        public init(_ a: Int, ties b: Int) {
            self.a = a
            self.b = b
            tie = true
        }
    }

    public enum FitError: Error, Equatable {
        /// f̂ не конечен или матрица Ньютона вырождена.
        case notFinite
        /// Ньютон не уложился в 50 итераций.
        case notConverged
    }

    public let points: [[Double]]
    public let comparisons: [Comparison]
    /// Мода апостериора f̂ в points.
    public let f: [Double]
    /// ∇ log p в f̂.
    public let gradient: [Double]
    public let iterations: Int
    private let n: Int
    /// (I + WK)⁻¹W, n × n по строкам — для ковариаций прогноза.
    private let predictive: [Double]

    /// start — f̂ прошлого шага для старых точек (новые — m); nil — m для всех. jitter — добавка к диагонали K.
    public init(points: [[Double]], comparisons: [Comparison], start: [Double]? = nil,
                jitter: Double = EQConstants.lineJitter) throws {
        let n = points.count
        self.n = n
        self.points = points
        self.comparisons = comparisons
        var k = [Double](repeating: 0, count: n * n)
        for i in 0..<n {
            for j in 0..<n { k[i * n + j] = Self.kernel(points[i], points[j]) + (i == j ? jitter : 0) }
        }
        let m = points.map(Self.priorMean)
        var f = m
        if let start { for i in 0..<min(start.count, n) where start[i].isFinite { f[i] = start[i] } }
        var iterations = 0
        var converged = false
        for _ in 0..<50 {
            iterations += 1
            let (grad, w) = Self.likelihood(f, comparisons, n: n)
            guard let lu = LUDecomposition(Self.identityPlus(w, times: k, n: n), n: n) else { throw FitError.notFinite }
            var rhs = Self.apply(w, f, n: n)
            for i in 0..<n { rhs[i] += grad[i] }
            let part1 = Self.apply(k, lu.solve(rhs), n: n)
            let part2 = lu.solveTransposed(m)                   // (I + KW)⁻¹m: I + KW = (I + WK)ᵀ
            var delta = 0.0
            for i in 0..<n {
                let next = part1[i] + part2[i]
                delta = max(delta, abs(next - f[i]))
                f[i] = next
            }
            guard f.allSatisfy(\.isFinite) else { throw FitError.notFinite }
            if delta < 1e-9 {
                converged = true
                break
            }
        }
        guard converged else { throw FitError.notConverged }
        let (grad, w) = Self.likelihood(f, comparisons, n: n)
        guard let lu = LUDecomposition(Self.identityPlus(w, times: k, n: n), n: n) else { throw FitError.notFinite }
        var predictive = [Double](repeating: 0, count: n * n)
        for j in 0..<n {
            let column = lu.solve((0..<n).map { w[$0 * n + j] })
            for i in 0..<n { predictive[i * n + j] = column[i] }
        }
        self.f = f
        gradient = grad
        self.iterations = iterations
        self.predictive = predictive
    }

    // MARK: - Ядро и априорное среднее (§4.4.2)

    /// k(u, v) = σ_f²·exp(−½·Σ (u_i − v_i)²/ℓ²).
    public static func kernel(_ u: [Double], _ v: [Double]) -> Double {
        var s = 0.0
        for i in 0..<LineCube.dimensions {
            let d = (u[i] - v[i]) / EQConstants.lineLengthScale
            s += d * d
        }
        return EQConstants.lineSigmaF * EQConstants.lineSigmaF * exp(-0.5 * s)
    }

    /// m(u) = −0,02·Σ ((u_i − u0_i)/0,5)².
    public static func priorMean(_ u: [Double]) -> Double {
        var s = 0.0
        for i in 0..<LineCube.dimensions {
            let d = (u[i] - LineCube.neutral[i]) / 0.5
            s += d * d
        }
        return -EQConstants.linePriorWeight * s
    }

    // MARK: - Прогноз (§4.4.5)

    /// μ(u) = m(u) + k_uᵀ∇.
    public func mean(_ u: [Double]) -> Double {
        var s = Self.priorMean(u)
        for i in 0..<n { s += Self.kernel(u, points[i]) * gradient[i] }
        return s
    }

    /// cov(u, v) = k(u, v) − k_uᵀ(I + WK)⁻¹W k_v.
    public func covariance(_ u: [Double], _ v: [Double]) -> Double {
        let ku = points.map { Self.kernel(u, $0) }
        let kv = points.map { Self.kernel(v, $0) }
        let akv = Self.apply(predictive, kv, n: n)
        var s = Self.kernel(u, v)
        for i in 0..<n { s -= ku[i] * akv[i] }
        return s
    }

    /// x⁺ — argmax μ по показанным точкам; при равенстве — меньший индекс.
    public var bestIndex: Int {
        var best = 0, bestMean = -Double.infinity
        for i in 0..<n {
            let mu = mean(points[i])
            if mu > bestMean {
                best = i
                bestMean = mu
            }
        }
        return best
    }

    // MARK: - Правдоподобие (§4.4.4)

    /// ∇ и W = −∇² log p по f: победа — пороги (0; +∞), ничья — (−0,5; +0,5) в единицах √2·σ_n.
    private static func likelihood(_ f: [Double], _ comparisons: [Comparison], n: Int) -> ([Double], [Double]) {
        let scale = 1 / (2.0.squareRoot() * EQConstants.lineNoise)
        var grad = [Double](repeating: 0, count: n)
        var w = [Double](repeating: 0, count: n * n)
        for c in comparisons {
            let z = (f[c.a] - f[c.b]) * scale
            let (g, h) = c.tie ? PreferenceModel.terms(z: z, lo: -EQConstants.lineTieCut, hi: EQConstants.lineTieCut)
                : PreferenceModel.terms(z: z, lo: 0, hi: .infinity)
            grad[c.a] += g * scale
            grad[c.b] -= g * scale
            let hh = h * scale * scale
            w[c.a * n + c.a] -= hh
            w[c.b * n + c.b] -= hh
            w[c.a * n + c.b] += hh
            w[c.b * n + c.a] += hh
        }
        return (grad, w)
    }

    /// Вероятность ответа при разности f_a − f_b (для тестов и журнала): победа a или ничья.
    public static func probability(_ difference: Double, tie: Bool) -> Double {
        let z = difference / (2.0.squareRoot() * EQConstants.lineNoise)
        return tie ? Normal.cdf(EQConstants.lineTieCut - z) - Normal.cdf(-EQConstants.lineTieCut - z) : Normal.cdf(z)
    }

    // MARK: - Плотная алгебра n ≤ 37 (по строкам)

    static func apply(_ a: [Double], _ v: [Double], n: Int) -> [Double] {
        (0..<n).map { i in
            var s = 0.0
            for j in 0..<n { s += a[i * n + j] * v[j] }
            return s
        }
    }

    /// I + W·K.
    static func identityPlus(_ w: [Double], times k: [Double], n: Int) -> [Double] {
        var out = [Double](repeating: 0, count: n * n)
        for i in 0..<n {
            for l in 0..<n where w[i * n + l] != 0 {
                let wil = w[i * n + l]
                for j in 0..<n { out[i * n + j] += wil * k[l * n + j] }
            }
            out[i * n + i] += 1
        }
        return out
    }
}

/// LU с выбором ведущего элемента по столбцу (n × n по строкам): одно разложение — много решений, в том числе
/// с транспонированной матрицей.
struct LUDecomposition {
    let n: Int
    private var lu: [Double]
    private var perm: [Int]

    /// nil — матрица вырождена или не конечна.
    init?(_ matrix: [Double], n: Int) {
        self.n = n
        lu = matrix
        perm = Array(0..<n)
        for c in 0..<n {
            var p = c, best = abs(lu[c * n + c])
            for r in (c + 1)..<n where abs(lu[r * n + c]) > best {
                best = abs(lu[r * n + c])
                p = r
            }
            guard best > 0, best.isFinite else { return nil }
            if p != c {
                for k in 0..<n { lu.swapAt(c * n + k, p * n + k) }
                perm.swapAt(c, p)
            }
            let pivot = lu[c * n + c]
            for r in (c + 1)..<n {
                let factor = lu[r * n + c] / pivot
                lu[r * n + c] = factor
                if factor != 0 { for k in (c + 1)..<n { lu[r * n + k] -= factor * lu[c * n + k] } }
            }
        }
    }

    /// A·x = b.
    func solve(_ b: [Double]) -> [Double] {
        var y = perm.map { b[$0] }
        for i in 0..<n { for k in 0..<i { y[i] -= lu[i * n + k] * y[k] } }
        for i in stride(from: n - 1, through: 0, by: -1) {
            for k in (i + 1)..<n { y[i] -= lu[i * n + k] * y[k] }
            y[i] /= lu[i * n + i]
        }
        return y
    }

    /// Aᵀ·x = b (PA = LU → Aᵀ = UᵀLᵀP).
    func solveTransposed(_ b: [Double]) -> [Double] {
        var v = b
        for i in 0..<n {
            for k in 0..<i { v[i] -= lu[k * n + i] * v[k] }
            v[i] /= lu[i * n + i]
        }
        for i in stride(from: n - 1, through: 0, by: -1) {
            for k in (i + 1)..<n { v[i] -= lu[k * n + i] * v[k] }
        }
        var x = [Double](repeating: 0, count: n)
        for i in 0..<n { x[perm[i]] = v[i] }
        return x
    }
}

// MARK: - EI и поиск x^EI (§4.4.6)

extension LineModel {
    /// Найденный x^EI.
    public struct Search: Sendable, Equatable {
        public let x: [Double]
        public let ei: Double
        /// Сколько раз считался EI (журнал; в Example A на шаге 12 — 2228).
        public let evaluations: Int
    }

    /// EI по разности с x⁺ (§4.4.6, п. 1).
    public func expectedImprovement(at u: [Double], over plus: [Double]) -> Double {
        var context = EIContext(self, plus: plus)
        return context.ei(u)
    }

    // MARK: - Поиск x^EI (§4.4.6, п. 2)

    /// Холтон: основания 2, 3, 5, 7, 11; точка index — радикальные обратные целого index (index ≥ 1).
    public static func halton(_ index: Int) -> [Double] {
        [2, 3, 5, 7, 11].map { base in
            var k = index, scale = 1.0, r = 0.0
            while k > 0 {
                scale /= Double(base)
                r += scale * Double(k % base)
                k /= base
            }
            return r
        }
    }

    /// 1024 точки Холтона (21…1044) и 64 у x⁺ (Холтон 2001…2064, x⁺ + 0,2·(H − 0,5), обрезка по кубу) → 5 лучших →
    /// поиск по образцу: ±шаг по каждой оси (10 проб), лучшая проба — если EI вырос, иначе шаг пополам;
    /// старт 0,05, конец при шаге < 0,005 или после 25 итераций. Одинаковые данные — одинаковый x^EI.
    public func argmaxEI(plus: [Double]) -> Search {
        var context = EIContext(self, plus: plus)
        var candidates: [(x: [Double], ei: Double)] = []
        let first = EQConstants.lineHaltonSkip + 1
        for index in first..<(first + EQConstants.lineHalton) {
            let x = Self.halton(index)
            candidates.append((x, context.ei(x)))
        }
        for index in EQConstants.lineLocalStart..<(EQConstants.lineLocalStart + EQConstants.lineLocal) {
            let h = Self.halton(index)
            let x = (0..<LineCube.dimensions).map {
                min(1, max(0, plus[$0] + EQConstants.lineLocalSpread * (h[$0] - 0.5)))
            }
            candidates.append((x, context.ei(x)))
        }
        let order = candidates.indices.sorted {
            candidates[$0].ei > candidates[$1].ei || (candidates[$0].ei == candidates[$1].ei && $0 < $1)
        }
        var best: (x: [Double], ei: Double)?
        for start in order.prefix(EQConstants.lineEIStarts) {
            var x = candidates[start].x, value = candidates[start].ei, step = EQConstants.lineEIStep
            for _ in 0..<EQConstants.lineEIIterations {
                guard step >= EQConstants.lineEIMinStep else { break }
                var probe: (x: [Double], ei: Double)?
                for axis in 0..<LineCube.dimensions {
                    for sign in [-1.0, 1.0] {
                        var y = x
                        y[axis] = min(1, max(0, y[axis] + sign * step))
                        let e = context.ei(y)
                        if probe == nil || e > probe!.ei { probe = (y, e) }
                    }
                }
                if let probe, probe.ei > value {
                    x = probe.x
                    value = probe.ei
                } else {
                    step /= 2
                }
            }
            if best == nil || value > best!.ei { best = (x, value) }
        }
        return Search(x: best!.x, ei: best!.ei, evaluations: context.evaluations)
    }

    /// Всё, что EI считает один раз на x⁺, и рабочие буферы.
    private struct EIContext {
        let model: LineModel
        let muPlus: Double
        let plus: [Double]
        let aKPlus: [Double]
        let varPlus: Double
        var ku: [Double]
        var evaluations = 0

        init(_ model: LineModel, plus: [Double]) {
            self.model = model
            self.plus = plus
            muPlus = model.mean(plus)
            let kPlus = model.points.map { LineModel.kernel(plus, $0) }
            aKPlus = LineModel.apply(model.predictive, kPlus, n: model.n)
            var v = LineModel.kernel(plus, plus)
            for i in 0..<model.n { v -= kPlus[i] * aKPlus[i] }
            varPlus = v
            ku = [Double](repeating: 0, count: model.n)
        }

        /// Δμ·Φ(Δμ/σ_d) + σ_d·φ(Δμ/σ_d), σ_d² = σ²(u) + σ²(x⁺) − 2·cov(u, x⁺).
        mutating func ei(_ u: [Double]) -> Double {
            evaluations += 1
            let n = model.n
            var mu = LineModel.priorMean(u)
            for i in 0..<n {
                ku[i] = LineModel.kernel(u, model.points[i])
                mu += ku[i] * model.gradient[i]
            }
            var quad = 0.0, cross = 0.0
            for i in 0..<n {
                var row = 0.0
                for j in 0..<n { row += model.predictive[i * n + j] * ku[j] }
                quad += ku[i] * row
                cross += ku[i] * aKPlus[i]
            }
            let variance = LineModel.kernel(u, u) - quad
            let covariance = LineModel.kernel(u, plus) - cross
            let sigma = max(variance + varPlus - 2 * covariance, 1e-12).squareRoot()
            let delta = mu - muPlus
            let z = delta / sigma
            return delta * Normal.cdf(z) + sigma * Normal.pdf(z)
        }
    }
}
