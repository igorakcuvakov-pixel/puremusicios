@testable import Equalizer
import Foundation
import Testing

/// Сессия подбора поиском по линии: отрезки, остановка, шаги, итог (спека 2026-12-07, §4.4.4–§4.4.7, §7.1).
struct LineSessionTests {
    /// D1: x⁺ (0,95; 0,5; 0,5; 0,5; 0,5), x^EI (1; 0,5; 0,5; 0,3; 0,5) → e1 обрезан краем баса, = x^EI; длина 0,2319.
    @Test func segmentClips() {
        var rng = SplitMix64(state: 1)
        let (from, to) = LineSession.segment(plus: [0.95, 0.5, 0.5, 0.5, 0.5], candidate: [1, 0.5, 0.5, 0.3, 0.5],
                                             using: &rng)
        for (x, e) in zip(from, [0.94375, 0.5, 0.5, 0.525, 0.5]) { #expect(abs(x - e) < 1e-12) }
        for (x, e) in zip(LineCube.db(to), [6.0, 0, 0, -1.2, 0]) { #expect(abs(x - e) < 1e-9) }
        let length = zip(from, to).map { ($1 - $0) * ($1 - $0) }.reduce(0, +).squareRoot()
        #expect(abs(length - 0.2319) < 1e-4)
    }

    /// D2: ‖Δ‖ 0,1 → после ×1,25 — 0,125 < 0,25 → растяжение: тепло −0,375 … +0,875 dB, x⁺ на t 0,3, x^EI на 0,7.
    @Test func segmentStretches() {
        var rng = SplitMix64(state: 1)
        let plus = [0.6, 0.5, 0.5, 0.5, 0.5], candidate = [0.6, 0.6, 0.5, 0.5, 0.5]
        let (from, to) = LineSession.segment(plus: plus, candidate: candidate, using: &rng)
        #expect(abs(LineCube.db(from)[1] - -0.375) < 1e-9 && abs(LineCube.db(to)[1] - 0.875) < 1e-9)
        let line = LineSession.Line(step: 6, axis: nil, from: from, to: to, reversed: false, start: 0.5, ei: 0.02,
                                    plus: plus, candidate: candidate)
        #expect(abs(line.t(of: plus) - 0.3) < 1e-9 && abs(line.t(of: candidate) - 0.7) < 1e-9)
        #expect(line.t(slider: 0.25) == 0.25)
    }

    /// x^EI ≈ x⁺: случайное направление длиной 0,25 через x⁺.
    @Test func segmentRandomWhenSame() {
        var rng = SplitMix64(state: 9)
        let plus = [0.5, 0.5, 0.5, 0.5, 0.5]
        let (from, to) = LineSession.segment(plus: plus, candidate: plus, using: &rng)
        let length = zip(from, to).map { ($1 - $0) * ($1 - $0) }.reduce(0, +).squareRoot()
        #expect(abs(length - 0.25) < 1e-12)
        for i in 0..<5 { #expect(abs((from[i] + to[i]) / 2 - plus[i]) < 1e-12) }
    }

    /// §4.4.7: k ≥ 12, EI_k < 0,015 и сдвиг x⁺ за 3 шага ≤ 0,5 dB → стоп; EI 0,016 → дальше; k = 15 → стоп.
    @Test func stopRule() {
        var history = Array(repeating: [2.0, -1, 0.5, -1, 0], count: 8)
        history += [[2.70, -1.18, 0.58, -1.16, 0.05], [2.70, -1.18, 0.58, -1.16, 0.05],
                    [2.69, -1.18, 0.57, -1.16, 0.05], [2.697, -1.180, 0.576, -1.163, 0.051]]
        #expect(LineSession.shouldStop(step: 12, ei: 0.0143, history: history))
        #expect(!LineSession.shouldStop(step: 12, ei: 0.016, history: history))
        #expect(!LineSession.shouldStop(step: 11, ei: 0.0143, history: Array(history.prefix(11))))
        var moved = history
        moved[9][0] = 2.0                                           // шаг 10: бас на 0,7 dB дальше
        #expect(!LineSession.shouldStop(step: 12, ei: 0.0143, history: moved))
        #expect(LineSession.shouldStop(step: 15, ei: 0.2, history: history + history.prefix(3)))
        #expect(!LineSession.shouldStop(step: 12, ei: nil, history: history))
    }

    /// Шаг 1 Example A: ось «бас», x_c = бас +2,75 ≻ {e0, e1, x⁺} → n 4, m 3, x⁺ = x_c (§4.4.4).
    @Test func axisStepEncoding() throws {
        var session = LineSession()
        var rng = FixedRandom()
        let line = session.nextLine(using: &rng)
        #expect(line.step == 1 && line.axis == 0 && line.ei == nil && line.candidate == nil)
        #expect(LineCube.db(line.from) == [-4, 0, 0, 0, 0] && LineCube.db(line.to) == [6, 0, 0, 0, 0])
        #expect(EQConstants.lineStartRange.contains(line.start))
        try session.answer(t: 0.675, excerpts: [0, 2], seconds: 31.5)
        #expect(session.points.count == 4 && session.comparisons.count == 3)
        #expect(session.comparisons.allSatisfy { $0.a == 0 && !$0.tie })
        for (x, e) in zip(LineCube.db(session.plus), [2.75, 0, 0, 0, 0]) { #expect(abs(x - e) < 1e-12) }
        #expect(session.answers == [.init(line: line, chosen: 0.675, excerpts: [0, 2], seconds: 31.5)])
        #expect(session.stepsDone == 1 && !session.isFinished && session.current == nil)
        let next = session.nextLine(using: &rng)
        #expect(next.axis == 3 && next.from[0] == session.plus[0])     // шаг 2 — «верх», бас из x⁺
    }

    /// «Разницы не слышу» на оси: x⁺ ~ e0, x⁺ ~ e1; x⁺ остаётся нейтралью.
    @Test func axisTie() throws {
        var session = LineSession()
        var rng = FixedRandom()
        _ = session.nextLine(using: &rng)
        try session.answer(t: nil)
        #expect(session.points.count == 3 && session.comparisons.count == 2)
        #expect(session.comparisons.allSatisfy { $0.tie })
        #expect(session.plus == LineCube.neutral)
        #expect(session.answers[0].chosen == nil)
    }

    /// Ответ ближе 0,05 по t к концу — сравнение с ним пропускается (шаг 10 Example A).
    @Test func nearAnswerSkipsComparison() throws {
        var session = LineSession()
        var rng = FixedRandom()
        _ = session.nextLine(using: &rng)
        try session.answer(t: 0.02)
        #expect(session.points.count == 4 && session.comparisons.count == 2)       // e0 пропущен
    }

    /// Без текущей линии ответ ничего не меняет.
    @Test func answerWithoutLineIsIgnored() throws {
        var session = LineSession()
        try session.answer(t: 0.5)
        #expect(session.stepsDone == 0 && session.points.isEmpty)
    }
}

/// Постоянный ГСЧ: направление и s₀ на модель не влияют (ответ задаётся по t).
struct FixedRandom: RandomNumberGenerator {
    mutating func next() -> UInt64 { 0x1234_5678_9ABC_DEF0 }
}
