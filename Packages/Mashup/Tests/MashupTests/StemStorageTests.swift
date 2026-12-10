import AudioToolbox
import AVFoundation
import Core
import Foundation
import Library
import Separation
import Testing
@testable import Mashup

/// Стемы миксапов: Opus 128 в CAF (туда-обратно), клип из Opus-стемов, закрепление проектами и LRU.
@Suite(.serialized, .cleansTemp)
struct StemStorageTests {
    /// Стем float32 44,1 кГц (как пишет разделитель): синус 440 Гц слева, 660 Гц справа, щелчки.
    static func writeStem(_ url: URL, seconds: Double, clicks: [Double] = [], amplitude: Float = 0.5) throws {
        let rate = 44_100.0
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: false)!
        let n = Int(seconds * rate)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n))!
        buffer.frameLength = AVAudioFrameCount(n)
        let l = buffer.floatChannelData![0], r = buffer.floatChannelData![1]
        for i in 0..<n {
            l[i] = amplitude * Float(sin(2 * .pi * 440 * Double(i) / rate))
            r[i] = amplitude * Float(sin(2 * .pi * 660 * Double(i) / rate))
        }
        for t in clicks {
            let start = Int(t * rate)
            for i in 0..<Int(0.005 * rate) where start + i < n {
                l[start + i] = 0.9 * Float(sin(2 * .pi * 2_000 * Double(i) / rate))
                r[start + i] = l[start + i]
            }
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32,
                                   interleaved: false)
        try file.write(from: buffer)
    }

    /// Мощность частоты `hz` (Гёрцель), нормирована к амплитуде синуса.
    static func amplitude(of hz: Double, in x: ArraySlice<Float>, rate: Double) -> Double {
        let w = 2 * Double.pi * hz / rate
        let k = 2 * cos(w)
        var s1 = 0.0, s2 = 0.0
        for v in x {
            let s = Double(v) + k * s1 - s2
            s2 = s1
            s1 = s
        }
        let power = s1 * s1 + s2 * s2 - k * s1 * s2
        return 2 * power.squareRoot() / Double(x.count)
    }

    static func readStereo(_ url: URL) throws -> (l: [Float], r: [Float], rate: Double) {
        let file = try AVAudioFile(forReading: url)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: buffer)
        let n = Int(buffer.frameLength)
        let l = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: n))
        let r = file.processingFormat.channelCount > 1
            ? Array(UnsafeBufferPointer(start: buffer.floatChannelData![1], count: n)) : l
        return (l, r, file.processingFormat.sampleRate)
    }

    @Test func opusRoundTripKeepsToneLevelLengthAndTiming() throws {
        let source = TempFiles.url("stem-f32", suffix: ".caf")
        try Self.writeStem(source, seconds: 3, clicks: [1.0, 2.0])
        let encoded = TempFiles.url("stem-opus", suffix: ".caf")
        try MashupStems.opus.encode(source, encoded)

        let file = try AVAudioFile(forReading: encoded)
        #expect(file.fileFormat.streamDescription.pointee.mFormatID == kAudioFormatOpus)
        #expect(file.fileFormat.sampleRate == 48_000 && file.fileFormat.channelCount == 2)
        #expect(abs(Double(file.length) - 3 * 48_000) <= 960, "\(file.length)")
        // 128 кбит/с: ≈ 48 КБ за 3 с (+ таблица пакетов) против 1 058 400 Б float32.
        let size = try #require(try FileManager.default.attributesOfItem(atPath: encoded.path(percentEncoded: false))[.size] as? Int)
        let floatSize = try #require(try FileManager.default.attributesOfItem(atPath: source.path(percentEncoded: false))[.size] as? Int)
        #expect(size > 40_000 && size < 70_000, "\(size)")
        #expect(size * 15 < floatSize)

        let (l, r, rate) = try Self.readStereo(encoded)
        #expect(rate == 48_000)
        // Тон и уровень на месте (участок без щелчков), каналы не перепутаны.
        let window = 12_000..<36_000   // 0,25…0,75 с
        let l440 = Self.amplitude(of: 440, in: l[window], rate: rate)
        let r660 = Self.amplitude(of: 660, in: r[window], rate: rate)
        #expect(abs(20 * log10(l440 / 0.5)) < 0.5, "L 440: \(l440)")
        #expect(abs(20 * log10(r660 / 0.5)) < 0.5, "R 660: \(r660)")
        #expect(Self.amplitude(of: 660, in: l[window], rate: rate) < 0.01)
        #expect(Self.amplitude(of: 440, in: r[window], rate: rate) < 0.01)
        // Щелчки на месте ±5 мс: задержка кодера скрыта CAF (priming).
        let onsets = TestAudio.onsets(l.map { abs($0) > 0.6 ? $0 : 0 }, rate: rate, threshold: 0.6)
        #expect(onsets.count == 2, "\(onsets)")
        for (found, expected) in zip(onsets, [1.0, 2.0]) { #expect(abs(found - expected) < 0.005, "\(found)") }
    }

    /// Папка стемов Opus (как после разделения со сжатием): все четыре — один и тот же сигнал × свой гейн.
    func opusStems(_ id: String, clicks: [Double]) throws -> Stems {
        let directory = TempFiles.url("stems").appending(path: id, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for stem in Stem.allCases {
            let raw = TempFiles.url("raw-\(stem.rawValue)", suffix: ".caf")
            try Self.writeStem(raw, seconds: 8, clicks: stem == .vocals ? clicks : [], amplitude: 0.05)
            try MashupStems.opus.encode(raw, directory.appending(path: "\(stem.rawValue).caf"))
        }
        return Stems(fileVersionID: id, directory: directory, sampleRate: 48_000, frames: 8 * 48_000, codec: "opus128")
    }

    final class Used: @unchecked Sendable {
        private let lock = NSLock()
        private var ids: [String] = []
        func add(_ id: String) { lock.withLock { ids.append(id) } }
        var all: [String] { lock.withLock { ids } }
    }

    @Test func clipsRenderFromOpusStemsAndMarkThemUsed() throws {
        let store = try LibraryStore(paths: StoragePaths(root: TempFiles.url("mx-lib")))
        let trackID = try TestAudio.addTrack(store, version: "vs", title: "Стемы", bpm: 120, seconds: 8, providerID: "s")
        let stems = try opusStems("vs", clicks: [2.5, 3.5, 4.5])
        let used = Used()
        let workspace = MashupWorkspace(store: store, renderer: ClipRenderer(cacheDirectory: TempFiles.url("clips")),
                                        stemCache: { $0 == "vs" ? stems : nil }, stemUsed: { used.add($0) })
        var project = MashupProject(title: "Из стемов", bpm: 120)
        project.lanes = [MashupLane(kind: .chain, name: "Цепочка", clips: [
            MashupClip(sourceTrackID: trackID, sourceFileVersionID: "vs", sourceTitle: "Стемы", sourceArtist: nil,
                       inSeconds: 2.0, outSeconds: 6.0, atBeat: 0, stems: ["vocals"], sourceBPM: 120),
        ])]
        let plan = try workspace.makePlan(MashupTimeline.layout(project))
        #expect(used.all == ["vs"])
        let item = try #require(plan.items.first)
        #expect(item.frames == 4 * 48_000)
        let (out, _) = try TestAudio.readLeft(item.url)
        #expect(out.count == 4 * 48_000)
        let onsets = TestAudio.onsets(out, rate: 48_000, threshold: 0.3)
        #expect(onsets.count == 3, "\(onsets)")
        for (found, expected) in zip(onsets, [0.5, 1.5, 2.5]) { #expect(abs(found - expected) < 0.010, "\(found)") }

        // Сведение (превью и рендер — один и тот же MixSession) читает клип из Opus-стемов.
        let session = MixSession(plan: plan)
        let buffer = AVAudioPCMBuffer(pcmFormat: ClipRenderer.format, frameCapacity: 4_096)!
        var total = 0
        while try session.render(into: buffer) > 0 { total += Int(buffer.frameLength) }
        #expect(total == plan.totalFrames)
    }

    @Test func projectClipsWithStemsArePinnedAndSurviveLRU() throws {
        let store = try LibraryStore(paths: StoragePaths(root: TempFiles.url("mx-lib")))
        var project = MashupProject(title: "Закреплено", bpm: 120)
        project.lanes = [MashupLane(kind: .chain, name: "Цепочка", clips: [
            MashupClip(sourceTrackID: "t1", sourceFileVersionID: "fv-vocal", sourceTitle: "А", sourceArtist: nil,
                       inSeconds: 0, outSeconds: 4, atBeat: 0, stems: ["vocals"], sourceBPM: 120),
            MashupClip(sourceTrackID: "t2", sourceFileVersionID: "fv-mix", sourceTitle: "Б", sourceArtist: nil,
                       inSeconds: 0, outSeconds: 4, atBeat: 0, sourceBPM: 120),
        ])]
        try store.saveMashupProject(project)
        #expect(try MashupStems.pinnedFileVersionIDs(store: store) == ["fv-vocal"])

        let cache = TempFiles.url("stem-cache")
        for id in ["fv-vocal", "fv-mix", "fv-old", "fv-running"] {
            let directory = cache.appending(path: id, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(count: 100_000).write(to: directory.appending(path: "vocals.caf"))
        }
        let separator = StemSeparator(cacheDirectory: cache)
        let removed = try MashupStems.trim(separator, store: store, alsoKeep: ["fv-running"], capBytes: 1)
        #expect(Set(removed) == ["fv-mix", "fv-old"])
        #expect(Set(separator.cacheEntries().map(\.fileVersionID)) == ["fv-vocal", "fv-running"])
        #expect(MashupConstants.stemCapBytes == 2_000_000_000)
    }
}
