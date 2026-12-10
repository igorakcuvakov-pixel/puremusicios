import Foundation

extension TrackAnalysis {
    /// Анализ с заранее известной сеткой (рендер миксапа, спека §3.5): темп и доли — из проекта, уверенность 1,
    /// анализатор `project`. Признаки по долям (сила, хрома) и по тактам (атаки) берутся у ближайшей доли
    /// и ближайшего такта своего DSP; энергия и тональность — как посчитал DSP. Секции — заданные границы (с).
    public func withKnownGrid(bpm: Double, meter: Int = 4, firstBeatSeconds: Double = 0,
                              sectionStartSeconds: [Double] = []) -> TrackAnalysis {
        guard bpm > 0, meter > 0 else { return self }
        let period = 60 / bpm
        var grid: [Double] = []
        var k = 0
        while true {
            let t = firstBeatSeconds + Double(k) * period
            guard t < durationSeconds else { break }
            if t >= 0 { grid.append(t) }
            k += 1
        }

        var strength = [UInt8](repeating: 0, count: grid.count)
        var chroma = [UInt8](repeating: 0, count: 12 * grid.count)
        if !beats.isEmpty {
            for (i, t) in grid.enumerated() {
                let j = Self.nearestIndex(in: beats, to: t)
                if j < beatStrength.count { strength[i] = beatStrength[j] }
                if 12 * j + 12 <= beatChroma.count {
                    for p in 0..<12 { chroma[12 * i + p] = beatChroma[12 * j + p] }
                }
            }
        }

        let bars = grid.isEmpty ? 0 : (grid.count + meter - 1) / meter
        var onsets = [UInt8](repeating: 0, count: 16 * bars)
        let oldDownbeats = rawDownbeats
        let oldBars = min(oldDownbeats.count, barOnsets.count / 16)
        if oldBars > 0 {
            let starts = Array(oldDownbeats.prefix(oldBars))
            for m in 0..<bars {
                let j = Self.nearestIndex(in: starts, to: grid[m * meter])
                for b in 0..<16 { onsets[16 * m + b] = barOnsets[16 * j + b] }
            }
        }

        var sectionBars = sectionStartSeconds
            .map { Int((($0 - firstBeatSeconds) / (period * Double(meter))).rounded()) }
            .filter { $0 >= 0 && $0 < max(bars, 1) }
        sectionBars.append(0)
        sectionBars = Array(Set(sectionBars)).sorted()

        var result = self
        result.analyzer = Self.projectAnalyzer
        result.tempo = grid.count >= 2 ? Tempo(bpm: bpm, confidence: 1) : nil
        result.meter = meter
        result.downbeatPhase = 0
        result.downbeatConfidence = 1
        result.beats = grid
        result.beatStrength = strength
        result.beatChroma = chroma
        result.barOnsets = onsets
        result.sectionStartBars = sectionBars
        result.vocalActivity = nil
        result.userTempoFix = nil
        result.userDownbeatShift = 0
        return result
    }

    static func nearestIndex(in sorted: [Double], to t: Double) -> Int {
        var lo = 0, hi = sorted.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if sorted[mid] < t { lo = mid + 1 } else { hi = mid }
        }
        if lo > 0, abs(sorted[lo - 1] - t) <= abs(sorted[lo] - t) { return lo - 1 }
        return lo
    }
}
