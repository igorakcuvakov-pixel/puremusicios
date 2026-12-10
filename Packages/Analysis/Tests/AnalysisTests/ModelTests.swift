import Foundation
import Testing
@testable import Analysis

/// Камелот, правки сетки пользователем, кодек BLOB.
@Suite struct ModelTests {
    @Test func camelotCodes() {
        #expect(MusicalKey(pitchClass: 0, mode: .major).camelot.code == "8B")
        #expect(MusicalKey(pitchClass: 9, mode: .minor).camelot.code == "8A")
        #expect(MusicalKey(pitchClass: 7, mode: .major).camelot.code == "9B")
        #expect(MusicalKey(pitchClass: 4, mode: .minor).camelot.code == "9A")
        #expect(MusicalKey(pitchClass: 11, mode: .major).camelot.code == "1B")
        #expect(MusicalKey(pitchClass: 5, mode: .major).camelot.code == "7B")
        #expect(MusicalKey(pitchClass: 2, mode: .minor).camelot.code == "7A")
        #expect(MusicalKey(pitchClass: 6, mode: .major).name == "F♯")
        #expect(MusicalKey(pitchClass: 9, mode: .minor).name == "Am")
    }

    /// Параллельные (C и Am) совместимы; ±1 по колесу — тоже; для всех 144 пар до совместимой хватает |s| ≤ 2,
    /// точное совпадение номера в пределах ±3 — в 7 случаях из 12 (§3.7).
    @Test func camelotCompatibilityTable() {
        let c = MusicalKey(pitchClass: 0, mode: .major), am = MusicalKey(pitchClass: 9, mode: .minor)
        #expect(c.isCompatible(with: am))
        #expect(c.isCompatible(with: MusicalKey(pitchClass: 7, mode: .major)))
        #expect(c.isCompatible(with: MusicalKey(pitchClass: 5, mode: .major)))
        #expect(!c.isCompatible(with: MusicalKey(pitchClass: 2, mode: .major)))
        var exactWithinThree = 0
        for mode in [MusicalKey.Mode.major, .minor] {
            for pc in 0..<12 {
                let k = MusicalKey(pitchClass: pc, mode: mode)
                for other in 0..<12 {
                    let o = MusicalKey(pitchClass: other, mode: mode)
                    #expect(abs(k.smallestCompatibleShift(to: o)) <= 2)
                    #expect(k.shifted(by: k.exactMatchShift(to: o)).camelot.number == o.camelot.number)
                    if abs(k.exactMatchShift(to: o)) <= 3, pc == 0 { exactWithinThree += 1 }
                }
            }
        }
        #expect(exactWithinThree == 14)   // 7 из 12 для мажора и 7 из 12 для минора
    }

    static func sample() -> TrackAnalysis {
        let beats = (0..<40).map { 0.18 + Double($0) * 0.6 }
        return TrackAnalysis(durationSeconds: 24.5, tempo: .init(bpm: 100, confidence: 0.72), downbeatPhase: 1,
                             downbeatConfidence: 0.31, key: MusicalKey(pitchClass: 0, mode: .major), keyConfidence: 0.15,
                             beats: beats, beatStrength: (0..<40).map { UInt8($0 * 6) },
                             beatChroma: (0..<480).map { UInt8($0 % 256) }, barOnsets: (0..<160).map { UInt8($0) },
                             energy: (0..<(4 * 1_225)).map { UInt8($0 % 241) }, sectionStartBars: [0, 4, 8])
    }

    @Test func blobRoundTripIsBitExact() throws {
        var a = Self.sample()
        a.vocalActivity = (0..<40).map { UInt8(255 - $0) }
        a.userTempoFix = .half
        a.userDownbeatShift = -1
        let blob = a.encodedFeatures()
        #expect(blob.count == TrackAnalysis.encodedSize(beats: 40, bars: 10, energyFrames: 1_225, sections: 3, vocal: true))
        let b = try TrackAnalysis(analyzer: a.analyzer, analyzerVersion: a.analyzerVersion, tempoBPM: 100,
                                  tempoConfidence: 0.72, downbeatConfidence: 0.31, keyPitchClass: 0, keyMode: "major",
                                  keyConfidence: 0.15, userTempoFix: "half", userDownbeatShift: -1, features: blob)
        #expect(b == a)
        #expect(b.encodedFeatures() == blob)
    }

    /// Размер для 240 с на 100 BPM (400 долей, 100 тактов, 12 000 кадров энергии, 6 секций).
    @Test func blobSizeFor240Seconds() {
        #expect(TrackAnalysis.encodedSize(beats: 400, bars: 100, energyFrames: 12_000, sections: 6, vocal: false)
                == 40 + 3_200 + 400 + 4_800 + 1_600 + 48_000 + 24)
    }

    @Test func corruptBlobThrows() {
        #expect(throws: TrackAnalysis.CodecError.badMagic) {
            try TrackAnalysis(analyzer: "dsp-1", analyzerVersion: 1, tempoBPM: nil, tempoConfidence: nil,
                              downbeatConfidence: nil, keyPitchClass: nil, keyMode: nil, keyConfidence: nil,
                              userTempoFix: nil, userDownbeatShift: 0, features: Data("nope".utf8))
        }
        let truncated = Self.sample().encodedFeatures().prefix(100)
        #expect(throws: TrackAnalysis.CodecError.truncated) {
            try TrackAnalysis(analyzer: "dsp-1", analyzerVersion: 1, tempoBPM: 100, tempoConfidence: 1,
                              downbeatConfidence: nil, keyPitchClass: nil, keyMode: nil, keyConfidence: nil,
                              userTempoFix: nil, userDownbeatShift: 0, features: Data(truncated))
        }
    }

    @Test func userFixesReshapeTheGrid() throws {
        var a = Self.sample()
        let raw = try #require(a.grid)
        #expect(raw.bpm == 100)
        #expect(raw.downbeats.first == a.beats[1])
        a.userTempoFix = .double
        let doubled = try #require(a.grid)
        #expect(doubled.bpm == 200)
        #expect(abs(doubled.beats[1] - (a.beats[0] + 0.3)) < 1e-9)
        #expect(doubled.downbeats.first == a.beats[1])
        a.userTempoFix = .half
        let halved = try #require(a.grid)
        #expect(halved.bpm == 50)
        #expect(halved.beats.first == a.beats[1])
        a.userTempoFix = nil
        a.userDownbeatShift = 1
        #expect(a.grid?.downbeats.first == a.beats[2])
        a.userDownbeatShift = -2
        #expect(a.grid?.downbeats.first == a.beats[3])
    }

    @Test func nearestBeatSearch() throws {
        let g = try #require(Self.sample().grid)
        #expect(g.nearestBeat(to: 0.5) == 0.78)
        #expect(g.nearestBeat(to: -3) == 0.18)
        #expect(g.nearestDownbeat(to: 3.0) == g.downbeats[1])
    }
}
