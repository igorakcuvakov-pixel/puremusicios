import AVFoundation
import Foundation
import Testing
import Core
@testable import Packer

/// Наблюдатель PCM (спека миксапов §7.1): на каждом маршруте (remux, passthrough, encode) получает ровно столько
/// кадров 48 кГц float32, сколько видит замер громкости.
@Suite(.cleansTemp)
struct PCMObserverTests {
    final class Counter: PCMObserver {
        var frames = 0
        var calls = 0
        var rates: Set<Double> = []

        func feed(_ buffer: AVAudioPCMBuffer) {
            frames += Int(buffer.frameLength)
            calls += 1
            rates.insert(buffer.format.sampleRate)
        }
    }

    /// Сколько кадров видит LoudnessMeter: encode — PCM, поданный в кодер (источник), remux/passthrough — выход.
    func meterFrames(of url: URL) throws -> Int {
        var frames = 0
        try PCM48.forEachChunk(of: url) { frames += Int($0.frameLength) }
        return frames
    }

    @Test func remuxFeedsTheOutput() throws {
        let dir = try makeTempDir()
        let counter = Counter()
        let r = try Packer().pack(raw: Fixture.url("opus251-10s.webm"), source: .yt251, step: .transparent,
                                  outputBase: dir.appendingPathComponent("o1"), observer: counter)
        #expect(r.plan == .remux)
        #expect(counter.frames == (try meterFrames(of: r.url)))
        #expect(abs(Double(counter.frames) / 48_000 - 10) < 0.05)
        #expect(counter.rates == [48_000])
    }

    @Test func passthroughFeedsTheOutput() throws {
        let dir = try makeTempDir()
        let counter = Counter()
        let r = try Packer().pack(raw: Fixture.url("aac-10s.m4a"), source: .yt140, step: .transparent,
                                  outputBase: dir.appendingPathComponent("o2"), observer: counter)
        #expect(r.plan == .passthrough)
        #expect(counter.frames == (try meterFrames(of: r.url)))
        #expect(counter.rates == [48_000])
    }

    @Test func encodeFeedsTheEncoderInputOnce() throws {
        let dir = try makeTempDir()
        let counter = Counter()
        let raw = try Fixture.url("flac-10s.flac")
        let r = try Packer().pack(raw: raw, source: .flacCD, step: .compact,
                                  outputBase: dir.appendingPathComponent("o3"), observer: counter)
        #expect(r.plan == .encode(nominalKbps: 96))
        #expect(counter.frames == (try meterFrames(of: raw)))   // источник, не выход: второго прохода нет
        #expect(counter.rates == [48_000])
    }
}
