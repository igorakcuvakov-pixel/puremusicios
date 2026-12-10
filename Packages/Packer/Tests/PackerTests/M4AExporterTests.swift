import AVFoundation
import CoreGraphics
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Packer

/// «Поделиться» → «Файл» (план 28): CAF Opus из библиотеки → M4A (AAC 256 кбит/с) с тегами и обложкой.
@Suite(.cleansTemp)
struct M4AExporterTests {
    /// Синтетический CAF Opus, как у треков библиотеки: розовый шум через `OpusEncoder`.
    private func opusCAF(seconds: Int, channels: Int = 2, in dir: URL) throws -> URL {
        let wav = dir.appending(path: "src-\(seconds)s-\(channels)ch.wav")
        let frames = seconds * 48_000
        try DiagnosticSignals.writeWAV(channels: (0..<channels).map {
            DiagnosticSignals.pinkNoise(frames: frames, seed: UInt64(7 + $0))
        }, to: wav)
        let caf = dir.appending(path: "src-\(seconds)s-\(channels)ch.caf")
        _ = try OpusEncoder.encode(source: wav, to: caf, kbps: 128)
        return caf
    }

    /// Обложка как в `Covers/`: HEIC 64×64 одного цвета.
    private func heicCover(in dir: URL) throws -> URL {
        let url = dir.appending(path: "cover.heic")
        let context = try #require(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 0.85, green: 0.35, blue: 0.19, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        let image = try #require(context.makeImage())
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.heic.identifier as CFString,
                                                                      1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return url
    }

    private func seconds(_ url: URL) throws -> Double {
        let file = try AVAudioFile(forReading: url)
        return Double(file.length) / file.fileFormat.sampleRate
    }

    private func tags(_ url: URL) async throws -> [AVMetadataKey: Any] {
        var found: [AVMetadataKey: Any] = [:]
        for item in try await AVURLAsset(url: url).load(.metadata) {
            guard let key = item.commonKey, let value = try await item.load(.value) else { continue }
            found[key] = value
        }
        return found
    }

    @Test func exportsPlayableAACWithTagsAndArtwork() async throws {
        let dir = try makeTempDir()
        let source = try opusCAF(seconds: 3, in: dir)
        let output = dir.appending(path: "Radiohead — Airbag.m4a")
        try await M4AExporter.export(source: source, to: output,
                                     metadata: M4AMetadata(title: "Airbag", artist: "Radiohead", album: "OK Computer",
                                                           artwork: try heicCover(in: dir)))

        let file = try AVAudioFile(forReading: output)
        #expect(file.fileFormat.streamDescription.pointee.mFormatID == kAudioFormatMPEG4AAC)
        #expect(file.fileFormat.channelCount == 2)
        #expect(file.fileFormat.sampleRate == 48_000)
        #expect(abs(try seconds(output) - (try seconds(source))) <= 0.050)

        let found = try await tags(output)
        #expect(found[.commonKeyTitle] as? String == "Airbag")
        #expect(found[.commonKeyArtist] as? String == "Radiohead")
        #expect(found[.commonKeyAlbumName] as? String == "OK Computer")
        let artwork = try #require(found[.commonKeyArtwork] as? Data)
        #expect(artwork.prefix(2) == Data([0xFF, 0xD8]))          // JPEG: covr понимают все плееры
    }

    /// AAC 256 кбит/с: на шуме кодер тратит почти весь битрейт.
    @Test func bitRateIs256k() async throws {
        let dir = try makeTempDir()
        let output = dir.appending(path: "rate.m4a")
        try await M4AExporter.export(source: try opusCAF(seconds: 3, in: dir), to: output,
                                     metadata: M4AMetadata(title: "Шум", artist: nil, album: nil, artwork: nil))
        let size = try #require(try FileManager.default.attributesOfItem(atPath: output.path)[.size] as? Int)
        let kbps = Double(size) * 8 / (try seconds(output)) / 1_000
        #expect(kbps > 200 && kbps < 300)
    }

    @Test func missingTagsAreSkipped() async throws {
        let dir = try makeTempDir()
        let output = dir.appending(path: "bare.m4a")
        try await M4AExporter.export(source: try opusCAF(seconds: 1, in: dir), to: output,
                                     metadata: M4AMetadata(title: "Без всего", artist: nil, album: nil, artwork: nil))
        let found = try await tags(output)
        #expect(found[.commonKeyTitle] as? String == "Без всего")
        #expect(found[.commonKeyArtist] == nil)
        #expect(found[.commonKeyAlbumName] == nil)
        #expect(found[.commonKeyArtwork] == nil)
    }

    /// Моно-источник — стерео M4A той же длины.
    @Test func monoSourceBecomesStereo() async throws {
        let dir = try makeTempDir()
        let source = try opusCAF(seconds: 2, channels: 1, in: dir)
        let output = dir.appending(path: "mono.m4a")
        try await M4AExporter.export(source: source, to: output,
                                     metadata: M4AMetadata(title: "Моно", artist: nil, album: nil, artwork: nil))
        #expect(try AVAudioFile(forReading: output).fileFormat.channelCount == 2)
        #expect(abs(try seconds(output) - (try seconds(source))) <= 0.050)
    }

    /// Не только Opus: сохранённый «как есть» FLAC 44,1 кГц тоже становится M4A 48 кГц той же длины.
    @Test func flacSourceIsResampled() async throws {
        let dir = try makeTempDir()
        let output = dir.appending(path: "flac.m4a")
        try await M4AExporter.export(source: try Fixture.url("flac-10s.flac"), to: output,
                                     metadata: M4AMetadata(title: "FLAC", artist: nil, album: nil, artwork: nil))
        #expect(try AVAudioFile(forReading: output).fileFormat.sampleRate == 48_000)
        #expect(abs(try seconds(output) - 10) <= 0.050)
    }

    @Test func progressIsMonotonicAndReachesOne() async throws {
        let dir = try makeTempDir()
        let seen = Progress()
        try await M4AExporter.export(source: try opusCAF(seconds: 3, in: dir), to: dir.appending(path: "p.m4a"),
                                     metadata: M4AMetadata(title: "Ход", artist: nil, album: nil, artwork: nil),
                                     progress: { seen.add($0) })
        let values = seen.values
        #expect(values.count >= 2)
        #expect(zip(values, values.dropFirst()).allSatisfy { $0 <= $1 })
        #expect(values.last == 1)
    }

    /// «Отменить» посреди сборки: CancellationError, недописанного файла нет.
    @Test func cancelRemovesPartialFile() async throws {
        let dir = try makeTempDir()
        let source = try opusCAF(seconds: 30, in: dir)
        let output = dir.appending(path: "cancel.m4a")
        let gate = Progress()
        let task = Task {
            try await M4AExporter.export(source: source, to: output,
                                         metadata: M4AMetadata(title: "Отмена", artist: nil, album: nil, artwork: nil),
                                         progress: { gate.add($0) })
        }
        while gate.values.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(gate.values.last ?? 0 < 1)
        #expect(!FileManager.default.fileExists(atPath: output.path))
    }

    @Test func cancelledBeforeStartWritesNothing() async throws {
        let dir = try makeTempDir()
        let source = try opusCAF(seconds: 1, in: dir)
        let output = dir.appending(path: "early.m4a")
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await M4AExporter.export(source: source, to: output,
                                         metadata: M4AMetadata(title: "Рано", artist: nil, album: nil, artwork: nil))
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!FileManager.default.fileExists(atPath: output.path))
    }

    @Test func unreadableSourceLeavesNoFile() async throws {
        let dir = try makeTempDir()
        let garbage = dir.appending(path: "garbage.caf")
        try Data((0..<4_096).map { UInt8(truncatingIfNeeded: $0 &* 31) }).write(to: garbage)
        let output = dir.appending(path: "garbage.m4a")
        await #expect(throws: M4AExportError.self) {
            try await M4AExporter.export(source: garbage, to: output,
                                         metadata: M4AMetadata(title: "Мусор", artist: nil, album: nil, artwork: nil))
        }
        #expect(!FileManager.default.fileExists(atPath: output.path))
    }

    @Test func errorsSpeakRussian() {
        #expect(M4AExportError.noAudioTrack.messageRU == "в файле трека нет звука")
        #expect(M4AExportError.outOfSpace.messageRU == "не хватает места на iPhone")
        #expect(M4AExportError.readFailed("AVFoundationErrorDomain -11829").messageRU
                == "файл трека не читается (AVFoundationErrorDomain -11829)")
    }
}

/// Значения хода из чужого потока.
private final class Progress: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Double] = []

    func add(_ value: Double) { lock.withLock { stored.append(value) } }
    var values: [Double] { lock.withLock { stored } }
}
