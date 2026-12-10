import Foundation
import Testing
@testable import Separation

/// STFT/ISTFT против эталона torch (логика HTDemucs._spec/_ispec, nfft 64, hop 16 — `Fixtures/stft-demucs-64.json`,
/// записан `Tools/convert-htdemucs/reference.py`) и туда-обратно на размере модели.
struct STFTTests {
    struct Fixture: Decodable {
        let nfft: Int, hop: Int, length: Int
        let x: [Float]
        let spec_re: [Float], spec_im: [Float]
        let ispec_in_re: [Float], ispec_in_im: [Float]
        let ispec_out: [Float]
    }

    static func fixture() throws -> Fixture {
        let url = try #require(Bundle.module.url(forResource: "stft-demucs-64", withExtension: "json",
                                                 subdirectory: "Fixtures"))
        return try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
    }

    static func maxAbsDiff(_ a: [Float], _ b: [Float]) -> Float {
        zip(a, b).map { abs($0 - $1) }.max() ?? 0
    }

    @Test func forwardMatchesTorchSpec() throws {
        let f = try Self.fixture()
        let stft = DemucsSTFT(nfft: f.nfft, hop: f.hop, length: f.length)
        #expect(stft.bins == 32 && stft.frames == 19)
        var re = [Float](repeating: 0, count: stft.bins * stft.frames), im = re
        f.x.withUnsafeBufferPointer { x in stft.forward(x.baseAddress!, re: &re, im: &im) }
        #expect(Self.maxAbsDiff(re, f.spec_re) < 2e-6)
        #expect(Self.maxAbsDiff(im, f.spec_im) < 2e-6)
    }

    @Test func inverseMatchesTorchIspec() throws {
        let f = try Self.fixture()
        let stft = DemucsSTFT(nfft: f.nfft, hop: f.hop, length: f.length)
        var out = [Float](repeating: 0, count: f.length)
        f.ispec_in_re.withUnsafeBufferPointer { re in
            f.ispec_in_im.withUnsafeBufferPointer { im in
                stft.inverse(re: re.baseAddress!, im: im.baseAddress!, rowStride: stft.frames, out: &out)
            }
        }
        #expect(Self.maxAbsDiff(out, f.ispec_out) < 2e-6)
    }

    /// Туда-обратно — тождество внутри куска для сигнала без энергии у Найквиста. Как и в torch, не на краях:
    /// _spec отбрасывает бин Найквиста и по 2 крайних кадра, _ispec ставит на их место нули.
    @Test(arguments: [300, 301, 333, 1000])
    func roundTripSmall(length: Int) {
        let stft = DemucsSTFT(nfft: 64, hop: 16, length: length)
        let x = Self.bandLimited(length: length, maxCycle: 0.3, seed: UInt64(length))
        #expect(Self.interiorSNR(x, Self.roundTrip(stft, x), margin: 64) > 80)
    }

    /// Размер модели: 343 980 сэмплов, nfft 4096, hop 1024 → 2048 × 336; ISTFT(STFT(x)) = x.
    @Test func roundTripModelSize() {
        let stft = DemucsSTFT(nfft: 4096, hop: 1024, length: ChunkPlan.htdemucsSegment)
        #expect(stft.bins == 2048 && stft.frames == 336)
        let x = Self.bandLimited(length: ChunkPlan.htdemucsSegment, maxCycle: 0.4, seed: 42)
        #expect(Self.interiorSNR(x, Self.roundTrip(stft, x), margin: 4096) > 100)
    }

    /// Сумма 8 синусов со случайными частотами до `maxCycle`·fs и фазами.
    static func bandLimited(length: Int, maxCycle: Double, seed: UInt64) -> [Float] {
        var rng = SplitMix(seed: seed)
        let tones = (0..<8).map { _ in
            (0.005 + (maxCycle - 0.005) * Double(rng.nextFloat() * 0.5 + 0.5), Double.pi * Double(rng.nextFloat()))
        }
        return (0..<length).map { n in
            Float(tones.reduce(0) { $0 + 0.1 * sin(2 * Double.pi * $1.0 * Double(n) + $1.1) })
        }
    }

    static func interiorSNR(_ reference: [Float], _ test: [Float], margin: Int) -> Double {
        snr(Array(reference[margin..<(reference.count - margin)]), Array(test[margin..<(test.count - margin)]))
    }

    static func snr(_ reference: [Float], _ test: [Float]) -> Double {
        var signal = 0.0, error = 0.0
        for (r, t) in zip(reference, test) {
            signal += Double(r) * Double(r)
            error += (Double(r) - Double(t)) * (Double(r) - Double(t))
        }
        return error == 0 ? .infinity : 10 * log10(signal / error)
    }

    /// Синус на целом бине: вся энергия в одном бине, амплитуда — Σ окна/2/√N (normalized=True).
    @Test func sineLandsInItsBin() {
        let n = 4096, hop = 1024, length = 20 * hop
        let stft = DemucsSTFT(nfft: n, hop: hop, length: length)
        let bin = 100
        let x = (0..<length).map { Float(cos(2 * Double.pi * Double(bin) * Double($0) / Double(n))) }
        var re = [Float](repeating: 0, count: stft.bins * stft.frames), im = re
        x.withUnsafeBufferPointer { stft.forward($0.baseAddress!, re: &re, im: &im) }
        let t = 10
        let magnitude = { (k: Int) in hypot(re[k * stft.frames + t], im[k * stft.frames + t]) }
        // Σ периодического окна Ханна = N/2 → |X| = N/4 / √N = √N/4 = 16.
        #expect(abs(magnitude(bin) - 16) < 1e-3)
        #expect(magnitude(bin + 5) < 1e-3)
    }

    static func roundTrip(_ stft: DemucsSTFT, _ x: [Float]) -> [Float] {
        var re = [Float](repeating: 0, count: stft.bins * stft.frames), im = re
        x.withUnsafeBufferPointer { stft.forward($0.baseAddress!, re: &re, im: &im) }
        var y = [Float](repeating: 0, count: x.count)
        stft.inverse(re: re, im: im, rowStride: stft.frames, out: &y)
        return y
    }
}

/// Детерминированный генератор для тестов: равномерно в [−1, 1).
struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func nextFloat() -> Float { Float(next() >> 40) / Float(1 << 24) * 2 - 1 }
}
