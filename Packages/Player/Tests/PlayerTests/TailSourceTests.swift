import AVFoundation
import Foundation
import Testing
@testable import Player

/// План 12: хвост уходящего офлайн — растянутый хвост держит доли на своих кадрах (щелчки), начало сшито с прямым
/// звуком без ступеньки, прямой хвост — кадр в кадр, а за концом файла — тишина.
@Suite(.serialized, .cleansTemp)
struct TailSourceTests {
    /// 16 щелчков (Hann 480 кадров, 2 кГц) каждые 24 000 кадров входа, с exit + 12 000. На выходе центр щелчка k —
    /// на (p_k + 240 − exit) / ρ: ищется максимум энергии окна 128 кадров в ±3000 кадров от ожидания.
    @Test(arguments: [32.0 / 31.0, 0.97, 1.06])
    func clicksLandOnTheirFrames(rate: Double) throws {
        let exit = 96_000
        let clicks = (0..<16).map { exit + 12_000 + 24_000 * $0 }
        let url = TempFiles.url("clicks", suffix: ".caf")
        try TransitionFixtures.writeCAF(url, frames: 648_000) { i in
            for p in clicks where i >= p && i < p + 480 {
                let k = Double(i - p)
                return Float(0.8 * (0.5 - 0.5 * cos(2 * .pi * k / 479)) * sin(2 * .pi * 2_000 * k / 48_000))
            }
            return 0
        }
        let tail = try TimePitchTail(file: try AVAudioFile(forReading: url), exit: Int64(exit), rate: rate)
        let out = TransitionFixtures.readTail(tail, frames: 400_000)
        let offsets = clicks.map { p -> Int in
            let expected = Int((Double(p + 240 - exit) / rate).rounded())
            var best = 0
            var bestEnergy: Float = -1
            for c in stride(from: expected - 3_000, to: expected + 3_000, by: 4) {
                var e: Float = 0
                for k in (c - 64)..<(c + 64) { e += out[k] * out[k] }
                if e > bestEnergy {
                    bestEnergy = e
                    best = c
                }
            }
            return best - expected
        }
        // Замер при подготовке плана: ±20 кадров. Допуск — 2 мс.
        #expect(offsets.allSatisfy { abs($0) <= 96 }, "сдвиги щелчков, кадры: \(offsets)")
    }

    /// Синус 440 Гц −6 dBFS, уход на нуле синуса (2 с = 880 периодов), ρ = 1,05: первый кадр ≈ 0, нигде шаг между
    /// соседними кадрами не больше 0,06 (у самого синуса — 0,029).
    @Test func spliceHasNoStep() throws {
        let url = TempFiles.url("sine", suffix: ".caf")
        try TransitionFixtures.writeCAF(url, frames: 240_000) { i in Float(0.5 * sin(2 * .pi * 440 * Double(i) / 48_000)) }
        let tail = try TimePitchTail(file: try AVAudioFile(forReading: url), exit: 96_000, rate: 1.05)
        let out = TransitionFixtures.readTail(tail, frames: 48_000)
        #expect(abs(out[0]) < 0.01)
        let steps = (1..<out.count).map { abs(out[$0] - out[$0 - 1]) }
        #expect(steps.max()! < 0.06)
        #expect(out.map(abs).max()! > 0.45)                       // хвост звучит, а не молчит
    }

    /// Прямой хвост — те же кадры с кадра ухода; за концом файла — тишина.
    @Test func directTailIsSampleExactThenSilent() throws {
        let url = TempFiles.url("ramp", suffix: ".caf")
        try TransitionFixtures.writeCAF(url, frames: 20_000) { Float($0) / 1e6 }
        let tail = DirectTail(file: try AVAudioFile(forReading: url), from: 1_000)
        let first = TransitionFixtures.readTail(tail, frames: 16_384)
        let second = TransitionFixtures.readTail(tail, frames: 16_384)
        #expect((0..<16_384).allSatisfy { first[$0] == Float(1_000 + $0) / 1e6 })
        #expect((0..<2_616).allSatisfy { second[$0] == Float(17_384 + $0) / 1e6 })
        #expect(second[2_616...].allSatisfy { $0 == 0 })
        let silent = TransitionFixtures.readTail(SilentTail(), frames: 100)
        #expect(silent.allSatisfy { $0 == 0 })
    }
}
