@testable import Equalizer
import Foundation
import Testing

/// Проверка, запись и тексты итога (спека 2026-12-07, §3.4, §4.8, Example C, D6, D7).
struct LineValidationTests {
    static let exampleC = Taste(lineDB: [2.7, -1.2, 0.6, -1.2, 0.1])
    static let previous = Taste(bassDB: 3, trebleDB: 1)

    /// Example C: N = 3 (коррекция, P, повтор со сменой сторон); x̂ ≈ P: N = 2; x̂ ≈ нейтраль и P нейтраль: N = 0.
    @Test func validationPlan() {
        var rng = SplitMix64(state: 4)
        let three = LineSession.validationPlan(result: Self.exampleC, previous: Self.previous, using: &rng)
        #expect(three.map(\.rival) == [.neutral, .previous, .neutral])
        #expect(three.map(\.excerpt) == [0, 1, 2])
        #expect(three[2].newOnSide == 1 - three[0].newOnSide)
        let two = LineSession.validationPlan(result: Self.exampleC, previous: Self.exampleC, using: &rng)
        #expect(two.map(\.rival) == [.neutral, .neutral] && two.map(\.excerpt) == [0, 1])
        #expect(two[1].newOnSide == 1 - two[0].newOnSide)
        let d7 = Taste(lineDB: [0.2, 0, -0.1, 0.1, -0.2])
        #expect(LineSession.validationPlan(result: d7, previous: .neutral, using: &rng).isEmpty)
        let onlyPrevious = LineSession.validationPlan(result: d7, previous: Self.previous, using: &rng)
        #expect(onlyPrevious.map(\.rival) == [.previous, .previous])
    }

    /// Example C, строки 1–2: max|T_x̂| = 2,68 dB, max|T_x̂ − T_P| = 2,07 dB (на 6089 Hz).
    @Test func exampleCCurves() {
        let new = LineSession.curve(Self.exampleC), old = LineSession.curve(Self.previous)
        #expect(abs(new.map(abs).max()! - 2.68) < 0.01)
        let difference = zip(new, old).map { abs($0 - $1) }
        #expect(abs(difference.max()! - 2.07) < 0.01)
        #expect(abs(Curve.frequencies[difference.firstIndex(of: difference.max()!)!] - 6_089) < 1)
    }

    /// Запись: шаг по оси — "axis", dB, без ei; результат — схема five.
    @Test func recordFromSession() throws {
        var session = LineSession()
        var rng = FixedRandom()
        let line = session.nextLine(using: &rng)
        try session.answer(t: 0.675, excerpts: [0], seconds: 31.5)
        let trial = ValidationTrial(against: "neutral", excerpt: 0, newOnSide: 1, pickedNew: true)
        let record = session.record(at: Date(timeIntervalSince1970: 0), validation: [trial], applied: true)
        #expect(record.axes == "line5" && record.trials.isEmpty && record.applied == true)
        #expect(record.result == Taste(lineDB: [2.8, 0, 0, 0, 0]))       // 2,75 → 2,8 (от нуля)
        #expect(record.lineSteps == [LineStep(kind: "axis", from: [-4, 0, 0, 0, 0], to: [6, 0, 0, 0, 0],
                                              reversed: line.reversed, start: line.start, chosen: 0.675, excerpts: [0],
                                              seconds: 31.5, ei: nil)])
        #expect(record.validation == [trial])
    }

    /// D6: у всех пяти осей заметка; бас — «прибавить», тепло — «убавить».
    @Test func edgeNotes() {
        let notes = LineSession.edgeNotes([5.8, -2.4, 2.3, -2.9, 2.9])
        #expect(notes.count == 5)
        #expect(notes[0] == "Бас у края диапазона (+6 дБ): больше в этом подборе не прибавить")
        #expect(notes[1] == "Тепло у края диапазона (−2,5 дБ): больше в этом подборе не убавить")
        #expect(LineSession.edgeNotes([2.7, -1.2, 0.6, -1.2, 0.1]).isEmpty)
    }

    @Test func texts() {
        #expect(LineSession.summary([2.7, -1.2, 0.6, -1.2, 0.1])
            == "Бас +2,7 дБ · Тепло −1,2 · Присутствие +0,6 · Верх −1,2 · Воздух +0,1")
        #expect(LineOutcome.passed(of: 3).message(profileName: "AirPods Pro 2")
            == "Новый вкус выбран в 3 из 3 слепых сравнений — поставлен в профиль «AirPods Pro 2».")
        #expect(LineOutcome.failed(score: 2, of: 3, lostToPrevious: true).message(profileName: "")
            == "Новый вкус выбран в 2 из 3 — проиграл прежнему подбору. Оставлен прежний.")
        #expect(LineOutcome.failed(score: 1, of: 2, lostToPrevious: false).message(profileName: "")
            == "Новый вкус выбран в 1 из 2 — разница не слышна стабильно. Оставлено как было.")
        #expect(LineOutcome.nothingNeeded.message(profileName: "")
            == "Добавки не нужны: лучше всего звучит коррекция как есть.")
    }
}
