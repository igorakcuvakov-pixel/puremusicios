import AVFoundation
import Foundation
import Testing
@testable import Separation

/// Обвязка `StemSeparator` на модели-заглушке (не HTDemucs): декод, нормализация demucs.api, куски, запись CAF,
/// кэш, отмена, ошибки. Модель здесь проверяет только обвязку.
@Suite(.serialized, .cleansTemp)
struct StemSeparatorTests {
    /// Поточечная заглушка: стем s = g_s · вход. Сегмент маленький, чтобы кусков было много.
    final class GainStub: SegmentSeparating, @unchecked Sendable {
        let segment: Int
        let gains: [Float]
        private let lock = NSLock()
        private var _calls = 0
        var calls: Int { lock.withLock { _calls } }
        let delay: Duration?
        let failOnCall: Int?

        init(segment: Int = 4_000, gains: [Float] = [1, 0, 0.5, -0.25], delay: Duration? = nil, failOnCall: Int? = nil) {
            self.segment = segment
            self.gains = gains
            self.delay = delay
            self.failOnCall = failOnCall
        }

        private var _inFlight = 0
        private var _maxInFlight = 0
        var maxInFlight: Int { lock.withLock { _maxInFlight } }

        func separate(mix: [Float]) async throws -> [Float] {
            let call = lock.withLock {
                _calls += 1
                _inFlight += 1
                _maxInFlight = max(_maxInFlight, _inFlight)
                return _calls
            }
            defer { lock.withLock { _inFlight -= 1 } }
            if let delay { try await Task.sleep(for: delay) }
            if call == failOnCall { throw SeparationError.inferenceFailed("заглушка: сбой") }
            var out = [Float](repeating: 0, count: 8 * segment)
            for s in 0..<4 { for i in 0..<(2 * segment) { out[s * 2 * segment + i] = gains[s] * mix[i] } }
            return out
        }
    }

    final class Progresses: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [SeparationProgress] = []
        func add(_ p: SeparationProgress) { lock.withLock { items.append(p) } }
        var all: [SeparationProgress] { lock.withLock { items } }
    }

    static func writeAudio(_ planar: [Float], frames: Int, channels: Int, sampleRate: Double, to url: URL) throws {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate,
                                   channels: AVAudioChannelCount(channels), interleaved: false)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32,
                                   interleaved: false)
        guard frames > 0 else { return }
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
        buffer.frameLength = AVAudioFrameCount(frames)
        for c in 0..<channels {
            for i in 0..<frames { buffer.floatChannelData![c][i] = planar[c * frames + i] }
        }
        try file.write(from: buffer)
    }

    static func makeInput(frames: Int, dc: Float = 0.1, seed: UInt64 = 3) throws -> (URL, [Float]) {
        var rng = SplitMix(seed: seed)
        let planar = (0..<(2 * frames)).map { _ in 0.4 * rng.nextFloat() + dc }
        let url = TempFiles.url("mix", suffix: ".caf")
        try writeAudio(planar, frames: frames, channels: 2, sampleRate: 44_100, to: url)
        return (url, planar)
    }

    static func mean(_ planar: [Float], frames: Int) -> Double {
        (0..<frames).reduce(0.0) { $0 + (Double(planar[$1]) + Double(planar[frames + $1])) / 2 } / Double(frames)
    }

    @Test func separatesThroughStubAndCaches() async throws {
        let frames = 30_001
        let (input, planar) = try Self.makeInput(frames: frames)
        let stub = GainStub()
        let cache = TempFiles.url("stems")
        let separator = StemSeparator(cacheDirectory: cache, segmentModel: { stub })
        let progress = Progresses()
        let stems = try await separator.separate(fileURL: input, fileVersionID: "fv-1") { progress.add($0) }

        #expect(stems.frames == Int64(frames) && stems.sampleRate == 44_100)
        #expect(stems.directory == cache.appending(path: "fv-1", directoryHint: .isDirectory))
        let plan = ChunkPlan(frames: frames, segment: stub.segment)
        #expect(stub.calls == plan.count)
        #expect(progress.all.first == SeparationProgress(completedChunks: 0, totalChunks: plan.count))
        #expect(progress.all.last == SeparationProgress(completedChunks: plan.count, totalChunks: plan.count))
        #expect(progress.all.map(\.completedChunks) == Array(0...plan.count))

        // Стем = g·(x − m) + m: нормализация по опоре, сложение с перекрытием и обратная нормализация точны.
        let m = Float(Self.mean(planar, frames: frames))
        for (s, stem) in Stem.allCases.enumerated() {
            let file = try AVAudioFile(forReading: stems.url(for: stem))
            #expect(file.fileFormat.sampleRate == 44_100 && file.fileFormat.channelCount == 2)
            #expect(file.length == AVAudioFramePosition(frames))
            let got = try SeparationSmokeTests.readAudio(stems.url(for: stem))
            var worst: Float = 0
            for i in 0..<(2 * frames) { worst = max(worst, abs(got[i] - (stub.gains[s] * (planar[i] - m) + m))) }
            #expect(worst < 1e-5, "\(stem): \(worst)")
        }

        // Кэш: второй вызов модель не трогает; лишних папок нет.
        #expect(separator.cachedStems(fileVersionID: "fv-1") == stems)
        let again = try await separator.separate(fileURL: input, fileVersionID: "fv-1")
        #expect(again == stems && stub.calls == plan.count)
        let names = try FileManager.default.contentsOfDirectory(atPath: cache.path(percentEncoded: false))
        #expect(names == ["fv-1"])
        let inside = try FileManager.default.contentsOfDirectory(atPath: stems.directory.path(percentEncoded: false))
        #expect(Set(inside) == ["drums.caf", "bass.caf", "other.caf", "vocals.caf", "manifest.json"])

        #expect(separator.cacheSizeBytes() > Int64(frames) * 8 * 4)
        try separator.removeStems(fileVersionID: "fv-1")
        #expect(separator.cachedStems(fileVersionID: "fv-1") == nil)
        #expect(separator.cacheSizeBytes() == 0)
        try separator.removeStems(fileVersionID: "fv-1")   // повтор — не ошибка
    }

    /// Разделения идут по одному; тот же id, запрошенный дважды, считается один раз.
    @Test func separationsAreSerialized() async throws {
        let (a, _) = try Self.makeInput(frames: 12_000, seed: 1)
        let (b, _) = try Self.makeInput(frames: 12_000, seed: 2)
        let stub = GainStub(delay: .milliseconds(5))
        let separator = StemSeparator(cacheDirectory: TempFiles.url("stems"), segmentModel: { stub })
        async let first = separator.separate(fileURL: a, fileVersionID: "a")
        async let second = separator.separate(fileURL: b, fileVersionID: "b")
        async let again = separator.separate(fileURL: a, fileVersionID: "a")
        let results = try await [first, second, again]
        #expect(results[0] == results[2] && results[0] != results[1])
        #expect(stub.maxInFlight == 1)
        #expect(stub.calls == 2 * ChunkPlan(frames: 12_000, segment: stub.segment).count)
    }

    @Test func resamples48kMonoTo44kStereo() async throws {
        let frames = 48_000
        let mono = (0..<frames).map { Float(0.5 * sin(2 * Double.pi * 440 * Double($0) / 48_000)) }
        let input = TempFiles.url("mono48", suffix: ".caf")
        try Self.writeAudio(mono, frames: frames, channels: 1, sampleRate: 48_000, to: input)
        let separator = StemSeparator(cacheDirectory: TempFiles.url("stems"), segmentModel: { GainStub(gains: [1, 0, 0, 0]) })
        let stems = try await separator.separate(fileURL: input, fileVersionID: "mono")
        #expect(abs(Int(stems.frames) - 44_100) <= 2)
        let drums = try SeparationSmokeTests.readAudio(stems.url(for: .drums))
        let n = Int(stems.frames)
        // Моно — в оба канала; синус 440 Гц пережил ресемплинг (пик ≈ 0,5).
        #expect((0..<n).allSatisfy { drums[$0] == drums[n + $0] })
        let peak = drums[1_000..<(n - 1_000)].map(abs).max() ?? 0
        #expect(abs(peak - 0.5) < 0.01)
    }

    @Test func invalidKeysAreRejected() async throws {
        let (input, _) = try Self.makeInput(frames: 100)
        let separator = StemSeparator(cacheDirectory: TempFiles.url("stems"), segmentModel: { GainStub() })
        for key in ["", "../x", "a/b", ".hidden", "a:b"] {
            await #expect(throws: SeparationError.invalidCacheKey(key)) {
                try await separator.separate(fileURL: input, fileVersionID: key)
            }
            #expect(separator.cachedStems(fileVersionID: key) == nil)
        }
    }

    @Test func cancellationLeavesNothingBehind() async throws {
        let (input, _) = try Self.makeInput(frames: 40_000)
        let cache = TempFiles.url("stems")
        let stub = GainStub(delay: .milliseconds(50))
        let separator = StemSeparator(cacheDirectory: cache, segmentModel: { stub })
        let progress = Progresses()
        let task = Task { try await separator.separate(fileURL: input, fileVersionID: "fv-c") { progress.add($0) } }
        while progress.all.count < 2 { try await Task.sleep(for: .milliseconds(5)) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(stub.calls < ChunkPlan(frames: 40_000, segment: stub.segment).count)
        let left = try FileManager.default.contentsOfDirectory(atPath: cache.path(percentEncoded: false))
        #expect(left.isEmpty)
    }

    @Test func modelFailureIsReportedAndCleaned() async throws {
        let (input, _) = try Self.makeInput(frames: 20_000)
        let cache = TempFiles.url("stems")
        let separator = StemSeparator(cacheDirectory: cache, segmentModel: { GainStub(failOnCall: 3) })
        await #expect(throws: SeparationError.inferenceFailed("заглушка: сбой")) {
            try await separator.separate(fileURL: input, fileVersionID: "fv-f")
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: cache.path(percentEncoded: false)).isEmpty)
    }

    @Test func emptyAndUnreadableAudio() async throws {
        let empty = TempFiles.url("empty", suffix: ".caf")
        try Self.writeAudio([], frames: 0, channels: 2, sampleRate: 44_100, to: empty)
        let junk = TempFiles.url("junk", suffix: ".wav")
        try Data("это не звук".utf8).write(to: junk)
        let separator = StemSeparator(cacheDirectory: TempFiles.url("stems"), segmentModel: { GainStub() })
        await #expect(throws: SeparationError.emptyAudio) {
            try await separator.separate(fileURL: empty, fileVersionID: "e")
        }
        do {
            _ = try await separator.separate(fileURL: junk, fileVersionID: "j")
            Issue.record("мусор разделился")
        } catch let error as SeparationError {
            guard case .unreadableAudio = error else { Issue.record("ждали unreadableAudio, а \(error)"); return }
        }
    }

    @Test func missingBundledModelIsAnHonestError() async throws {
        #expect(ModelStore(bundle: .main).isInstalled == false)   // в тестовом раннере модели нет
        #expect(ModelStore(modelURL: nil).sizeBytes == 0)
        #expect(ModelStore(modelURL: URL(filePath: "/nonexistent/htdemucs.mlmodelc")).isInstalled == false)
        let (input, _) = try Self.makeInput(frames: 1_000)
        let separator = StemSeparator(modelStore: ModelStore(modelURL: nil), cacheDirectory: TempFiles.url("stems"))
        await #expect(throws: SeparationError.modelMissing) {
            try await separator.separate(fileURL: input, fileVersionID: "fv")
        }
        #expect(SeparationError.modelMissing.errorDescription == "Модель разделения не найдена в приложении")
    }

    @Test func russianErrorTexts() {
        #expect(SeparationError.insufficientDisk(availableBytes: 210_000_000, requiredBytes: 450_000_000)
            .errorDescription == "Недостаточно места для разделения: нужно 0,45 ГБ, свободно 0,21 ГБ")
        #expect(SeparationError.insufficientMemory(availableBytes: 900_000_000, requiredBytes: 1_500_000_000)
            .errorDescription == "Недостаточно памяти для разделения: нужно 1,50 ГБ, свободно 0,90 ГБ. "
                + "Закройте другие приложения и повторите.")
        #expect(SeparationError.emptyAudio.errorDescription == "В треке нет звука — разделять нечего")
        #expect(SeparationError.inferenceFailed("код 5").errorDescription
            == "Не получилось разделить трек: ошибка модели (код 5)")
    }
}
