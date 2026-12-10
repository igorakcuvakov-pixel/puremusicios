import Foundation
import Testing
@testable import Analysis

/// Клик-треки с известным темпом (спека §7.1): темп ±0,1 BPM, все доли на кликах, сильная доля — по акценту.
@Suite struct TempoBeatTests {
    /// Допуск доли, с: огибающая 100 Гц уточняется параболой, сдвиг атаки откалиброван (на кликах ±1,6 мс).
    static let beatTolerance = 0.005

    @Test(arguments: [75.0, 92.0, 100.0, 128.0, 140.0, 174.0])
    func clickTrackTempoBeatsAndDownbeat(bpm: Double) throws {
        let (samples, truth) = Signals.clicks(bpm: bpm, seconds: 40, firstBeat: 0.5)
        let a = try Signals.analyze(samples)
        let tempo = try #require(a.tempo)
        #expect(abs(tempo.bpm - bpm) <= 0.1, "темп \(tempo.bpm) против \(bpm)")
        #expect(tempo.confidence >= TrackAnalysis.lowTempoConfidence)
        #expect(!a.tempoIsUncertain)

        // F-мера 1,0: каждая найденная доля — на клике, каждый клик найден.
        let found = a.beats
        let hits = found.filter { t in truth.contains { abs($0 - t) <= Self.beatTolerance } }
        let recalled = truth.filter { t in found.contains { abs($0 - t) <= Self.beatTolerance } }
        #expect(hits.count == found.count, "лишние доли: \(found.count - hits.count)")
        #expect(recalled.count == truth.count, "пропущено долей: \(truth.count - recalled.count)")

        // Сильная доля — громкий клик (каждый 4-й от первого).
        let grid = try #require(a.grid)
        let first = try #require(grid.downbeats.first)
        let accented = stride(from: 0, to: truth.count, by: 4).map { truth[$0] }
        #expect(accented.contains { abs($0 - first) <= Self.beatTolerance }, "сильная доля \(first)")
        #expect(!a.downbeatIsUncertain)
    }

    @Test func silenceHasNoTempoAndNoKey() throws {
        let a = try Signals.analyze([Float](repeating: 0, count: 20 * 48_000))
        #expect(a.tempo == nil)
        #expect(a.beats.isEmpty)
        #expect(a.grid == nil)
        #expect(a.key == nil)
        #expect(abs(a.durationSeconds - 20) < 1e-9)
    }

    @Test func whiteNoiseHasNoTempo() throws {
        let a = try Signals.analyze(Signals.noise(seconds: 20))
        #expect(a.tempo == nil, "шум дал темп \(a.tempo?.bpm ?? 0)")
        #expect(a.grid == nil)
    }

    @Test func monoInputMatchesStereoDuplicate() throws {
        let (samples, _) = Signals.clicks(bpm: 120, seconds: 20)
        let mono = try Signals.analyze(samples, stereo: false)
        let stereo = try Signals.analyze(samples, stereo: true)
        #expect(mono.beats == stereo.beats)
        #expect(mono.tempo == stereo.tempo)
    }

    @Test func energyIsFiftyHertzInFourBands() throws {
        // 10 с: синус 1 кГц −6 dBFS — середина громкая, низ и верх тихие.
        var phase = 0.0
        let samples = (0..<480_000).map { i -> Float in
            defer { phase += 2 * .pi * 1_000 / 48_000 }
            _ = i
            return 0.5 * Float(sin(phase))
        }
        let a = try Signals.analyze(samples)
        #expect(a.energyFrameCount == 500)
        let total = a.energyDB(frame: 250, band: .total)
        let mid = a.energyDB(frame: 250, band: .mid)
        #expect(abs(total - (-9.03)) < 0.5, "RMS синуса 0,5 = −9,03 dBFS, а не \(total)")
        #expect(abs(mid - total) < 1)
        #expect(a.energyDB(frame: 250, band: .low) < total - 20)
        #expect(a.energyDB(frame: 250, band: .high) < total - 10)
    }
}
