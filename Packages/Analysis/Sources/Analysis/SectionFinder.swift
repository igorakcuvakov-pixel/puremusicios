import Foundation

/// Границы секций по новизне (Foote, 2000): признаки по тактам (хрома + энергия 4 полос) → матрица сходства тактов →
/// «шахматное» ядро вдоль диагонали → пики новизны. Граница всегда на сильной доле (начало такта).
enum SectionFinder {
    /// Полуширина ядра, такты.
    static let kernelBars = 8
    /// Секция не короче, такты.
    static let minSectionBars = 4

    /// Начала секций (номера тактов, первый — 0). `beatChroma` — 12 × beats, `energy` — 4 × кадров 20 мс.
    static func startBars(beats: [Double], downbeatPhase: Int, meter: Int, beatChroma: [UInt8],
                          energy: [UInt8]) -> [Int] {
        let features = barFeatures(beats: beats, downbeatPhase: downbeatPhase, meter: meter, beatChroma: beatChroma,
                                   energy: energy)
        let bars = features.count
        guard bars >= 2 * minSectionBars else { return bars > 0 ? [0] : [] }
        let novelty = noveltyCurve(features)
        return [0] + peaks(novelty)
    }

    /// Вектор такта: средняя хрома (единичной длины) и энергия полос (dB/60, центрированная по треку).
    static func barFeatures(beats: [Double], downbeatPhase: Int, meter: Int, beatChroma: [UInt8],
                            energy: [UInt8]) -> [[Double]] {
        guard meter > 0, beatChroma.count >= 12 * beats.count else { return [] }
        var starts: [Int] = []
        var i = downbeatPhase
        while i < beats.count {
            starts.append(i)
            i += meter
        }
        let frames = energy.count / 4
        var result: [[Double]] = []
        for start in starts {
            let end = min(start + meter, beats.count)
            var chroma = [Double](repeating: 0, count: 12)
            for b in start..<end {
                for p in 0..<12 { chroma[p] += Double(beatChroma[12 * b + p]) }
            }
            let norm = sqrt(chroma.reduce(0) { $0 + $1 * $1 })
            if norm > 0 { chroma = chroma.map { $0 / norm } }
            let t0 = beats[start]
            let t1 = start + meter < beats.count ? beats[start + meter]
                : beats[end - 1] + (end - 1 > start ? (beats[end - 1] - beats[start]) / Double(end - 1 - start) : 0.5)
            let f0 = max(0, Int(t0 / TrackAnalysis.energyFrameSeconds))
            let f1 = min(frames, max(f0 + 1, Int(t1 / TrackAnalysis.energyFrameSeconds)))
            var bands = [Double](repeating: 0, count: 4)
            if f1 > f0 {
                for f in f0..<f1 {
                    for band in 0..<4 { bands[band] += TrackAnalysis.decibels(energy[4 * f + band]) }
                }
                bands = bands.map { $0 / Double(f1 - f0) / 60 }
            }
            result.append(chroma + bands)
        }
        // Энергия центрируется по тракам: важна смена уровня, а не сам уровень.
        if !result.isEmpty {
            for d in 12..<16 {
                let mean = result.reduce(0) { $0 + $1[d] } / Double(result.count)
                for k in result.indices { result[k][d] = (result[k][d] - mean) * 2 }
            }
        }
        return result
    }

    static func similarity(_ a: [Double], _ b: [Double]) -> Double {
        var ab = 0.0, aa = 0.0, bb = 0.0
        for i in a.indices {
            ab += a[i] * b[i]
            aa += a[i] * a[i]
            bb += b[i] * b[i]
        }
        return aa > 0 && bb > 0 ? ab / sqrt(aa * bb) : 0
    }

    /// Новизна на границе перед тактом i (i = 0…bars−1).
    static func noveltyCurve(_ features: [[Double]]) -> [Double] {
        let n = features.count
        var sim = [[Double]](repeating: [Double](repeating: 0, count: n), count: n)
        for i in 0..<n {
            for j in i..<n {
                let s = similarity(features[i], features[j])
                sim[i][j] = s
                sim[j][i] = s
            }
        }
        let half = min(kernelBars, n / 2)
        let sigma = Double(half) / 2
        var novelty = [Double](repeating: 0, count: n)
        for i in 1..<n {
            var sum = 0.0, weight = 0.0
            for a in -half..<half {
                for b in -half..<half {
                    let x = i + a, y = i + b
                    guard x >= 0, x < n, y >= 0, y < n else { continue }
                    let sign: Double = (a < 0) == (b < 0) ? 1 : -1
                    let g = exp(-0.5 * (pow(Double(a) + 0.5, 2) + pow(Double(b) + 0.5, 2)) / (sigma * sigma))
                    sum += sign * g * sim[x][y]
                    weight += g
                }
            }
            // Блоки «до–до» и «после–после» входят с плюсом, перекрёстные — с минусом: внутри однородного куска
            // сумма ≈ 0, на границе (перекрёстные такты непохожи) — велика.
            novelty[i] = weight > 0 ? sum / weight : 0
        }
        return novelty
    }

    /// Пики новизны: локальный максимум в ±2 тактах, выше среднего + 0,5σ, секции не короче `minSectionBars`.
    static func peaks(_ novelty: [Double]) -> [Int] {
        let n = novelty.count
        let inner = Array(novelty[1..<n])
        let mean = inner.reduce(0, +) / Double(inner.count)
        let sd = sqrt(inner.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(inner.count))
        let threshold = mean + 0.5 * sd
        var candidates: [(bar: Int, value: Double)] = []
        for i in minSectionBars..<(n - minSectionBars + 1) where i < n {
            let lo = max(1, i - 2), hi = min(n - 1, i + 2)
            let isMax = (lo...hi).allSatisfy { novelty[$0] <= novelty[i] }
            if isMax, novelty[i] > threshold, novelty[i] > 0 { candidates.append((i, novelty[i])) }
        }
        // Сильные первыми; слабый пик ближе minSectionBars к уже взятому — отбрасывается.
        var chosen: [Int] = []
        for c in candidates.sorted(by: { $0.value > $1.value })
        where chosen.allSatisfy({ abs($0 - c.bar) >= minSectionBars }) {
            chosen.append(c.bar)
        }
        return chosen.sorted()
    }
}
