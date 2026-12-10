import AVFoundation
import Foundation
import Testing
@testable import Separation

/// Сжатие стемов после разделения (`StemEncoding`), LRU кэша с закреплёнными и сжатие старых float32.
/// Кодер здесь — PCM 16 бит 48 кГц (проверяет обвязку; Opus проверяют тесты `Mashup`).
@Suite(.serialized, .cleansTemp)
struct StemEncodingTests {
    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func next() -> Int { lock.withLock { value += 1; return value } }
        var count: Int { lock.withLock { value } }
    }

    /// float32 любой частоты → PCM int16 48 кГц стерео.
    static func pcm16(failOn failing: Int? = nil, counter: Counter = Counter()) -> StemEncoding {
        StemEncoding(codec: "pcm16", sampleRate: 48_000, bytesPerSecond: 192_000) { source, destination in
            let call = counter.next()
            if call == failing { throw SeparationError.writeFailed("кодер-заглушка: сбой") }
            let input = try AVAudioFile(forReading: source)
            let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2,
                                       interleaved: false)!
            let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000,
                                           AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16,
                                           AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
            let output = try AVAudioFile(forWriting: destination, settings: settings, commonFormat: .pcmFormatFloat32,
                                         interleaved: false)
            let converter = AVAudioConverter(from: input.processingFormat, to: target)!
            let inBuffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: 8_192)!
            let outBuffer = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: 10_000)!
            var ended = false
            while true {
                var error: NSError?
                let status = converter.convert(to: outBuffer, error: &error) { _, inputStatus in
                    if ended || input.framePosition >= input.length {
                        ended = true
                        inputStatus.pointee = .endOfStream
                        return nil
                    }
                    try? input.read(into: inBuffer)
                    inputStatus.pointee = .haveData
                    return inBuffer
                }
                if let error { throw error }
                if outBuffer.frameLength > 0 { try output.write(from: outBuffer) }
                if status == .endOfStream || (ended && outBuffer.frameLength == 0) { break }
            }
        }
    }

    @Test func separationEncodesEveryStemAndDropsFloat() async throws {
        let frames = 22_050
        let (input, _) = try StemSeparatorTests.makeInput(frames: frames)
        let cache = TempFiles.url("stems")
        let separator = StemSeparator(cacheDirectory: cache, encoding: Self.pcm16(),
                                      segmentModel: { StemSeparatorTests.GainStub() })
        let stems = try await separator.separate(fileURL: input, fileVersionID: "fv-enc")

        #expect(stems.codec == "pcm16" && stems.sampleRate == 48_000)
        // 0,5 с при 44,1 кГц → 24 000 кадров при 48 кГц (± хвост конвертера).
        #expect(abs(stems.frames - 24_000) <= 64, "\(stems.frames)")
        for stem in Stem.allCases {
            let file = try AVAudioFile(forReading: stems.url(for: stem))
            #expect(file.fileFormat.sampleRate == 48_000)
            #expect(file.fileFormat.settings[AVLinearPCMBitDepthKey] as? Int == 16)
            #expect(file.fileFormat.settings[AVLinearPCMIsFloatKey] as? Bool == false)
        }
        let inside = try FileManager.default.contentsOfDirectory(atPath: stems.directory.path(percentEncoded: false))
        #expect(Set(inside) == ["drums.caf", "bass.caf", "other.caf", "vocals.caf", "manifest.json"])
        #expect(separator.cachedStems(fileVersionID: "fv-enc") == stems)
        let names = try FileManager.default.contentsOfDirectory(atPath: cache.path(percentEncoded: false))
        #expect(names == ["fv-enc"])
    }

    @Test func encoderFailureLeavesNothing() async throws {
        let (input, _) = try StemSeparatorTests.makeInput(frames: 9_000)
        let cache = TempFiles.url("stems")
        // Сбой на третьем стеме («Остальное»); дальше кодер исправен.
        let separator = StemSeparator(cacheDirectory: cache, encoding: Self.pcm16(failOn: 3),
                                      segmentModel: { StemSeparatorTests.GainStub() })
        do {
            _ = try await separator.separate(fileURL: input, fileVersionID: "fv-bad")
            Issue.record("сбой кодера не дошёл до вызывающего")
        } catch SeparationError.writeFailed(let detail) {
            #expect(detail.contains("сжатие стема «Остальное»"), "\(detail)")
        }
        #expect(separator.cachedStems(fileVersionID: "fv-bad") == nil)
        let names = try FileManager.default.contentsOfDirectory(atPath: cache.path(percentEncoded: false))
        #expect(names.isEmpty, "\(names)")
        _ = try await separator.separate(fileURL: input, fileVersionID: "fv-bad")
        #expect(separator.cachedStems(fileVersionID: "fv-bad")?.codec == "pcm16")
    }

    /// Папка стемов заданного размера и даты использования (без разделения).
    static func fakeStems(_ id: String, in cache: URL, bytes: Int, lastUsed: Date, codec: String? = "opus128") throws {
        let directory = cache.appending(path: id, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for stem in Stem.allCases {
            try Data(count: bytes / 4).write(to: directory.appending(path: "\(stem.rawValue).caf"))
        }
        let manifest = StemManifest(model: "test", checkpointSHA256: "", sampleRate: 48_000, frames: 1,
                                    stems: Stem.allCases, codec: codec)
        let url = directory.appending(path: "manifest.json")
        try JSONEncoder().encode(manifest).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: lastUsed], ofItemAtPath: url.path(percentEncoded: false))
    }

    @Test func lruEvictsOldestUnpinnedOnly() throws {
        let cache = TempFiles.url("stems")
        let now = Date()
        // a — самый старый, но закреплён; b, c — старые свободные; d — свежий.
        try Self.fakeStems("a", in: cache, bytes: 400_000, lastUsed: now.addingTimeInterval(-4_000))
        try Self.fakeStems("b", in: cache, bytes: 400_000, lastUsed: now.addingTimeInterval(-3_000))
        try Self.fakeStems("c", in: cache, bytes: 400_000, lastUsed: now.addingTimeInterval(-2_000))
        try Self.fakeStems("d", in: cache, bytes: 400_000, lastUsed: now.addingTimeInterval(-1_000))
        let separator = StemSeparator(cacheDirectory: cache, segmentModel: { StemSeparatorTests.GainStub() })
        let sizes = Dictionary(uniqueKeysWithValues: separator.cacheEntries().map { ($0.fileVersionID, $0.sizeBytes) })
        #expect(sizes.count == 4 && sizes.values.allSatisfy { $0 >= 400_000 })
        let total = sizes.values.reduce(0, +)

        // Под лимитом — ничего.
        #expect(separator.trimCache(capBytes: total, pinned: []).isEmpty)
        // Нужно убрать две папки: b и c (a закреплена, хоть и старше).
        let removed = separator.trimCache(capBytes: total - sizes["b"]! - 1, pinned: ["a"])
        #expect(removed == ["b", "c"])
        #expect(Set(separator.cacheEntries().map(\.fileVersionID)) == ["a", "d"])

        // Использование освежает: после markUsed(a) первой уходит d.
        separator.markUsed(fileVersionID: "a")
        let removedAgain = separator.trimCache(capBytes: 1, pinned: [])
        #expect(removedAgain == ["d", "a"])
        #expect(separator.cacheEntries().isEmpty)
    }

    @Test func lruKeepsPinnedEvenOverCap() throws {
        let cache = TempFiles.url("stems")
        try Self.fakeStems("p1", in: cache, bytes: 400_000, lastUsed: .distantPast)
        try Self.fakeStems("p2", in: cache, bytes: 400_000, lastUsed: .distantPast)
        let separator = StemSeparator(cacheDirectory: cache, segmentModel: { StemSeparatorTests.GainStub() })
        #expect(separator.trimCache(capBytes: 1, pinned: ["p1", "p2"]).isEmpty)
        #expect(separator.cacheEntries().count == 2)
    }

    @Test func legacyFloatStemsAreCompacted() async throws {
        let frames = 22_050
        let (input, _) = try StemSeparatorTests.makeInput(frames: frames)
        let cache = TempFiles.url("stems")
        let plain = StemSeparator(cacheDirectory: cache, segmentModel: { StemSeparatorTests.GainStub() })
        let legacy = try await plain.separate(fileURL: input, fileVersionID: "fv-old")
        #expect(legacy.codec == nil && legacy.sampleRate == 44_100)
        let before = plain.cacheSizeBytes()
        // Уже сжатые не трогаются.
        try Self.fakeStems("fv-new", in: cache, bytes: 4_000, lastUsed: .now)

        let counter = Counter()
        let separator = StemSeparator(cacheDirectory: cache, encoding: Self.pcm16(counter: counter),
                                      segmentModel: { StemSeparatorTests.GainStub() })
        #expect(await separator.compactLegacyStems() == 1)
        #expect(counter.count == 4)
        let stems = try #require(separator.cachedStems(fileVersionID: "fv-old"))
        #expect(stems.codec == "pcm16" && stems.sampleRate == 48_000)
        for stem in Stem.allCases {
            let file = try AVAudioFile(forReading: stems.url(for: stem))
            #expect(file.fileFormat.settings[AVLinearPCMBitDepthKey] as? Int == 16)
        }
        #expect(separator.cacheSizeBytes() < before)
        let names = try FileManager.default.contentsOfDirectory(atPath: cache.path(percentEncoded: false))
        #expect(Set(names) == ["fv-old", "fv-new"])
        #expect(await separator.compactLegacyStems() == 0)
    }
}
