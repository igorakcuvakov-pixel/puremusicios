import AVFoundation
import Foundation
import Core
import Library

/// Фикстуры движка сохранённых треков (план 10b): тон в CAF (LPCM float32) прямо в Music временной библиотеки.
enum EngineFixtures {
    /// Синус 440 Гц −12 dBFS (amplitude 0,25; 0 — тишина), seconds секунд.
    static func writeTone(_ url: URL, seconds: Double, rate: Double = 48_000, channels: AVAudioChannelCount = 2,
                          amplitude: Float = 0.25) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels)!
        let frames = AVAudioFrameCount(seconds * rate)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        for c in 0..<Int(channels) {
            let p = buffer.floatChannelData![c]
            for i in 0..<Int(frames) { p[i] = amplitude * Float(sin(2 * Double.pi * 440 * Double(i) / rate)) }
        }
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate,
                                       AVNumberOfChannelsKey: channels, AVLinearPCMBitDepthKey: 32,
                                       AVLinearPCMIsFloatKey: true]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32,
                                   interleaved: false)
        try file.write(from: buffer)
    }

    /// Пик тона: 0,25 = −12,04 dBFS (запас по пику для эквалайзера, eqfix).
    static let peakDB = 20 * log10(0.25)

    /// Библиотека из треков (id, секунд, частота): файлы `Music/<id>.caf`, громкость трека −3 dB, пик — `peakDB`.
    /// amplitude 0 — тишина (тесты, где играет и AVQueuePlayer: у него громкость не убрать).
    static func makeLibrary(_ spec: [(String, Double, Double)], amplitude: Float = 0.25) throws
        -> (StoragePaths, [LibraryTrack]) {
        let root = TempFiles.url("engine")
        let paths = StoragePaths(root: root)
        try paths.createDirectories()
        var tracks: [LibraryTrack] = []
        for (id, seconds, rate) in spec {
            try writeTone(paths.musicDir.appending(path: "\(id).caf"), seconds: seconds, rate: rate,
                          amplitude: amplitude)
            tracks.append(LibraryTrack(id: id, title: "Трек \(id)", artistName: "Артист", albumTitle: nil,
                                       durationMs: Int(seconds * 1_000), gainDB: -3, createdAt: "2026-12-06T10:00:00Z",
                                       provider: .youtube, providerID: id, fileRelativePath: "Music/\(id).caf",
                                       codec: .pcm, kbps: 1_536, sizeBytes: 1, coverSHA256: nil, coverTintHex: nil,
                                       peakDB: peakDB))
        }
        return (paths, tracks)
    }
}
