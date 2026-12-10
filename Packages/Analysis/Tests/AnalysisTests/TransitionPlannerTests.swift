import Foundation
import Testing
@testable import Analysis

/// План 12: планировщик перехода на синтетической сетке — разобранный пример (124 → 128 BPM, 8A → 9A), предел
/// подгонки, октавы темпа, другой размер, ярусы ухода (секция → фраза без вокала → доля), тихая концовка, ворота.
@Suite struct TransitionPlannerTests {
    static let am = MusicalKey(pitchClass: 9, mode: .minor)
    static let em = MusicalKey(pitchClass: 4, mode: .minor)

    /// Синтетический анализ: доли от firstBeat через 60/bpm (до seconds), сильная — каждая meter-я с первой;
    /// энергия кадров 20 мс — energy(t) dBFS; вокал 200 на долях из vocal, 0 на остальных (nil — вокал не известен).
    static func analysis(bpm: Double, seconds: Double, firstBeat: Double, key: MusicalKey?, meter: Int = 4,
                         sections: [Int] = [0], vocal: Range<Int>? = nil,
                         energy: (Double) -> Double = { _ in -12 }) -> TrackAnalysis {
        let period = 60 / bpm
        let count = Int(((seconds - firstBeat) / period).rounded(.down)) + 1
        let beats = (0..<count).map { firstBeat + Double($0) * period }.filter { $0 < seconds }
        let frames = Int((seconds / TrackAnalysis.energyFrameSeconds).rounded())
        var bytes: [UInt8] = []
        bytes.reserveCapacity(frames * 4)
        for f in 0..<frames {
            let b = TrackAnalysis.energyByte(energy(Double(f) * TrackAnalysis.energyFrameSeconds))
            bytes += [b, b, b, b]
        }
        return TrackAnalysis(durationSeconds: seconds, tempo: .init(bpm: bpm, confidence: 0.9), meter: meter,
                             downbeatPhase: 0, downbeatConfidence: 0.8, key: key, keyConfidence: 0.3, beats: beats,
                             energy: bytes, sectionStartBars: sections,
                             vocalActivity: vocal.map { v in beats.indices.map { v.contains($0) ? 200 : 0 } })
    }

    /// Уходящий примера: 124 BPM, 210 с, первая доля 0,25 с, Am = 8A, секции с тактов 0, 16, 48, 80, 96.
    static func outgoing(sections: [Int] = [0, 16, 48, 80, 96], vocal: Range<Int>? = nil,
                         energy: (Double) -> Double = { _ in -12 }) -> TrackAnalysis {
        analysis(bpm: 124, seconds: 210, firstBeat: 0.25, key: am, sections: sections, vocal: vocal, energy: energy)
    }

    /// Входящий: 200 с, Em = 9A.
    static func incoming(bpm: Double = 128, firstBeat: Double = 0.10, meter: Int = 4) -> TrackAnalysis {
        analysis(bpm: bpm, seconds: 200, firstBeat: firstBeat, key: em, meter: meter)
    }

    static func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-9 }

    /// Разобранный пример плана: уход — такт 96 (начало последней секции), вход — такт 0 входящего, 8 тактов
    /// = 15 000 мс, хвост ускорен на 3,23 %.
    @Test func workedExample() throws {
        let out = Self.outgoing()
        #expect(out.beats.count == 434)
        #expect(out.grid?.downbeats.count == 109)
        let plan = try #require(TransitionPlanner.plan(from: out, to: Self.incoming()))
        #expect(plan.kind == .beatMatched)
        #expect(plan.exitBar == 96)
        #expect(Self.near(plan.exitSeconds, 186.0564516129))
        #expect(plan.entryBar == 0)
        #expect(Self.near(plan.entrySeconds, 0.10))
        #expect(plan.fadeBars == 8)
        #expect(Self.near(plan.overlapSeconds, 15.0))
        #expect(Self.near(plan.outgoingRate, 1.0322580645))
        #expect(Self.near(plan.nudgePercent, 3.2258064516))
    }

    /// За пределом подгонки — честный кроссфейд 2 с от той же сильной доли, без растяжения.
    @Test func tempoBeyondTheCapIsAPlainCrossfade() throws {
        let fast = try #require(TransitionPlanner.plan(from: Self.outgoing(), to: Self.incoming(bpm: 140)))
        #expect(fast.kind == .plainCrossfade)
        #expect(fast.exitBar == 96 && Self.near(fast.exitSeconds, 186.0564516129))
        #expect(Self.near(fast.entrySeconds, 0.10) && fast.fadeBars == 0)
        #expect(fast.overlapSeconds == 2 && fast.outgoingRate == 1)
        let capped = try #require(TransitionPlanner.plan(from: Self.outgoing(), to: Self.incoming(), nudgeCap: 0.03))
        #expect(capped.kind == .plainCrossfade && capped.outgoingRate == 1)
    }

    /// «Подгонка темпа: выкл» — сводятся только темпы в пределах 0,1 %, и хвост не растягивается.
    @Test func zeroCapMatchesOnlyNearlyEqualTempos() throws {
        let near = try #require(TransitionPlanner.plan(from: Self.outgoing(), to: Self.incoming(bpm: 124.1),
                                                       nudgeCap: 0))
        #expect(near.kind == .beatMatched && near.fadeBars == 8)
        #expect(near.outgoingRate == 1)
        #expect(Self.near(near.overlapSeconds, 15.4713940371))
        let far = try #require(TransitionPlanner.plan(from: Self.outgoing(), to: Self.incoming(), nudgeCap: 0))
        #expect(far.kind == .plainCrossfade)
    }

    /// Вдвое медленнее (64) и вдвое быстрее (250): такты считаются в своей октаве.
    @Test func halfAndDoubleTimeUseTheirOctave() throws {
        let half = try #require(TransitionPlanner.plan(from: Self.outgoing(), to: Self.incoming(bpm: 64)))
        #expect(half.kind == .beatMatched)
        #expect(half.fadeBars == 4)                     // 8 тактов по 3,75 с — 30 с, длиннее 20
        #expect(half.exitBar == 96 && Self.near(half.overlapSeconds, 15.0))
        #expect(Self.near(half.outgoingRate, 1.0322580645))
        let double = try #require(TransitionPlanner.plan(from: Self.outgoing(), to: Self.incoming(bpm: 250)))
        #expect(double.kind == .beatMatched && double.fadeBars == 8 && double.exitBar == 96)
        #expect(Self.near(double.overlapSeconds, 7.68))
        #expect(Self.near(double.outgoingRate, 1.0080645161))
    }

    /// Размер другой (3/4 после 4/4) — сильные доли не совпадут: простой кроссфейд.
    @Test func otherMeterIsAPlainCrossfade() throws {
        let plan = try #require(TransitionPlanner.plan(from: Self.outgoing(), to: Self.incoming(meter: 3)))
        #expect(plan.kind == .plainCrossfade && plan.exitBar == 96 && plan.overlapSeconds == 2)
    }

    /// Секции в концовке нет — самая поздняя граница фразы (8 тактов от такта 50); на ней поют — следующая раньше.
    @Test func phraseBoundaryWithoutVocals() throws {
        let plain = try #require(TransitionPlanner.plan(from: Self.outgoing(sections: [0, 16, 50]),
                                                        to: Self.incoming()))
        #expect(plain.exitBar == 98 && Self.near(plain.exitSeconds, 189.9274193548))
        let sung = try #require(TransitionPlanner.plan(from: Self.outgoing(sections: [0, 16, 50], vocal: 380..<400),
                                                       to: Self.incoming()))
        #expect(sung.exitBar == 90 && Self.near(sung.exitSeconds, 174.4435483871))
    }

    /// На всех границах фраз поют — самая поздняя сильная доля без вокала.
    @Test func anyQuietDownbeatWhenEveryPhraseIsSung() throws {
        let plan = try #require(TransitionPlanner.plan(from: Self.outgoing(sections: [0], vocal: 310..<390),
                                                       to: Self.incoming()))
        #expect(plan.exitBar == 100 && Self.near(plan.exitSeconds, 193.7983870968))
    }

    /// Концовка тихая (с 150 с −60 dBFS): накладывать не на что — обычный стык.
    @Test func quietOutroMeansNoTransition() {
        #expect(TransitionPlanner.plan(from: Self.outgoing(energy: { $0 < 150 ? -12 : -60 }),
                                       to: Self.incoming()) == nil)
    }

    /// Ворота: темп или сильная доля неуверенные, темпа нет, вступление входящего длиннее 4 с — nil.
    @Test func uncertainOrMissingGridMeansNoTransition() {
        var tempo = Self.outgoing()
        tempo.tempo = .init(bpm: 124, confidence: 0.2)
        #expect(TransitionPlanner.plan(from: tempo, to: Self.incoming()) == nil)
        var downbeat = Self.outgoing()
        downbeat.downbeatConfidence = 0.1
        #expect(TransitionPlanner.plan(from: downbeat, to: Self.incoming()) == nil)
        var none = Self.outgoing()
        none.tempo = nil
        #expect(TransitionPlanner.plan(from: none, to: Self.incoming()) == nil)
        #expect(TransitionPlanner.plan(from: Self.outgoing(), to: Self.incoming(firstBeat: 4.5)) == nil)
    }
}
