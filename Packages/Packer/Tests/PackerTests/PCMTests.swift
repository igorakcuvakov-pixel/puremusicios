import AVFoundation
import Testing
@testable import Packer

@Suite(.cleansTemp)
struct PCMTests {
    @Test func flacIsResampledTo48k() throws {
        var rates = Set<Double>()
        let result = try PCM48.forEachChunk(of: Fixture.url("flac-10s.flac")) { rates.insert($0.format.sampleRate) }
        #expect(result.channels == 2)
        #expect(rates == [48_000])
        #expect(abs(result.frames - 480_000) <= 480)
    }

    @Test func wavAt48kPassesThrough() throws {
        let result = try PCM48.forEachChunk(of: Fixture.url("ref-opus251-10s.wav")) { buffer in
            #expect(buffer.format.commonFormat == .pcmFormatFloat32)
            #expect(!buffer.format.isInterleaved)
        }
        #expect(result.channels == 2)
        #expect(abs(result.frames - 480_000) <= 960)
    }

    @Test func aacDecodes() throws {
        let result = try PCM48.forEachChunk(of: Fixture.url("aac-10s.m4a")) { _ in }
        #expect(abs(result.frames - 480_000) <= 2_112)
    }

    @Test func durations() throws {
        let flac = try AudioDuration.seconds(of: Fixture.url("flac-10s.flac"))
        let aac = try AudioDuration.seconds(of: Fixture.url("aac-10s.m4a"))
        #expect(abs(flac - 10) <= 0.010)
        #expect(abs(aac - 10) <= 0.050)
    }

    @Test func fileSize() throws {
        let dir = try makeTempDir()
        let url = dir.appendingPathComponent("x.bin")
        try Data(count: 1234).write(to: url)
        #expect(try FileSize.bytes(url) == 1234)
    }
}

@Suite(.cleansTemp)
struct DiagnosticSignalsTests {
    @Test func sinePeakMatchesDBFS() {
        var phase = 0.0
        let s = DiagnosticSignals.sine(frequency: 1_000, amplitudeDBFS: -6, frames: 4_800, phase: &phase)
        let peak = s.map { abs($0) }.max()!
        #expect(abs(Double(peak) - pow(10, -6.0 / 20)) < 1e-4)
    }

    @Test func sinePhaseCarriesOver() {
        var p1 = 0.0, p2 = 0.0
        let whole = DiagnosticSignals.sine(frequency: 440, amplitudeDBFS: 0, frames: 200, phase: &p1)
        let a = DiagnosticSignals.sine(frequency: 440, amplitudeDBFS: 0, frames: 100, phase: &p2)
        let b = DiagnosticSignals.sine(frequency: 440, amplitudeDBFS: 0, frames: 100, phase: &p2)
        #expect(zip(whole, a + b).allSatisfy { abs($0 - $1) < 1e-5 })
    }

    @Test func pinkNoiseIsDeterministicAndBounded() {
        let a = DiagnosticSignals.pinkNoise(frames: 48_000, seed: 7)
        let b = DiagnosticSignals.pinkNoise(frames: 48_000, seed: 7)
        let c = DiagnosticSignals.pinkNoise(frames: 48_000, seed: 8)
        #expect(a == b)
        #expect(a != c)
        #expect(a.allSatisfy { abs($0) <= 1 })
        #expect(a.map { abs($0) }.max()! > 0.05)
    }

    @Test func splitKeepsEverySample() {
        let s = DiagnosticSignals.sweep(seconds: 1)
        let (a, b) = DiagnosticSignals.split(s, at: 12_345)
        #expect(a.count == 12_345)
        #expect(a + b == s)
    }

    @Test func wavRoundTrip() throws {
        let dir = try makeTempDir()
        let url = dir.appendingPathComponent("rt.wav")
        let left = DiagnosticSignals.pinkNoise(frames: 48_000, seed: 1)
        let right = DiagnosticSignals.pinkNoise(frames: 48_000, seed: 2)
        try DiagnosticSignals.writeWAV(channels: [left, right], to: url)
        let seconds = try AudioDuration.seconds(of: url)
        #expect(abs(seconds - 1.0) < 1e-9)
        let back = try DiagnosticSignals.decodeAll(url)
        #expect(back.count == 2)
        #expect(back[0] == left)
        #expect(back[1] == right)
    }

    @Test func snr() {
        let ref = [DiagnosticSignals.pinkNoise(frames: 10_000, seed: 3)]
        #expect(DiagnosticSignals.snrDB(reference: ref, test: ref) == .infinity)
        let scaled = [ref[0].map { $0 * 0.9 }]   // ошибка 0,1 × сигнал → 20 дБ
        #expect(abs(DiagnosticSignals.snrDB(reference: ref, test: scaled) - 20) < 0.01)
    }
}
