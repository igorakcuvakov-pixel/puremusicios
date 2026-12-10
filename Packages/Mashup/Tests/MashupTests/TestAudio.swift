import AVFoundation
import Core
import Foundation
import Library

/// Синтетический звук для тестов миксапов.
enum TestAudio {
    /// Щелчки (5 мс, 2 кГц) в моменты `clicks`, стерео float32, частота `rate`. Возвращает файл.
    @discardableResult
    static func writeClicks(to url: URL, seconds: Double, clicks: [Double], rate: Double = 48_000,
                            amplitude: Float = 0.8, tone: Double = 0) throws -> URL {
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
        let n = Int(seconds * rate)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n))!
        buffer.frameLength = AVAudioFrameCount(n)
        for c in 0..<2 {
            let data = buffer.floatChannelData![c]
            for i in 0..<n {
                data[i] = tone > 0 ? Float(0.1 * sin(2 * .pi * tone * Double(i) / rate)) : 0
            }
            for t in clicks {
                let start = Int(t * rate)
                for i in 0..<Int(0.005 * rate) where start + i < n {
                    data[start + i] = amplitude * Float(sin(2 * .pi * 2_000 * Double(i) / rate))
                }
            }
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32,
                                   interleaved: false)
        try file.write(from: buffer)
        file.close()
        return url
    }

    /// Клик-трек с акцентом на сильной доле (как у анализа), моно → стерео.
    static func clickTrack(bpm: Double, seconds: Double, firstBeat: Double = 0.25) -> [Double] {
        var beats: [Double] = []
        var t = firstBeat
        while t < seconds - 0.1 {
            beats.append(t)
            t += 60 / bpm
        }
        return beats
    }

    /// Весь файл: левый канал.
    static func readLeft(_ url: URL) throws -> (samples: [Float], rate: Double) {
        let file = try AVAudioFile(forReading: url)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: buffer)
        return (Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))),
                file.processingFormat.sampleRate)
    }

    /// Моменты атак: первый отсчёт выше порога после тишины ≥ 50 мс.
    static func onsets(_ samples: [Float], rate: Double, threshold: Float = 0.2) -> [Double] {
        var result: [Double] = []
        var quietSince = 0
        var quiet = true
        for (i, x) in samples.enumerated() {
            if abs(x) > threshold {
                if quiet { result.append(Double(i) / rate) }
                quiet = false
                quietSince = i
            } else if !quiet, i - quietSince > Int(0.05 * rate) {
                quiet = true
            }
        }
        return result
    }

    /// Трек в библиотеке: файл версии PCM 48 кГц с кликами.
    @discardableResult
    static func addTrack(_ store: LibraryStore, version: String, title: String, bpm: Double, seconds: Double,
                         providerID: String) throws -> String {
        let url = FileNaming.temporaryURL(base: store.paths.musicDir.appending(path: version), ext: "caf")
        try writeClicks(to: url, seconds: seconds, clicks: clickTrack(bpm: bpm, seconds: seconds), tone: 220)
        let packed = PackedVersion(id: version, temporaryURL: url, codec: .pcm, kbps: 3_072, mode: .passthrough,
                                   step: .transparent, sizeBytes: 1, loudnessLUFS: nil, peakDB: 0, gainDB: 0)
        let track = NewTrack(title: title, artistName: "Тест", albumTitle: nil, durationMs: Int(seconds * 1_000),
                             passport: Passport(provider: .fileImport, providerID: providerID,
                                                source: SourceInfo(codec: .pcm, container: .caf, kbps: 3_072,
                                                                   lossless: true, sampleRate: 48_000),
                                                fetchedAt: .now),
                             cover: nil)
        return try store.commitVersion(packed, newTrack: track)
    }
}
