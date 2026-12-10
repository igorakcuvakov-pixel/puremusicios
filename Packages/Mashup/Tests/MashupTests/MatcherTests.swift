import Analysis
import Foundation
import Library
import Testing
@testable import Mashup

/// «Что дальше»: тон по Камелоту, темп ±8 %, энергия, граница секции; причина одной строкой.
struct MatcherTests {
    let am = MusicalKey(pitchClass: 9, mode: .minor)    // 8A
    let c = MusicalKey(pitchClass: 0, mode: .major)     // 8B
    let em = MusicalKey(pitchClass: 4, mode: .minor)    // 9A
    let fsharp = MusicalKey(pitchClass: 6, mode: .major) // 2B

    @Test func keyScoreFollowsCamelot() {
        #expect(MashupMatcher.keyScore(am, am) == (1, 0))
        #expect(MashupMatcher.keyScore(c, am) == (0.85, 0))
        #expect(MashupMatcher.keyScore(em, am) == (0.85, 0))
        let far = MashupMatcher.keyScore(fsharp, c)       // 2B → 8B: тон ±6 — за пределом, совместимо за ±1?
        #expect(far.score < 0.85)
        #expect(abs(far.shift) <= 3)
        #expect(c.shifted(by: far.shift).isCompatible(with: c) == false
                || fsharp.shifted(by: far.shift).isCompatible(with: c))
        #expect(MashupMatcher.keyScore(nil, am) == (0.5, 0))
    }

    @Test func tempoScoreUsesOctavesAndTheEightPercentLimit() {
        #expect(MashupMatcher.tempoScore(rate: 1, sourceBPM: 124, projectBPM: 126) == 1)
        #expect(MashupMatcher.tempoScore(rate: 1, sourceBPM: 63, projectBPM: 126) == 1)
        #expect(MashupMatcher.tempoScore(rate: 1, sourceBPM: 100, projectBPM: 126) == 0)
        #expect(MashupMatcher.tempoScore(rate: 1, sourceBPM: nil, projectBPM: 126) == 0.3)
    }

    func analysis(bpm: Double, key: MusicalKey, seconds: Double, sectionBars: [Int], energy: UInt8 = 200) -> TrackAnalysis {
        let beats = stride(from: 0.0, to: seconds, by: 60 / bpm).map { $0 }
        return TrackAnalysis(durationSeconds: seconds, tempo: .init(bpm: bpm, confidence: 0.9),
                             downbeatConfidence: 0.5, key: key, keyConfidence: 0.2, beats: beats,
                             beatStrength: [UInt8](repeating: 100, count: beats.count),
                             energy: [UInt8](repeating: energy, count: 4 * Int(seconds / 0.02)),
                             sectionStartBars: sectionBars)
    }

    @Test func suggestionExplainsWhy() throws {
        let summary = AnalysisSummary(fileVersionID: "v2", trackID: "t2", title: "Вторая", artistName: "Б",
                                      durationMs: 120_000, tempoBPM: 124, tempoConfidence: 0.9, keyPitchClass: 9,
                                      keyMode: "minor", keyConfidence: 0.2, userTempoFix: nil)
        let candidate = analysis(bpm: 124, key: am, seconds: 120, sectionBars: [0, 16, 32])
        let context = MashupMatcher.Context(projectBPM: 126, key: am, tailEnergyDB: -10, endsOnSection: true,
                                            excludeTrackID: "t1")
        let s = try #require(MashupMatcher.suggestion(for: summary, analysis: candidate, context: context))
        #expect(s.reason == "тональность 8A→8A, 124→126 BPM, с такта 1")
        #expect(s.pitchSemitones == 0)
        #expect(!s.outsideLimits)
        #expect(abs(s.rate - 126.0 / 124) < 1e-12)
        #expect(s.score == 100)

        let far = analysis(bpm: 100, key: am, seconds: 120, sectionBars: [0, 16])
        let f = try #require(MashupMatcher.suggestion(for: summary, analysis: far, context: context))
        #expect(f.outsideLimits)
        #expect(f.score < s.score)
    }

    @Test func shortlistDropsTheSameTrackAndRanksByKeyAndTempo() {
        func summary(_ id: String, bpm: Double, pc: Int, mode: String) -> AnalysisSummary {
            AnalysisSummary(fileVersionID: "v\(id)", trackID: id, title: id, artistName: nil, durationMs: 1,
                            tempoBPM: bpm, tempoConfidence: 0.9, keyPitchClass: pc, keyMode: mode, keyConfidence: 0.2,
                            userTempoFix: nil)
        }
        let list = [summary("self", bpm: 126, pc: 9, mode: "minor"), summary("far", bpm: 90, pc: 6, mode: "major"),
                    summary("good", bpm: 125, pc: 9, mode: "minor"), summary("ok", bpm: 128, pc: 0, mode: "major")]
        let context = MashupMatcher.Context(projectBPM: 126, key: am, tailEnergyDB: nil, endsOnSection: false,
                                            excludeTrackID: "self")
        #expect(MashupMatcher.shortlist(list, context: context).map(\.trackID) == ["good", "ok", "far"])
    }

    @Test func transitionAdviceHasAReason() {
        let a = MashupClip(sourceTrackID: "a", sourceFileVersionID: "va", sourceTitle: "A", sourceArtist: nil,
                           inSeconds: 0, outSeconds: 30, atBeat: 0, sourceBPM: 128, rate: 1)
        var b = a
        b.sourceBPM = 92
        b.rate = 1
        let cut = MashupMatcher.adviseTransition(previous: a, previousAnalysis: nil, incoming: b, incomingAnalysis: nil,
                                                 projectBPM: 128)
        #expect(cut.kind == .cut && cut.beats == 0)
        b.sourceBPM = 128
        let plain = MashupMatcher.adviseTransition(previous: a, previousAnalysis: nil, incoming: b, incomingAnalysis: nil,
                                                   projectBPM: 128)
        #expect(plain == TransitionAdvice(kind: .crossfade, beats: 16, reason: "кроссфейд 4 такта с равной мощностью"))
    }
}
