import Foundation
import Testing
@testable import Analysis

/// Сетка из проекта (рендер миксапа): доли и такты — известные, признаки — у ближайших долей DSP.
struct KnownGridTests {
    @Test func knownGridReplacesBeatsAndKeepsFeaturesNearby() throws {
        let dsp = TrackAnalysis(durationSeconds: 10, tempo: .init(bpm: 119, confidence: 0.4), downbeatPhase: 1,
                                downbeatConfidence: 0.1, key: MusicalKey(pitchClass: 9, mode: .minor), keyConfidence: 0.2,
                                beats: stride(from: 0.01, to: 10, by: 60 / 119.0).map { $0 },
                                beatStrength: (0..<20).map { UInt8($0 * 10) },
                                beatChroma: (0..<(12 * 20)).map { UInt8($0 % 256) },
                                barOnsets: [UInt8](repeating: 7, count: 16 * 5),
                                energy: [UInt8](repeating: 200, count: 4 * 500), sectionStartBars: [0, 2])
        let grid = dsp.withKnownGrid(bpm: 120, meter: 4, sectionStartSeconds: [0, 4.1, 99])
        #expect(grid.analyzer == TrackAnalysis.projectAnalyzer)
        #expect(grid.tempo == .init(bpm: 120, confidence: 1))
        #expect(grid.beats.count == 20 && grid.beats[3] == 1.5)
        #expect(grid.downbeatPhase == 0 && grid.downbeatConfidence == 1)
        #expect(grid.beatStrength.count == 20 && grid.beatChroma.count == 240 && grid.barOnsets.count == 16 * 5)
        #expect(grid.beatStrength[0] == 0 && grid.beatStrength[2] == 20)
        #expect(grid.sectionStartBars == [0, 2])
        #expect(grid.key == dsp.key && grid.energy == dsp.energy)
        #expect(grid.grid?.downbeats == [0, 2, 4, 6, 8])
        // BLOB с новой сеткой читается обратно
        let decoded = try TrackAnalysis(analyzer: grid.analyzer, analyzerVersion: 1, tempoBPM: 120, tempoConfidence: 1,
                                        downbeatConfidence: 1, keyPitchClass: 9, keyMode: "minor", keyConfidence: 0.2,
                                        userTempoFix: nil, userDownbeatShift: 0, features: grid.encodedFeatures())
        #expect(decoded.beats == grid.beats && decoded.sectionStartBars == [0, 2])
    }
}
