import Testing
@testable import Core

struct QualityLadderTests {
    @Test func defaultStepIsTransparent() {
        #expect(QualityStep.default == .transparent)
        #expect(QualityStep.default.nominalKbps == 128)
    }

    @Test func rawValuesAreStable() {
        // Эти строки попадают в базу и настройки — менять нельзя.
        #expect(QualityStep.allCases.map(\.rawValue) == ["economy", "compact", "transparent", "max"])
    }

    @Test func ladderMatchesSpec() {
        #expect(QualityStep.allCases.map(\.nominalKbps) == [64, 96, 128, 160])
        #expect(QualityStep.economy.probeGrid == [48, 56, 64, 80, 96])
        #expect(QualityStep.compact.probeGrid == [64, 80, 96, 112, 128])
        #expect(QualityStep.transparent.probeGrid == [96, 112, 128, 144, 160])
        #expect(QualityStep.max.probeGrid == [128, 144, 160, 192])
        #expect(QualityStep.allCases.map(\.titleRU) == ["Эконом", "Компакт", "Прозрачно", "Максимум"])
    }

    @Test(arguments: QualityStep.allCases)
    func nominalSitsInsideAscendingProbeGrid(step: QualityStep) {
        #expect(step.probeGrid.contains(step.nominalKbps))
        #expect(step.probeGrid == step.probeGrid.sorted())
    }

    @Test func constants() {
        #expect(QualityLadder.reencodeRatio == 0.8)
        #expect(QualityLadder.reencodeNumerator == 4)
        #expect(QualityLadder.reencodeDenominator == 5)
        #expect(QualityLadder.loudnessTargetLUFS == -14.0)
        #expect(QualityLadder.opusSampleRate == 48_000)
        #expect(QualityLadder.minFreeBytes == 1_000_000_000)
        #expect(QualityLadder.stagingCapBytes == 2_000_000_000)
        #expect(QualityLadder.stagingTTL == 72 * 3600)
        #expect(QualityLadder.verifyToleranceSeconds == 0.050)
    }

    @Test func payloadBytesMatchesSpecExamples() {
        #expect(QualityLadder.payloadBytes(kbps: 128, seconds: 240) == 3_840_000)  // §4.2
        #expect(QualityLadder.payloadBytes(kbps: 64, seconds: 225) == 1_800_000)   // §7.1
        #expect(QualityLadder.payloadBytes(kbps: 137, seconds: 225) == 3_853_125)  // Example B
        #expect(QualityLadder.payloadBytes(kbps: 80, seconds: 360) == 3_600_000)   // Example C
    }
}
