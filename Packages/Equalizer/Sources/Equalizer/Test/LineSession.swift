import Foundation

/// Сессия подбора поиском по линии (спека 2026-12-07, §4.4.4–§4.4.7): шаги 1–5 по осям, 6–15 — линии SLS,
/// кодирование ответа, правило остановки, итог. Чистая логика: без звука и времени; модель считает `LineModel`.
public struct LineSession: Sendable {
    /// Линия шага: полный ход ползунка — отрезок from → to в кубе u.
    public struct Line: Sendable, Equatable {
        public let step: Int
        /// Индекс оси в `EQConstants.lineAxes` у шагов 1–5; nil — линия SLS.
        public let axis: Int?
        public let from: [Double]
        public let to: [Double]
        /// Ползунок перевёрнут: t = 1 − s.
        public let reversed: Bool
        /// s₀ ∈ [0,2; 0,8].
        public let start: Double
        /// EI линии (до ответа); nil у шагов по осям.
        public let ei: Double?
        /// x⁺ на момент построения линии (u).
        public let plus: [Double]
        /// x^EI (u); nil у шагов по осям.
        public let candidate: [Double]?

        /// Точка на линии, u: t ∈ [0; 1] вдоль from → to.
        public func unit(at t: Double) -> [Double] { zip(from, to).map { $0 + t * ($1 - $0) } }
        /// То же в dB.
        public func db(at t: Double) -> [Double] { LineCube.db(unit(at: t)) }
        /// t по положению ползунка s ∈ [0; 1].
        public func t(slider s: Double) -> Double { reversed ? 1 - s : s }
        /// t ближайшей точки линии к u.
        public func t(of u: [Double]) -> Double {
            var num = 0.0, den = 0.0
            for i in 0..<from.count {
                let d = to[i] - from[i]
                num += (u[i] - from[i]) * d
                den += d * d
            }
            return den > 0 ? num / den : 0
        }
    }

    /// Ответ шага (для записи `LineStep`).
    public struct Answer: Sendable, Equatable {
        public let line: Line
        /// t_c; nil — «Разницы не слышу».
        public let chosen: Double?
        public let excerpts: [Int]
        public let seconds: Double
    }

    public init() {}

    public private(set) var points: [[Double]] = []
    public private(set) var comparisons: [LineModel.Comparison] = []
    public private(set) var model: LineModel?
    /// x⁺ (u); до первого ответа — нейтраль.
    public private(set) var plus: [Double] = LineCube.neutral
    /// x⁺ в dB после каждого шага.
    public private(set) var plusHistory: [[Double]] = []
    public private(set) var answers: [Answer] = []
    public private(set) var current: Line?
    public private(set) var isFinished = false

    /// Сколько шагов отвечено.
    public var stepsDone: Int { answers.count }

    /// Следующая линия (шаг stepsDone + 1). rng — направление ползунка, s₀ и (редко) случайное направление линии.
    public mutating func nextLine(using rng: inout some RandomNumberGenerator) -> Line {
        precondition(!isFinished)
        let step = stepsDone + 1
        let reversed = Bool.random(using: &rng)
        let start = Double.random(in: EQConstants.lineStartRange, using: &rng)
        let line: Line
        if step <= EQConstants.lineAxisOrder.count {
            let axis = EQConstants.lineAxisOrder[step - 1]
            var from = plus, to = plus
            from[axis] = 0
            to[axis] = 1
            line = Line(step: step, axis: axis, from: from, to: to, reversed: reversed, start: start, ei: nil,
                        plus: plus, candidate: nil)
        } else {
            let search = model!.argmaxEI(plus: plus)
            let (from, to) = Self.segment(plus: plus, candidate: search.x, using: &rng)
            line = Line(step: step, axis: nil, from: from, to: to, reversed: reversed, start: start, ei: search.ei,
                        plus: plus, candidate: search.x)
        }
        current = line
        return line
    }

    /// Ответ на текущую линию: t ∈ [0; 1] — «Здесь лучше всего», nil — «Разницы не слышу». Пересчитывает модель и x⁺.
    /// Модель не сошлась — повтор с jitter 1e−4, затем ошибка (состояние не меняется).
    public mutating func answer(t: Double?, excerpts: [Int] = [0], seconds: Double = 0) throws {
        guard let line = current, !isFinished else { return }
        var points = self.points
        var comparisons = self.comparisons
        func index(_ u: [Double]) -> Int {
            if let i = points.firstIndex(where: { zip($0, u).allSatisfy { abs($0 - $1) < 1e-12 } }) { return i }
            points.append(u)
            return points.count - 1
        }
        let skip = EQConstants.lineSkipT - 1e-9           // Δt ровно 0,05 — сравнение пишется (шаг 7 Example A)
        let tPlus = line.t(of: line.plus)
        if line.axis != nil {
            if let t {
                let c = index(line.unit(at: t))
                let e0 = index(line.from), e1 = index(line.to), p = index(line.plus)
                if abs(t - 0) >= skip { comparisons.append(.init(c, beats: e0)) }
                if abs(t - 1) >= skip { comparisons.append(.init(c, beats: e1)) }
                if abs(t - tPlus) >= skip { comparisons.append(.init(c, beats: p)) }
            } else {
                let e0 = index(line.from), e1 = index(line.to), p = index(line.plus)
                comparisons.append(.init(p, ties: e0))
                comparisons.append(.init(p, ties: e1))
            }
        } else {
            let candidate = line.candidate!
            let tCandidate = line.t(of: candidate)
            if let t {
                let c = index(line.unit(at: t))
                let p = index(line.plus), x = index(candidate)
                if abs(t - tPlus) >= skip { comparisons.append(.init(c, beats: p)) }
                if abs(t - tCandidate) >= skip { comparisons.append(.init(c, beats: x)) }
            } else {
                let p = index(line.plus), x = index(candidate)
                comparisons.append(.init(p, ties: x))
            }
        }
        let start = model?.f
        let fitted: LineModel
        do {
            fitted = try LineModel(points: points, comparisons: comparisons, start: start)
        } catch {
            fitted = try LineModel(points: points, comparisons: comparisons, start: start, jitter: 1e-4)
        }
        self.points = points
        self.comparisons = comparisons
        model = fitted
        plus = points[fitted.bestIndex]
        plusHistory.append(LineCube.db(plus))
        answers.append(Answer(line: line, chosen: t, excerpts: excerpts, seconds: seconds))
        current = nil
        isFinished = Self.shouldStop(step: stepsDone, ei: line.ei, history: plusHistory)
    }

    /// Остановка после шага k (§4.4.7): k = 15; или k ≥ 12, EI_k < 0,015 и x⁺ после шагов k−3…k−1 отличается от x⁺_k
    /// не больше чем на 0,5 dB по каждой оси.
    public static func shouldStop(step k: Int, ei: Double?, history: [[Double]]) -> Bool {
        if k >= EQConstants.lineMaxSteps { return true }
        guard k >= EQConstants.lineMinSteps, let ei, ei < EQConstants.lineStopEI,
              history.count >= k, k > EQConstants.lineStopWindow else { return false }
        let last = history[k - 1]
        return history[(k - 1 - EQConstants.lineStopWindow)..<(k - 1)].allSatisfy { previous in
            zip(previous, last).allSatisfy { abs($0 - $1) <= EQConstants.lineStopMoveDB }
        }
    }

    /// Отрезок SLS (§4.4.6, п. 3): c = (x⁺ + x^EI)/2, h = 1,25·(x^EI − x⁺)/2, короче 0,25 — растянуть до 0,25;
    /// x^EI ≈ x⁺ — случайное направление длиной 0,25 через x⁺; концы — параметрическая обрезка по кубу.
    public static func segment(plus: [Double], candidate: [Double],
                               using rng: inout some RandomNumberGenerator) -> (from: [Double], to: [Double]) {
        let dims = plus.count
        var center = zip(plus, candidate).map { ($0 + $1) / 2 }
        var half = zip(plus, candidate).map { EQConstants.lineEnlarge * ($1 - $0) / 2 }
        let distance = zip(plus, candidate).map { ($1 - $0) * ($1 - $0) }.reduce(0, +).squareRoot()
        if distance < 1e-6 {
            var direction = (0..<dims).map { _ in Double.random(in: -1...1, using: &rng) }
            let norm = max(direction.map { $0 * $0 }.reduce(0, +).squareRoot(), 1e-12)
            direction = direction.map { $0 / norm }
            center = plus
            half = direction.map { $0 * EQConstants.lineMinLength / 2 }
        } else {
            let length = 2 * half.map { $0 * $0 }.reduce(0, +).squareRoot()
            if length < EQConstants.lineMinLength {
                half = half.map { $0 * EQConstants.lineMinLength / length }
            }
        }
        let from = zip(center, half).map { $0 - $1 }, to = zip(center, half).map { $0 + $1 }
        var t0 = 0.0, t1 = 1.0
        for i in 0..<dims {
            let d = to[i] - from[i]
            guard abs(d) > 1e-15 else { continue }
            let a = (0 - from[i]) / d, b = (1 - from[i]) / d
            t0 = max(t0, min(a, b))
            t1 = min(t1, max(a, b))
        }
        let clip = { (t: Double) in (0..<dims).map { min(1, max(0, from[$0] + t * (to[$0] - from[$0]))) } }
        return (clip(t0), clip(t1))
    }

    /// Итог x̂ (§4.4.7): x⁺ в dB, округление до 0,1 (половина — от нуля).
    public var resultDB: [Double] {
        LineCube.db(plus).map { ($0 * 10).rounded(.toNearestOrAwayFromZero) / 10 }
    }
}
