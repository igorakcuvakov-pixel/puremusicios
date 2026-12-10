import AVFoundation
import Foundation
import Packer

/// Фикстуры §3.7: генерируются на лету, как в `LabRuns.gapless`.
public enum SpikeFixtures {
    public static let cutFrame = 144_123
    public static let totalFrames = 288_000

    public struct Pair: Sendable {
        public let a: URL
        public let b: URL
        public let framesA: Int
        public let framesB: Int
    }

    public static func workDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "eqtap-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Моно-сигнал → стерео WAV → CAF Opus 128.
    static func caf(_ samples: [Float], name: String, in dir: URL) throws -> URL {
        let wav = dir.appending(path: "\(name).wav")
        try DiagnosticSignals.writeWAV(channels: [samples, samples], to: wav)
        return try OpusEncoder.encode(source: wav, to: dir.appending(path: "\(name).caf"), kbps: 128).url
    }

    static func pair(_ signal: [Float], name: String, in dir: URL) throws -> Pair {
        let (a, b) = DiagnosticSignals.split(signal, at: cutFrame)
        return Pair(a: try caf(a, name: "\(name)-a", in: dir), b: try caf(b, name: "\(name)-b", in: dir),
                    framesA: a.count, framesB: b.count)
    }

    /// (a) свип 200→2000 Гц, 6 с, −6 dBFS, разрез на кадре 144 123.
    public static func sweepPair(in dir: URL) throws -> Pair {
        try pair(DiagnosticSignals.sweep(seconds: 6, amplitude: DiagnosticSignals.amplitude(dbfs: -6)),
                 name: "sweep", in: dir)
    }

    /// (b) синус 50 Гц, −6 dBFS, тот же разрез.
    public static func sinePair(in dir: URL) throws -> Pair {
        var phase = 0.0
        let sine = DiagnosticSignals.sine(frequency: 50, amplitudeDBFS: -6, frames: totalFrames, phase: &phase)
        return try pair(sine, name: "sine", in: dir)
    }

    /// (b′) 51 кусок по 48 011 кадров непрерывного синуса 50 Гц — 50 стыков для подсчёта чередований.
    public static func sineChain(in dir: URL, pieces: Int = 51) throws -> [URL] {
        var phase = 0.0
        var urls: [URL] = []
        for i in 0..<pieces {
            let piece = DiagnosticSignals.sine(frequency: 50, amplitudeDBFS: -6, frames: 48_011, phase: &phase)
            urls.append(try caf(piece, name: "chain-\(i)", in: dir))
        }
        return urls
    }

    /// (c) 200 файлов по 1 с — копии одного CAF.
    public static func copies(in dir: URL, count: Int = 200) throws -> [URL] {
        var phase = 0.0
        let one = try caf(DiagnosticSignals.sine(frequency: 440, amplitudeDBFS: -12, frames: 48_000, phase: &phase),
                          name: "one", in: dir)
        return try (0..<count).map { i in
            let url = dir.appending(path: "copy-\(i).caf")
            try FileManager.default.copyItem(at: one, to: url)
            return url
        }
    }

    /// Розовый шум нужной длины: S10.3 (20 с), S10.6 (60 с).
    public static func pink(seconds: Int, in dir: URL) throws -> URL {
        try caf(DiagnosticSignals.pinkNoise(frames: seconds * 48_000, seed: 3), name: "pink\(seconds)", in: dir)
    }

    /// (d) AAC 44,1 кГц, 2 канала, 10 с: из бандла приложения, иначе — из репозитория (macOS).
    public static var aacFixture: URL {
        if let url = Bundle.main.url(forResource: "aac-10s", withExtension: "m4a") { return url }
        return URL(filePath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Packages/Packer/Tests/PackerTests/Fixtures/aac-10s.m4a")
    }
}
