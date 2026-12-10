import AVFoundation
import Foundation
import Testing
import Core
@testable import Player

/// План 12: переход по битам на `LocalEngine` — реальный вывод Mac (громкость микшера 0), выход узла снимается
/// `NodeCapture` по кадрам плеера. Постоянные уровни: вход 0,25, уход 0,5 — смесь проверяется формулой до 1e-6.
@Suite(.serialized, .realOutput, .cleansTemp)
struct TransitionEngineTests {
    static let peakHalf = 20 * log10(0.5)          // −6,02 dBFS
    static let peakQuarter = 20 * log10(0.25)      // −12,04 dBFS

    /// События до `.finished(_, nil)`, не дольше seconds.
    func collect(_ engine: LocalEngine, seconds: Double = 6) -> Task<[LocalEngine.Event], Never> {
        let task = Task {
            var events: [LocalEngine.Event] = []
            for await e in engine.events {
                events.append(e)
                if case .finished(_, nil) = e { break }
            }
            return events
        }
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            task.cancel()
        }
        return task
    }

    func library(_ spec: [(String, Double, Float)]) throws -> StoragePaths {
        let paths = StoragePaths(root: TempFiles.url("beats"))
        try paths.createDirectories()
        for (id, seconds, value) in spec { try TransitionFixtures.writeDC(paths, id, seconds: seconds, value: value) }
        return paths
    }

    /// A 1 с (0,5) → B 1 с (0,25): уход 0,5 с, вход 0,1 с, наложение 0,2 с. Кадры плеера: A [0, 24 000), смесь
    /// [24 000, 33 600) = h·(sin·0,25 + cos·0,5), дальше B один до 67 200 (= 24 000 + 48 000 − 4 800).
    @Test func overlapIsTheExactEqualPowerMix() async throws {
        let paths = try library([("a", 1, 0.5), ("b", 1, 0.25)])
        let engine = LocalEngine(processor: nil, outputVolume: 0, log: { _ in })
        let capture = NodeCapture(engine, frames: 70_000)
        let fade = Crossfade(exitSeconds: 0.5, entrySeconds: 0.1, overlapSeconds: 0.2, outgoingRate: 1)
        let listener = collect(engine)
        _ = try await engine.play([TransitionFixtures.item(1, "a", paths: paths, peakDB: Self.peakHalf),
                                   TransitionFixtures.item(2, "b", paths: paths, peakDB: Self.peakQuarter, crossfade: fade)],
                                  from: 0, autoplay: true)
        #expect(await engine.junctionFrames == [1: 24_000])
        let events = await listener.value
        capture.stop()
        #expect(events == [.handoff(token: 1, exitSeconds: 0.5, lengthSeconds: 1.0),
                           .finished(token: 1, next: 2), .finished(token: 2, next: nil)])
        #expect((1_000..<24_000).allSatisfy { capture[$0] == 0.5 })
        for j in 0..<9_600 {
            let (gIn, gOut) = BlendMath.gains(at: Int64(j), length: 9_600)
            let expected = Float(gIn * 0.25 + gOut * 0.5)          // h = 1: худшая сумма 0,559 < 0,989
            #expect(abs(capture[24_000 + j] - expected) < 1e-6, "кадр наложения \(j)")
        }
        #expect((33_600..<67_200).allSatisfy { capture[$0] == 0.25 })
        #expect(await engine.junctionFrames.isEmpty)
    }

    /// Пауза посреди наложения: продолжение — входящий один (смесь была в уже сброшенных буферах).
    @Test func pauseInsideTheOverlapResumesWithTheIncomingAlone() async throws {
        let paths = try library([("a", 1, 0.5), ("b", 2, 0.25)])
        let engine = LocalEngine(processor: nil, outputVolume: 0, log: { _ in })
        let capture = NodeCapture(engine, frames: 100_000)
        let fade = Crossfade(exitSeconds: 0.5, entrySeconds: 0.1, overlapSeconds: 0.4, outgoingRate: 1)
        _ = try await engine.play([TransitionFixtures.item(1, "a", paths: paths, peakDB: Self.peakHalf),
                                   TransitionFixtures.item(2, "b", paths: paths, peakDB: Self.peakQuarter, crossfade: fade)],
                                  from: 0, autoplay: true)
        let deadline = ContinuousClock.now + .seconds(3)
        var at = 0.0
        while ContinuousClock.now < deadline {
            if let p = engine.position(), p.token == 2, p.seconds > 0.15, await engine.plannedTokens == [2] {
                at = p.seconds
                break
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        await engine.pause()
        #expect(at > 0.15 && at < 0.45)                          // встали внутри наложения [0,1; 0,5)
        capture.clear()
        let listener = collect(engine)
        await engine.resume()
        let events = await listener.value
        capture.stop()
        #expect(events.last == .finished(token: 2, next: nil))
        #expect((1_000..<60_000).allSatisfy { capture[$0] == 0.25 })
        #expect(await engine.junctionFrames.isEmpty)
    }

    /// Переход снят до кадра ухода (повтор, ручной порядок): уходящий снова до конца файла, следующий — обычный стык.
    @Test func removedTransitionRestoresTheEnd() async throws {
        let paths = try library([("a", 4, 0.5), ("b", 1, 0.25)])
        let engine = LocalEngine(processor: nil, outputVolume: 0, log: { _ in })
        let capture = NodeCapture(engine, frames: 245_000)
        let fade = Crossfade(exitSeconds: 3, entrySeconds: 0.1, overlapSeconds: 0.2, outgoingRate: 1)
        let listener = collect(engine, seconds: 8)
        let a = TransitionFixtures.item(1, "a", paths: paths, peakDB: Self.peakHalf)
        _ = try await engine.play([a, TransitionFixtures.item(2, "b", paths: paths, peakDB: Self.peakQuarter, crossfade: fade)],
                                  from: 0, autoplay: true)
        #expect(await engine.junctionFrames == [1: 144_000])
        await engine.setUpcoming(after: 1, [TransitionFixtures.item(2, "b", paths: paths, peakDB: Self.peakQuarter)])
        #expect(await engine.junctionFrames.isEmpty)
        #expect(await engine.plannedFades == [nil, nil])
        let events = await listener.value
        capture.stop()
        #expect(events == [.handoff(token: 1, exitSeconds: 3, lengthSeconds: 4),
                           .handoff(token: 1, exitSeconds: nil, lengthSeconds: 4),
                           .finished(token: 1, next: 2), .finished(token: 2, next: nil)])
        #expect((1_000..<192_000).allSatisfy { capture[$0] == 0.5 })
        #expect((192_000..<240_000).allSatisfy { capture[$0] == 0.25 })
    }

    /// Старт за кадром ухода (перемотали дальше): перехода нет, уходящий доигрывает, следующий — с начала.
    @Test func startPastTheExitPlaysToTheEnd() async throws {
        let paths = try library([("a", 1, 0.5), ("b", 1, 0.25)])
        let engine = LocalEngine(processor: nil, outputVolume: 0, log: { _ in })
        let capture = NodeCapture(engine, frames: 60_000)
        let fade = Crossfade(exitSeconds: 0.5, entrySeconds: 0.1, overlapSeconds: 0.2, outgoingRate: 1)
        let listener = collect(engine)
        _ = try await engine.play([TransitionFixtures.item(1, "a", paths: paths, peakDB: Self.peakHalf),
                                   TransitionFixtures.item(2, "b", paths: paths, peakDB: Self.peakQuarter, crossfade: fade)],
                                  from: 0.8, autoplay: true)
        #expect(await engine.junctionFrames.isEmpty)
        #expect(await engine.plannedFades == [nil, fade])
        let events = await listener.value
        capture.stop()
        #expect(events == [.finished(token: 1, next: 2), .finished(token: 2, next: nil)])
        #expect((1_000..<9_600).allSatisfy { capture[$0] == 0.5 })      // A: кадры 38 400…48 000
        #expect((9_600..<57_600).allSatisfy { capture[$0] == 0.25 })    // B целиком, с кадра 0
    }

    /// Подгонка темпа: A 2 с (синус 0,5), уход 1 с, вход 0,1 с, наложение 0,5 с, хвост ×1,05. В наложении звучит хвост
    /// (смесь ≠ одному входящему), после — B один, и B доигрывает ровно до кадра плеера 139 200 (= 48 000 + 96 000 − 4 800).
    @Test func stretchedTailIsMixedAndTheIncomingKeepsItsLength() async throws {
        let paths = try library([("b", 2, 0.25)])
        try TransitionFixtures.writeCAF(paths.musicDir.appending(path: "a.caf"), frames: 96_000) {
            Float(0.5 * sin(2 * .pi * 440 * Double($0) / 48_000))
        }
        let engine = LocalEngine(processor: nil, outputVolume: 0, log: { _ in })
        let capture = NodeCapture(engine, frames: 145_000)
        let fade = Crossfade(exitSeconds: 1, entrySeconds: 0.1, overlapSeconds: 0.5, outgoingRate: 1.05)
        let listener = collect(engine)
        _ = try await engine.play([TransitionFixtures.item(1, "a", paths: paths, peakDB: Self.peakHalf),
                                   TransitionFixtures.item(2, "b", paths: paths, peakDB: Self.peakQuarter, crossfade: fade)],
                                  from: 0, autoplay: true)
        #expect(await engine.junctionFrames == [1: 48_000])
        let events = await listener.value
        capture.stop()
        #expect(events.first == .handoff(token: 1, exitSeconds: 1, lengthSeconds: 2))
        #expect(events.last == .finished(token: 2, next: nil))
        let deviation = (48_000..<60_000).map { j -> Float in
            let (gIn, _) = BlendMath.gains(at: Int64(j - 48_000), length: 24_000)
            return abs(capture[j] - Float(gIn * 0.25))
        }.max()!
        #expect(deviation > 0.1)                                           // хвост слышен
        #expect((72_000..<139_200).allSatisfy { capture[$0] == 0.25 })
        #expect(abs((engine.position()?.duration ?? 0) - 2) < 1e-9)
    }

    /// Поток скачан не целиком: перехода нет (хвост и наложение не должны ждать байт), стык обычный.
    @Test func partialStreamGetsNoTransition() async throws {
        let paths = try library([("a", 1, 0.5)])
        let store = StreamFixtures.store()
        let track = try await StreamFixtures.track(store, id: "yt", length: StreamFixtures.ytLength,
                                                   parts: [(0, StreamFixtures.ytHead)])
        #expect(!track.entry.isComplete)
        let engine = LocalEngine(processor: nil, outputVolume: 0, log: { _ in })
        let fade = Crossfade(exitSeconds: 0.5, entrySeconds: 0.1, overlapSeconds: 0.2, outgoingRate: 1)
        var incoming = LocalEngine.Item(token: 2, trackID: "youtube:yt", stream: track)
        incoming.crossfade = fade
        _ = try await engine.play([TransitionFixtures.item(1, "a", paths: paths, peakDB: Self.peakHalf), incoming],
                                  from: 0, autoplay: true)
        #expect(await engine.junctionFrames.isEmpty)
        #expect(await engine.plannedFades == [nil, fade])
        await engine.stop()
    }

    /// Поток целиком в хранилище — уходящий: обрезка на 0,3 с, хвост — второй читатель записи (TailPin), после
    /// наложения — B один.
    @Test func wholeStreamHandsOffToAFile() async throws {
        let paths = try library([("b", 1, 0.25)])
        let store = StreamFixtures.store()
        let data = StreamFixtures.ffmpeg
        let track = try await StreamFixtures.track(store, id: "ff", length: Int64(data.count), parts: [(0, data)])
        let engine = LocalEngine(processor: nil, outputVolume: 0, log: { _ in })
        let capture = NodeCapture(engine, frames: 65_000)
        let fade = Crossfade(exitSeconds: 0.3, entrySeconds: 0, overlapSeconds: 0.1, outgoingRate: 1)
        let listener = collect(engine)
        _ = try await engine.play([LocalEngine.Item(token: 1, trackID: "youtube:ff", stream: track),
                                   TransitionFixtures.item(2, "b", paths: paths, peakDB: Self.peakQuarter, crossfade: fade)],
                                  from: 0, autoplay: true)
        #expect(await engine.junctionFrames == [1: 14_400])
        let events = await listener.value
        capture.stop()
        guard case .handoff(1, 0.3, let length)? = events.first else {
            Issue.record("первое событие — не уход: \(events)")
            return
        }
        #expect(abs(length - 10) < 0.05)
        #expect(events.suffix(2) == [.finished(token: 1, next: 2), .finished(token: 2, next: nil)])
        #expect((19_200..<62_400).allSatisfy { capture[$0] == 0.25 })     // B [14 400, 62 400), наложение 4 800
    }

    /// TailPin держит запись потока, пока звучит хвост (клиент воспроизведения уходящего уже закрыт, как после
    /// `PlayerEngine.releaseUnneeded`), и отпускает её детерминированно: в конце наложения — входящий ещё играет, —
    /// и при стопе, паузе, «вперёд» и правке очереди посреди наложения. Запись снова свободна для LRU.
    @Test(arguments: ["end", "stop", "pause", "skip", "replace"])
    func tailPinIsReleasedWhenTheOverlapEndsOrIsTornDown(_ teardown: String) async throws {
        let paths = try library([("b", 6, 0.25)])
        let store = StreamFixtures.store()
        let data = StreamFixtures.ffmpeg
        let track = try await StreamFixtures.track(store, id: "ff", length: Int64(data.count), parts: [(0, data)])
        #expect(track.entry.isComplete)
        let engine = LocalEngine(processor: nil, outputVolume: 0, log: { _ in })
        let fade = Crossfade(exitSeconds: 0.3, entrySeconds: 0, overlapSeconds: 3, outgoingRate: 1)
        let b = TransitionFixtures.item(2, "b", paths: paths, peakDB: Self.peakQuarter, crossfade: fade)
        _ = try await engine.play([LocalEngine.Item(token: 1, trackID: "youtube:ff", stream: track), b],
                                  from: 0, autoplay: true)
        #expect(await engine.junctionFrames == [1: 14_400])
        track.close()                                             // как releaseUnneeded после стыка
        #expect(await Self.waitIdle(track.entry, false), "хвост не держит запись")
        switch teardown {
        case "end":
            // Наложение 3 с дочитано, когда B звучит ≈ 1 с (пул ≈ 2 с наперёд); B длиной 6 с ещё играет.
            let deadline = ContinuousClock.now + .seconds(4)
            while ContinuousClock.now < deadline {
                if let p = engine.position(), p.token == 2, p.seconds > 1.5 { break }
                try await Task.sleep(for: .milliseconds(5))
            }
            #expect(await Self.waitIdle(track.entry, true), "запись держится после конца наложения")
            #expect(await engine.plannedTokens == [2])
        case "stop":
            await engine.stop()
            #expect(track.entry.isIdle)
        case "pause":
            await engine.pause()
            #expect(track.entry.isIdle)
        case "skip":
            _ = try await engine.play([TransitionFixtures.item(3, "b", paths: paths, peakDB: Self.peakQuarter)],
                                      from: 0, autoplay: true)
            #expect(track.entry.isIdle)
        default:
            var plain = b
            plain.crossfade = nil
            await engine.setUpcoming(after: 1, [plain])
            #expect(await Self.waitIdle(track.entry, true), "запись держится после правки очереди")
            #expect(await engine.junctionFrames.isEmpty)
        }
        await engine.stop()
        #expect(track.entry.isIdle)
    }

    /// Запись станет (не) свободной — до 2 с: петля записи, открытая клиентом хвоста, кончается сама.
    static func waitIdle(_ entry: ByteEntry, _ idle: Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < deadline {
            if entry.isIdle == idle { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return entry.isIdle == idle
    }
}
