import Foundation
import Testing
@testable import Analysis

/// План 12: порядок переходов — счёт тональности по Камелоту, темпа и энергии точными числами, жадная цепочка в окне,
/// элементы без признаков на месте, признаки из анализа.
@Suite struct HarmonicOrderTests {
    /// Тональности по коду Камелота (проверка кода — заодно таблица колеса).
    static let keys: [String: MusicalKey] = [
        "8A": MusicalKey(pitchClass: 9, mode: .minor), "9A": MusicalKey(pitchClass: 4, mode: .minor),
        "7A": MusicalKey(pitchClass: 2, mode: .minor), "12A": MusicalKey(pitchClass: 1, mode: .minor),
        "1A": MusicalKey(pitchClass: 8, mode: .minor), "10A": MusicalKey(pitchClass: 11, mode: .minor),
        "8B": MusicalKey(pitchClass: 0, mode: .major), "9B": MusicalKey(pitchClass: 7, mode: .major),
        "7B": MusicalKey(pitchClass: 5, mode: .major), "10B": MusicalKey(pitchClass: 2, mode: .major),
        "3B": MusicalKey(pitchClass: 1, mode: .major),
    ]

    static func traits(_ code: String?, _ bpm: Double, meter: Int = 4, intro: Double? = -12,
                       outro: Double? = -12) -> TransitionTraits {
        TransitionTraits(bpm: bpm, meter: meter, key: code.map { keys[$0]! }, introDB: intro, outroDB: outro)
    }

    static func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-6 }

    @Test func camelotCodesOfTheTable() {
        for (code, key) in Self.keys { #expect(key.camelot.code == code) }
    }

    @Test func keyScores() {
        let k = { (a: String, b: String) in HarmonicOrder.keyScore(Self.keys[a], Self.keys[b]) }
        #expect(k("8A", "8A") == 1)
        #expect(k("8A", "9A") == 0.9 && k("8A", "7A") == 0.9 && k("12A", "1A") == 0.9)
        #expect(k("8A", "8B") == 0.8)
        #expect(k("8A", "9B") == 0.5 && k("8A", "7B") == 0.5)
        #expect(k("8A", "10A") == 0.4)
        #expect(k("8A", "12A") == 0 && k("8A", "10B") == 0 && k("8A", "3B") == 0)
        #expect(HarmonicOrder.keyScore(nil, Self.keys["8A"]) == 0.5)
    }

    @Test func tempoAndEnergyScores() {
        let a = Self.traits("8A", 124)
        #expect(Self.near(HarmonicOrder.tempoScore(a, Self.traits("9A", 128)), 0.462366))
        #expect(Self.near(HarmonicOrder.tempoScore(a, Self.traits("9A", 250)), 0.865591))   // вдвое быстрее
        #expect(HarmonicOrder.tempoScore(a, Self.traits("9A", 140)) == 0)
        #expect(HarmonicOrder.tempoScore(a, Self.traits("9A", 124, meter: 3)) == 0)
        #expect(Self.near(HarmonicOrder.energyScore(outro: -10, intro: -11), 0.916667))
        #expect(HarmonicOrder.energyScore(outro: -10, intro: -24) == 0)
        #expect(HarmonicOrder.energyScore(outro: nil, intro: -11) == 0.5)
    }

    /// Пример плана: 8A 124 (концовка −10) → 9A 128 (вступление −11) = 0,45 + 0,138710 + 0,183333.
    @Test func workedExampleScore() {
        let score = HarmonicOrder.score(from: Self.traits("8A", 124, outro: -10), to: Self.traits("9A", 128, intro: -11))
        #expect(abs(score - 0.7720430108) < 1e-9)
        #expect(HarmonicOrder.score(from: nil, to: Self.traits("9A", 128)) == 0.5)
    }

    /// После 8A 124: сначала 8A 124, потом 9A 128, потом 10A 124; трек без признаков (p3) на своём месте,
    /// 3B 140 — последним.
    @Test func greedyChainKeepsUnknownsInPlace() {
        let items: [(String, TransitionTraits?)] = [
            ("p0", Self.traits("3B", 140)), ("p1", Self.traits("9A", 128, intro: -11)), ("p2", Self.traits("8A", 124)),
            ("p3", nil), ("p4", Self.traits("10A", 124)),
        ]
        let order = HarmonicOrder.arrange(items, after: Self.traits("8A", 124, outro: -10)) { $0.1 }
        #expect(order.map(\.0) == ["p2", "p1", "p4", "p3", "p0"])
    }

    /// Окно ограничивает, насколько далеко можно забрать трек вперёд.
    @Test func windowLimitsHowFarATrackMoves() {
        let items: [(String, TransitionTraits?)] = [
            ("q0", Self.traits("3B", 140)), ("q1", Self.traits("3B", 140)), ("q2", Self.traits("8A", 124)),
        ]
        let after = Self.traits("8A", 124)
        #expect(HarmonicOrder.arrange(items, after: after, window: 2) { $0.1 }.map(\.0) == ["q0", "q1", "q2"])
        #expect(HarmonicOrder.arrange(items, after: after) { $0.1 }.map(\.0) == ["q2", "q0", "q1"])
    }

    /// Признаки из анализа: вступление −20 dBFS, дальше −12; громкость трека −3 дБ.
    @Test func traitsFromAnalysis() throws {
        let analysis = TransitionPlannerTests.analysis(bpm: 120, seconds: 100, firstBeat: 0.5, key: Self.keys["8A"],
                                                       energy: { $0 < 20 ? -20 : -12 })
        let traits = try #require(TransitionTraits(analysis, gainDB: -3))
        #expect(traits.bpm == 120 && traits.meter == 4 && traits.key?.camelot.code == "8A")
        #expect(Self.near(traits.introDB ?? 0, -23) && Self.near(traits.outroDB ?? 0, -15))
        var uncertainKey = analysis
        uncertainKey.keyConfidence = 0.01
        #expect(TransitionTraits(uncertainKey, gainDB: 0)?.key == nil)
        var uncertainTempo = analysis
        uncertainTempo.tempo = .init(bpm: 120, confidence: 0.1)
        #expect(TransitionTraits(uncertainTempo, gainDB: 0) == nil)
    }
}
