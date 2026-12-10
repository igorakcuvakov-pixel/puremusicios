import AVFoundation
import Testing
@testable import Packer

/// Стерео-WAV из розового шума: два независимых канала, кодеру есть что тратить.
private func pinkWAV(seconds: Int, in dir: URL) throws -> URL {
    let url = dir.appendingPathComponent("pink-\(seconds)s.wav")
    let frames = seconds * 48_000
    try DiagnosticSignals.writeWAV(channels: [DiagnosticSignals.pinkNoise(frames: frames, seed: 7),
                                              DiagnosticSignals.pinkNoise(frames: frames, seed: 8)], to: url)
    return url
}

@Suite(.cleansTemp)
struct OpusEncoderTests {
    /// Шлюз S1 (Mac): битрейт в пределах ±10 % на всех ступенях.
    @Test(arguments: [64, 96, 128, 160])
    func s1BitrateWithinTenPercent(kbps: Int) throws {
        let dir = try makeTempDir()
        let result = try OpusEncoder.encode(source: try pinkWAV(seconds: 20, in: dir),
                                            to: dir.appendingPathComponent("s1-\(kbps).caf"), kbps: kbps)
        print("S1 mac: \(kbps) kbps → \(String(format: "%.1f", result.kbps)) kbps, \(result.sizeBytes) B, \(result.durationSeconds) s")
        #expect(abs(result.kbps - Double(kbps)) / Double(kbps) <= 0.10)
        #expect(abs(result.durationSeconds - 20) <= 0.050)
    }

    /// §7.1: OpusEncoder(64) на 225 с PCM → 1 800 000 Б ± 10 %.
    @Test func specSize64At225Seconds() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let result = try OpusEncoder.encode(source: try pinkWAV(seconds: 225, in: dir),
                                            to: dir.appendingPathComponent("spec64.caf"), kbps: 64)
        print("S1 mac §7.1: 64 kbps × 225 s → \(result.sizeBytes) B")
        #expect(result.sizeBytes >= 1_620_000 && result.sizeBytes <= 1_980_000)
    }

    @Test func observerSees48kPCM() throws {
        let dir = try makeTempDir()
        var frames = 0
        var rates = Set<Double>()
        let result = try OpusEncoder.encode(source: try Fixture.url("flac-10s.flac"),
                                            to: dir.appendingPathComponent("obs.caf"), kbps: 96) { buffer in
            frames += Int(buffer.frameLength)
            rates.insert(buffer.format.sampleRate)
        }
        #expect(rates == [48_000])
        #expect(abs(frames - 480_000) <= 480)
        #expect(abs(result.durationSeconds - 10) <= 0.050)
    }

    /// Моно-источник: канал не удваивается, битрейт держится.
    @Test func monoSourceEncodes() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let wav = dir.appendingPathComponent("mono.wav")
        try DiagnosticSignals.writeWAV(channels: [DiagnosticSignals.pinkNoise(frames: 20 * 48_000, seed: 7)], to: wav)
        let out = dir.appendingPathComponent("mono.caf")
        let result = try OpusEncoder.encode(source: wav, to: out, kbps: 64)
        print("mono: 64 kbps → \(String(format: "%.1f", result.kbps)) kbps")
        #expect(abs(result.kbps - 64) / 64 <= 0.10)
        #expect(abs(result.durationSeconds - 20) <= 0.050)
        let file = try AVAudioFile(forReading: out)
        #expect(file.fileFormat.channelCount == 1)
    }
}
