import AVFoundation
import Foundation
import Testing
@testable import Shazam

/// Расписание попыток 4 / 8 / 12 с и прогон: первое совпадение останавливает, нет сети — сразу, отмена — в любой момент.
@Suite struct ListeningRunTests {
    /// Что видел прогон: сколько сэмплов ушло в каждую попытку и события.
    final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var attempts: [Int] = []
        private var events: [ListeningRun.Event] = []
        func asked(_ n: Int) { lock.withLock { attempts.append(n) } }
        func event(_ e: ListeningRun.Event) { lock.withLock { events.append(e) } }
        var asked: [Int] { lock.withLock { attempts } }
        var all: [ListeningRun.Event] { lock.withLock { events } }
    }

    static let match = ShazamMatch(title: "Песня", artist: "Группа")

    /// Прогон с подставным отпечатком (длина = число сэмплов) и ответами по номеру попытки.
    static func run(_ answers: [Result<ShazamOutcome, ShazamError>], log: Log) -> ListeningRun {
        ListeningRun(sign: { samples in ShazamSignature(sampleCount: samples.count) },
                     recognize: { signature in
                         log.asked(signature.sampleCount)
                         let index = log.asked.count - 1
                         guard index < answers.count else { return .noMatch(retryMs: nil) }
                         return try answers[index].get()
                     })
    }

    /// Поток: `seconds` звука кусками по 0,1 с; finish — закрыть поток в конце.
    static func chunks(seconds: Double, finish: Bool = true) -> AsyncThrowingStream<[Int16], Error> {
        AsyncThrowingStream { continuation in
            for _ in 0..<Int(seconds * 10) { continuation.yield([Int16](repeating: 1, count: 1600)) }
            if finish { continuation.finish() }
        }
    }

    @Test func scheduleMarks() {
        let s = AttemptSchedule.standard
        #expect(s.marks == [4, 8, 12])
        #expect(s.maxSamples == 192_000)
        #expect(s.due(captured: 63_999, done: 0) == nil)
        #expect(s.due(captured: 64_000, done: 0) == 0)
        #expect(s.due(captured: 100_000, done: 1) == nil)
        #expect(s.due(captured: 128_000, done: 1) == 1)
        #expect(s.due(captured: 192_000, done: 3) == nil)
        #expect(s.finalAttempt(captured: 80_000, done: 1, lastAsked: 64_000))
        #expect(!s.finalAttempt(captured: 40_000, done: 0, lastAsked: 0))       // меньше 3 с
        #expect(!s.finalAttempt(captured: 64_000, done: 1, lastAsked: 64_000))  // нового звука нет
    }

    @Test func stopsAtTheFirstMatch() async throws {
        let log = Log()
        let match = try await Self.run([.success(.noMatch(retryMs: nil)), .success(.match(Self.match))], log: log)
            .run(Self.chunks(seconds: 20), events: { log.event($0) })
        #expect(match == Self.match)
        #expect(log.asked == [64_000, 128_000])
        #expect(log.all.contains(.attempt(1, seconds: 4)))
        #expect(log.all.contains(.missed(1)))
        #expect(log.all.contains(.attempt(2, seconds: 8)))
        #expect(!log.all.contains(.missed(2)))
    }

    @Test func doubtfulMatchWaitsForTheNextMark() async throws {
        let log = Log()
        let mix = ShazamMatch(title: "Микс", artist: "DJ")
        let match = try await Self.run([.success(.match(mix, doubtful: true)), .success(.match(Self.match))], log: log)
            .run(Self.chunks(seconds: 20), events: { log.event($0) })
        #expect(match == Self.match)
        #expect(log.asked == [64_000, 128_000])
        #expect(log.all.contains(.missed(1)))
    }

    @Test func doubtfulMatchIsKeptWhenNothingBetterCame() async throws {
        let log = Log()
        let mix = ShazamMatch(title: "Микс", artist: "DJ")
        let match = try await Self.run([.success(.match(mix, doubtful: true)), .success(.noMatch(retryMs: nil)),
                                        .failure(.service("HTTP 500"))], log: log).run(Self.chunks(seconds: 20))
        #expect(match == mix)
        #expect(log.asked == [64_000, 128_000, 192_000])
    }

    @Test func doubtfulOnTheLastAttemptIsAccepted() async throws {
        let log = Log()
        let mix = ShazamMatch(title: "Микс", artist: "DJ")
        let match = try await Self.run([.success(.noMatch(retryMs: nil)), .success(.noMatch(retryMs: nil)),
                                        .success(.match(mix, doubtful: true))], log: log).run(Self.chunks(seconds: 20))
        #expect(match == mix)
    }

    @Test func threeMissesSayNotRecognized() async {
        let log = Log()
        await #expect(throws: ShazamError.noMatch) {
            try await Self.run([], log: log).run(Self.chunks(seconds: 20))
        }
        #expect(log.asked == [64_000, 128_000, 192_000])
    }

    @Test func noNetworkStopsRightAway() async {
        let log = Log()
        await #expect(throws: ShazamError.offline) {
            try await Self.run([.failure(.offline)], log: log).run(Self.chunks(seconds: 20))
        }
        #expect(log.asked == [64_000])
    }

    @Test func serviceHiccupRetriesAtTheNextMark() async throws {
        let log = Log()
        let match = try await Self.run([.failure(.service("HTTP 502")), .success(.match(Self.match))], log: log)
            .run(Self.chunks(seconds: 20))
        #expect(match == Self.match)
        #expect(log.asked == [64_000, 128_000])
    }

    @Test func lastFailureIsTheReason() async {
        let log = Log()
        await #expect(throws: ShazamError.service("HTTP 500")) {
            try await Self.run([.success(.noMatch(retryMs: nil)), .success(.noMatch(retryMs: nil)),
                                .failure(.service("HTTP 500"))], log: log).run(Self.chunks(seconds: 20))
        }
    }

    @Test func soundPastTwelveSecondsIsNotKept() async {
        let log = Log()
        await #expect(throws: ShazamError.noMatch) {
            try await Self.run([], log: log).run(Self.chunks(seconds: 30, finish: false))
        }
        #expect(log.asked.max() == 192_000)
    }

    @Test func earlyEndAsksOnceMoreWithWhatWasHeard() async {
        let log = Log()
        await #expect(throws: ShazamError.noMatch) {
            try await Self.run([], log: log).run(Self.chunks(seconds: 5.5))
        }
        #expect(log.asked == [64_000, 88_000])
    }

    @Test func tooLittleSoundAsksNothing() async {
        let log = Log()
        await #expect(throws: ShazamError.noMatch) {
            try await Self.run([], log: log).run(Self.chunks(seconds: 2))
        }
        #expect(log.asked.isEmpty)
    }

    @Test func micFailurePassesThrough() async {
        let log = Log()
        let stream = AsyncThrowingStream<[Int16], Error> { continuation in
            continuation.yield([Int16](repeating: 0, count: 16_000))
            continuation.finish(throwing: ShazamError.micFailed("прервано"))
        }
        await #expect(throws: ShazamError.micFailed("прервано")) {
            try await Self.run([], log: log).run(stream)
        }
        #expect(log.asked.isEmpty)
    }

    @Test func cancelWhileListening() async {
        let log = Log()
        let (stream, continuation) = AsyncThrowingStream<[Int16], Error>.makeStream()
        continuation.yield([Int16](repeating: 0, count: 16_000))
        let task = Task { try await Self.run([], log: log).run(stream) }
        try? await Task.sleep(for: .milliseconds(50))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(log.asked.isEmpty)
        continuation.finish()
    }

    @Test func cancelWhileAsking() async {
        let started = AsyncStream<Void>.makeStream()
        let run = ListeningRun(sign: { ShazamSignature(sampleCount: $0.count) }, recognize: { _ in
            started.continuation.yield()
            try await Task.sleep(for: .seconds(30))
            return .noMatch(retryMs: nil)
        })
        let task = Task { try await run.run(Self.chunks(seconds: 20)) }
        var it = started.stream.makeAsyncIterator()
        _ = await it.next()
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}

@Suite struct DownsamplerTests {
    /// 48 кГц стерео, тон 1 кГц → 16 кГц моно: втрое меньше кадров, тот же тон (пики отпечатка в своей полосе).
    @Test func fortyEightKStereoBecomesSixteenKMono() throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let downsampler = try Downsampler(from: format)
        var out: [Int16] = []
        var phase = 0
        for _ in 0..<60 {                                  // 60 × 4800 = 6 с
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4800))
            buffer.frameLength = 4800
            for i in 0..<4800 {
                let t = Double(phase + i) / 48_000
                let on = t.truncatingRemainder(dividingBy: 0.5) < 0.12
                let v = on ? Float(0.5 * sin(2 * .pi * 1000 * t)) : 0
                buffer.floatChannelData![0][i] = v
                buffer.floatChannelData![1][i] = v
            }
            phase += 4800
            out += try downsampler.convert(buffer)
        }
        #expect(abs(out.count - 96_000) < 200, "кадров \(out.count)")
        let peak = out.map { abs(Int($0)) }.max() ?? 0
        #expect((14_000...17_500).contains(peak), "пик \(peak)")        // 0,5 полной шкалы
        let signature = SignatureGenerator.signature(of: out)
        #expect(Set(signature.peaks.keys) == [.hz520to1450])
    }

    @Test func clipsAndTruncatesLikeTheReference() {
        let floats: [Float] = [0, 1, -1, 2, -2, 0.5, -0.5]
        let ints = floats.withUnsafeBufferPointer { Downsampler.int16($0) }
        #expect(ints == [0, 32767, -32767, 32767, -32767, 16383, -16383])
    }
}
