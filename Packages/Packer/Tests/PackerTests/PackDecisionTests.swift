import Testing
import Core
@testable import Packer

struct PackDecisionTests {
    @Test func losslessAlwaysEncodesAtNominal() {
        for step in QualityStep.allCases {
            #expect(PackDecision.decide(source: .flacCD, step: step) == .encode(nominalKbps: step.nominalKbps))
        }
    }

    @Test func youtube251() {
        #expect(PackDecision.decide(source: .yt251, step: .economy) == .encode(nominalKbps: 64))
        #expect(PackDecision.decide(source: .yt251, step: .compact) == .encode(nominalKbps: 96))   // Example B, шаг 1
        #expect(PackDecision.decide(source: .yt251, step: .transparent) == .remux)                 // Example A
        #expect(PackDecision.decide(source: .yt251, step: .max) == .remux)
    }

    @Test func boundaryIsInclusive() {
        // §5 Example B: 96 ≤ 0,8 × 120 = 96,0 → да; 96 ≤ 0,8 × 119 = 95,2 → нет.
        #expect(PackDecision.decide(source: .opusWebM(121), step: .compact) == .encode(nominalKbps: 96))
        #expect(PackDecision.decide(source: .opusWebM(120), step: .compact) == .encode(nominalKbps: 96))
        #expect(PackDecision.decide(source: .opusWebM(119), step: .compact) == .remux)
    }

    @Test func aacIsNeverInflated() {
        #expect(PackDecision.decide(source: .yt140, step: .max) == .passthrough)
        #expect(PackDecision.decide(source: .yt140, step: .transparent) == .passthrough)
        #expect(PackDecision.decide(source: .yt140, step: .compact) == .encode(nominalKbps: 96))
    }

    @Test func otherSources() {
        let mp3_320 = SourceInfo(codec: .mp3, container: .mp3, kbps: 320, lossless: false, sampleRate: 44_100)
        #expect(PackDecision.decide(source: mp3_320, step: .transparent) == .encode(nominalKbps: 128))

        let bandcamp128 = SourceInfo(codec: .mp3, container: .mp3, kbps: 128, lossless: false, sampleRate: 44_100)
        #expect(PackDecision.decide(source: bandcamp128, step: .transparent) == .passthrough)

        let oggOpus160 = SourceInfo(codec: .opus, container: .ogg, kbps: 160, lossless: false, sampleRate: 48_000)
        #expect(PackDecision.decide(source: oggOpus160, step: .max) == .remux)

        // Уже упакованный трек: вниз можно, вверх — нет.
        let packed = SourceInfo(codec: .opus, container: .caf, kbps: 128, lossless: false, sampleRate: 48_000)
        #expect(PackDecision.decide(source: packed, step: .transparent) == .passthrough)
        #expect(PackDecision.decide(source: packed, step: .compact) == .encode(nominalKbps: 96))
        #expect(PackDecision.decide(source: packed, step: .economy) == .encode(nominalKbps: 64))
    }

    @Test func storedKbpsAndMode() {
        // file_version.kbps: битрейт источника для remux/passthrough, номинал для encode (Example A: 137).
        #expect(PackPlan.remux.storedKbps(source: .yt251) == 137)
        #expect(PackPlan.passthrough.storedKbps(source: .yt140) == 129)
        #expect(PackPlan.encode(nominalKbps: 96).storedKbps(source: .yt251) == 96)
        #expect(PackPlan.remux.mode == .remux)
        #expect(PackPlan.passthrough.mode == .passthrough)
        #expect(PackPlan.encode(nominalKbps: 64).mode == .encode)
    }
}
