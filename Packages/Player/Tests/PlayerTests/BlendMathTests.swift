import Foundation
import Testing
@testable import Player

/// План 12: кадры перехода, равномощные кривые, громкость уходящего и запас по пику — числа разобранного примера
/// (124 → 128 BPM, уход — такт 96, вход — такт 0, 8 тактов, громкость −7/−6 дБ, пики −0,5/−1 dBFS).
@Suite struct BlendMathTests {
    static let example = Crossfade(exitSeconds: 0.25 + 384 * 60 / 124, entrySeconds: 0.10,
                                   overlapSeconds: 32 * 60 / 128, outgoingRate: (32 * 60 / 124) / (32 * 60 / 128))

    @Test func workedExampleFrames() {
        #expect(BlendMath.layout(Self.example, sampleRate: 48_000)
            == BlendLayout(exitFrame: 8_930_710, entryFrame: 4_800, overlapFrames: 720_000, tailFrames: 743_226))
    }

    @Test func equalPowerCurves() {
        let first = BlendMath.gains(at: 0, length: 4)
        #expect(abs(first.incoming - 0.195090322) < 1e-9 && abs(first.outgoing - 0.980785280) < 1e-9)
        let middle = BlendMath.gains(at: 0, length: 1)
        #expect(abs(middle.incoming - 0.707106781) < 1e-9 && abs(middle.outgoing - 0.707106781) < 1e-9)
        let power = (0..<720).map { j -> Double in
            let g = BlendMath.gains(at: Int64(j) * 1_000, length: 720_000)
            return g.incoming * g.incoming + g.outgoing * g.outgoing
        }
        #expect(power.allSatisfy { abs($0 - 1) < 1e-12 })
    }

    @Test func levelsOfTheWorkedExample() {
        #expect(abs(BlendMath.relativeGain(outgoingDB: -7, incomingDB: -6) - 0.891250938) < 1e-9)
        #expect(abs(BlendMath.relativeGain(outgoingDB: 2, incomingDB: -6) - 1.995262315) < 1e-9)
        let a = BlendMath.linearPeak(peakDB: -0.5, gainDB: -7)
        let b = BlendMath.linearPeak(peakDB: -1, gainDB: -6)
        #expect(abs(a - 0.421696503) < 1e-9 && abs(b - 0.446683592) < 1e-9)
        #expect(abs(BlendMath.linearPeak(peakDB: nil, gainDB: -6) - 0.501187234) < 1e-9)
        // Худшая сумма √(A² + B²) = 0,614 < 0,989: запас не нужен ни на одном кадре.
        let guards = stride(from: Int64(0), to: 720_000, by: 997).map { j -> Double in
            let g = BlendMath.gains(at: j, length: 720_000)
            return BlendMath.guardGain(incoming: g.incoming, outgoing: g.outgoing, inPeak: b, outPeak: a)
        }
        #expect(guards.allSatisfy { $0 == 1 })
    }

    /// Два трека с пиком 0 dBFS: в середине наложения сумма 1,414 — h = 0,989 / 1,414.
    @Test func loudPeaksAreGuarded() {
        let middle = BlendMath.gains(at: 0, length: 1)
        let h = BlendMath.guardGain(incoming: middle.incoming, outgoing: middle.outgoing, inPeak: 1, outPeak: 1)
        #expect(abs(h - 0.699328607) < 1e-9)
    }

    /// Смесь по формуле, и продолжение с кадра 2 даёт те же кадры, что и целиком.
    @Test func mixFollowsTheFormula() {
        var whole: [Float] = [0.25, 0.25, 0.25, 0.25]
        var tail: [Float] = [0.5, 0.5, 0.5, 0.5]
        whole.withUnsafeMutableBufferPointer { w in
            tail.withUnsafeMutableBufferPointer { t in
                BlendMath.mix(w.baseAddress!, tail: t.baseAddress!, count: 4, from: 0, length: 4, relative: 0.8,
                              inPeak: 0.25, outPeak: 0.5)
            }
        }
        for k in 0..<4 {
            let t = (Double(k) + 0.5) / 4
            #expect(abs(Double(whole[k]) - (sin(.pi / 2 * t) * 0.25 + cos(.pi / 2 * t) * 0.8 * 0.5)) < 1e-6)
        }
        var part: [Float] = [0.25, 0.25]
        part.withUnsafeMutableBufferPointer { p in
            tail.withUnsafeMutableBufferPointer { t in
                BlendMath.mix(p.baseAddress!, tail: t.baseAddress!, count: 2, from: 2, length: 4, relative: 0.8,
                              inPeak: 0.25, outPeak: 0.5)
            }
        }
        #expect(part == Array(whole[2...]))
    }
}
