import CEQ
@testable import Equalizer
import Foundation
import Packer
import Testing

/// Громкость стенда (спека 2026-12-07, §4.6, §7.1): прогноз ΔL против замера BS.1770 после настоящей фильтрации.
struct LineLoudnessTests {
    /// Интегральная громкость BS.1770 на C (`eq_kweight_block`: 100 мс, блоки 400 мс, гейты −70 и −10): быстрее
    /// `LoudnessMeter` в debug; сверка с `Stimuli.measure` — `helperMatchesMeter`.
    static func lufs(_ channels: [[Float]]) -> Double {
        var state = eq_kstate()
        eq_kstate_reset(&state)
        let step = 4_800, frames = channels[0].count
        var steps: [Double] = []
        var pos = 0
        while pos + step <= frames {
            let sum = channels[0].withUnsafeBufferPointer { a in
                channels[1].withUnsafeBufferPointer { b in
                    var pointers: [UnsafePointer<Float>?] = [a.baseAddress! + pos, b.baseAddress! + pos]
                    return eq_kweight_block(&state, &pointers, 2, Int32(step))
                }
            }
            steps.append(sum / Double(step))
            pos += step
        }
        let blocks = (3..<steps.count).map { (steps[$0 - 3] + steps[$0 - 2] + steps[$0 - 1] + steps[$0]) / 4 }
        func loudness(_ z: Double) -> Double { -0.691 + 10 * log10(z) }
        let above = blocks.filter { $0 > 0 && loudness($0) > -70 }
        let gate = loudness(above.reduce(0, +) / Double(above.count)) - 10
        let gated = above.filter { loudness($0) > gate }
        return loudness(gated.reduce(0, +) / Double(gated.count))
    }

    /// Розовый шум 10 с (сид 7, 0,5) после встроенной коррекции AirPods Pro 2 — фикстура Example B.
    static func corrected() throws -> [[Float]] {
        let pink = StimuliTests.pink(seconds: 10, seed: 7, amplitude: 0.5)
        let correction = try AutoEQ.builtin("airpods-pro-2").filters.map(Section.init)
        return Stimuli.render([pink, pink], sections: correction)
    }

    /// Нестационарная фикстура (решение 7 плана 31): розовый шум 10 с (сид 11, 0,3); 2…4 с тише на 20 dB;
    /// 6…9 с — бас LSC 105 +12 dB.
    static func nonStationary() -> [[Float]] {
        var mono = StimuliTests.pink(seconds: 10, seed: 11, amplitude: 0.3)
        for i in 96_000..<192_000 { mono[i] *= 0.1 }
        let boosted = Stimuli.render([mono], sections: [Section(.lowShelf, 105, 12, q: 0.7)])[0]
        for i in 288_000..<432_000 { mono[i] = boosted[i] }
        return [mono, mono]
    }

    /// Худшая |прогноз − замер| по count точкам куба (SplitMix64(42), равномерно в диапазонах осей).
    static func worstError(_ excerpt: [[Float]], count: Int) -> Double {
        let power = LineLoudness.bandPower(excerpt)
        let base = lufs(excerpt)
        var rng = SplitMix64(state: 42)
        var worst = 0.0
        for _ in 0..<count {
            let db = EQConstants.lineAxes.map { Double.random(in: $0.range, using: &rng) }
            let sections = LineCube.sections(db)
            let measured = lufs(Stimuli.render(excerpt, sections: sections)) - base
            worst = max(worst, abs(LineLoudness.deltaL(power: power, sections: sections) - measured))
        }
        return worst
    }

    @Test func helperMatchesMeter() throws {
        let excerpt = try Self.corrected()
        #expect(abs(Self.lufs(excerpt) - Stimuli.measure(excerpt).lufs) < 0.02)
    }

    /// 48 точек куба: ошибка ≤ 0,03 dB; бас +6 — ΔL 0,75 ± 0,05; компенсация — минус прогноз по каждому отрывку.
    @Test func loudnessPrediction() throws {
        let excerpt = try Self.corrected()
        #expect(Self.worstError(excerpt, count: 48) <= 0.03)
        let power = LineLoudness.bandPower(excerpt)
        let bass = LineLoudness.deltaL(power: power, sections: LineCube.sections([6, 0, 0, 0, 0]))
        #expect(abs(bass - 0.75) <= 0.05)
        let g = LineLoudness.compensation(power: [power, power, power], gainsDB: [6, 0, 0, 0, 0])
        #expect(g.count == 3 && g.allSatisfy { abs($0 + bass) < 1e-12 })
        #expect(LineLoudness.compensation(power: [power], gainsDB: [0, 0, 0, 0, 0]) == [0])
    }

    /// Тихие 2 с и басовые 3 с: 60 точек, ошибка ≤ 0,1 dB.
    @Test func loudnessNonStationary() {
        #expect(Self.worstError(Self.nonStationary(), count: 60) <= 0.1)
    }
}
