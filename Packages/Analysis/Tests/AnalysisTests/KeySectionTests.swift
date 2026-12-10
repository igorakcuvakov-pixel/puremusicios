import Foundation
import Testing
@testable import Analysis

/// Тональность по каденциям и секции по новизне (спека §7.1).
@Suite struct KeySectionTests {
    // MIDI: бас в 2–3 октаве + трезвучие в 4-й.
    static let cMajor = [[48, 60, 64, 67], [41, 65, 69, 72], [43, 67, 71, 74], [48, 60, 64, 67]]   // I–IV–V–I
    static let aMinor = [[45, 57, 60, 64], [38, 62, 65, 69], [40, 64, 68, 71], [45, 57, 60, 64]]   // i–iv–V–i

    @Test func cadenceInCMajor() throws {
        let a = try Signals.analyze(Signals.cadence(Self.cMajor, times: 4))
        #expect(a.key == MusicalKey(pitchClass: 0, mode: .major), "нашёл \(a.key?.name ?? "—")")
        #expect(a.keyConfidence > 0)
    }

    @Test func cadenceInAMinor() throws {
        let a = try Signals.analyze(Signals.cadence(Self.aMinor, times: 4))
        #expect(a.key == MusicalKey(pitchClass: 9, mode: .minor), "нашёл \(a.key?.name ?? "—")")
    }

    @Test func cadenceTransposedToDMajor() throws {
        let d = Self.cMajor.map { $0.map { $0 + 2 } }
        let a = try Signals.analyze(Signals.cadence(d, times: 4))
        #expect(a.key == MusicalKey(pitchClass: 2, mode: .major), "нашёл \(a.key?.name ?? "—")")
        #expect(a.key?.camelot.code == "10B")
    }

    /// A (16 тактов, до мажор) → B (16 тактов, фа-диез мажор и шум сверху) → A: границы на тактах 16 и 32.
    @Test func sectionsByNovelty() throws {
        let bar = 2.0   // 120 BPM, 4/4
        func block(_ chords: [[Int]], noise: Bool) -> [Float] {
            let rendered = chords.map { Signals.chord($0, seconds: bar, amplitude: 0.08) }
            var out: [Float] = []
            for i in 0..<16 { out += rendered[i % rendered.count] }
            if noise {
                let n = Signals.noise(seconds: Double(out.count) / Signals.rate, amplitude: 0.15, seed: 3)
                for i in out.indices { out[i] += n[i] }
            }
            return out
        }
        let fSharp = [[42, 66, 70, 73], [47, 71, 75, 78], [49, 73, 77, 80], [42, 66, 70, 73]]
        var music = block(Self.cMajor, noise: false) + block(fSharp, noise: true) + block(Self.cMajor, noise: false)
        let (clicks, _) = Signals.clicks(bpm: 120, seconds: Double(music.count) / Signals.rate + 0.5, firstBeat: 0)
        for i in music.indices { music[i] += clicks[i] }
        let a = try Signals.analyze(music)
        #expect(a.tempo.map { abs($0.bpm - 120) < 0.1 } == true)
        // Сильная доля — на громком клике (каждые 2 с); первый клик в самом начале файла может не попасть в сетку.
        let downbeat = try #require(a.grid?.downbeats.first)
        let offset = downbeat.truncatingRemainder(dividingBy: bar)
        #expect(min(offset, bar - offset) < 0.005, "сильная доля \(downbeat)")
        let starts = a.sectionStartBars
        #expect(starts.first == 0)
        #expect(starts.contains { abs($0 - 16) <= 1 }, "границы \(starts)")
        #expect(starts.contains { abs($0 - 32) <= 1 }, "границы \(starts)")
        #expect(starts.count <= 4, "лишние границы \(starts)")
        let sections = a.sections
        #expect(sections.count == starts.count)
        #expect(abs((sections.dropFirst().first?.startSeconds ?? 0) - 32) <= 2.05)
    }
}
