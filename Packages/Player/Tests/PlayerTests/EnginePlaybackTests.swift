import AVFoundation
import Foundation
import Testing
import Core
import Library
@testable import Player

/// Свой движок сохранённых треков (план 10b): реальный вывод Mac, громкость микшера 0 (тихо).
/// По одному: движки в параллель делят один выход и путают тайминги.
@MainActor @Suite(.serialized, .realOutput, .cleansTemp)
struct EnginePlaybackTests {
    func makeLibrary(_ spec: [(String, Double, Double)]) throws -> (StoragePaths, [LibraryTrack]) {
        try EngineFixtures.makeLibrary(spec)
    }

    func makeEngine(_ paths: StoragePaths, processor: EngineProcessor? = nil) -> PlayerEngine {
        let engine = PlayerEngine(paths: paths, savedTracks: .engine(processor, outputVolume: 0))
        engine.nowPlayingSink = { _, _, _ in }
        return engine
    }

    /// Ждать условие не дольше seconds (главный поток свободен: события движка доходят).
    func wait(_ seconds: Double, until condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .milliseconds(Int(seconds * 1_000))
        while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(20)) }
    }

    @Test func upcomingFollowsRepeat() async throws {
        let (paths, tracks) = try makeLibrary([("a", 3, 48_000), ("b", 3, 48_000), ("c", 3, 48_000)])
        let engine = makeEngine(paths)
        await engine.play(tracks, startAt: 0)
        #expect(engine.upcomingIndices(after: 0) == [1, 2])
        #expect(engine.upcomingIndices(after: 2) == [])
        engine.setRepeat(.all)
        #expect(engine.upcomingIndices(after: 2) == [0, 1])
        engine.setRepeat(.one)
        #expect(engine.upcomingIndices(after: 1) == [1, 1])
        engine.pause()
        await engine.settleEngine()
    }

    @Test func advancesWithoutPausesAndStopsAtEnd() async throws {
        let (paths, tracks) = try makeLibrary([("a", 0.6, 48_000), ("b", 0.6, 48_000), ("c", 0.6, 48_000)])
        let engine = makeEngine(paths)
        let started = ContinuousClock.now
        await engine.play(tracks, startAt: 0)
        #expect(engine.current?.id == "a")
        #expect(engine.isPlaying)
        var seen: [String] = []
        await wait(4) {
            if let id = engine.current?.id, seen.last != id { seen.append(id) }
            return !engine.isPlaying
        }
        let elapsed = (ContinuousClock.now - started) / .seconds(1)
        #expect(seen == ["a", "b", "c"])
        #expect(!engine.isPlaying)
        #expect(engine.current?.id == "c")         // как AVQueuePlayer: остаёмся на последнем
        #expect(elapsed < 2.6)                     // 1,8 с звука + старт и события: стыки без пауз
    }

    @Test func nextPreviousPauseResume() async throws {
        let (paths, tracks) = try makeLibrary([("a", 5, 48_000), ("b", 5, 48_000)])
        let engine = makeEngine(paths)
        await engine.play(tracks, startAt: 0)
        engine.next()
        #expect(engine.current?.id == "b")         // экран — сразу
        await engine.settleEngine()
        await wait(1) { engine.elapsedSeconds > 0.3 }
        #expect(engine.current?.id == "b")
        #expect(engine.isPlaying)
        await engine.previous()                    // < 3 с от начала — предыдущий
        await engine.settleEngine()
        #expect(engine.current?.id == "a")
        await wait(1) { engine.elapsedSeconds > 0.5 }
        engine.pause()
        await engine.settleEngine()
        let paused = engine.elapsedSeconds
        #expect(!engine.isPlaying)
        try await Task.sleep(for: .milliseconds(400))
        engine.sync()
        #expect(engine.elapsedSeconds == paused)   // на паузе позиция стоит
        engine.resume()
        await engine.settleEngine()
        engine.sync()
        #expect(engine.isPlaying)
        #expect(engine.elapsedSeconds >= paused - 0.02)
        #expect(engine.elapsedSeconds < paused + 0.3)
        engine.pause()
        await engine.settleEngine()
    }

    @Test func seekIsExactAndImmediate() async throws {
        let (paths, tracks) = try makeLibrary([("a", 5, 48_000)])
        let engine = makeEngine(paths)
        await engine.play(tracks, startAt: 0)
        await engine.seek(to: 3)
        #expect(abs(engine.elapsedSeconds - 3) < 0.1)        // позиция узла уже после перемотки
        #expect(abs((engine.nowPlaying?.durationSeconds ?? 0) - 5) < 0.001)   // длительность по файлу
        engine.pause()
        await engine.seek(to: 1)                             // на паузе — только запомнить
        #expect(engine.elapsedSeconds == 1)
        engine.resume()
        await engine.settleEngine()
        engine.sync()
        #expect(abs(engine.elapsedSeconds - 1) < 0.15)
        engine.pause()
        await engine.settleEngine()
    }

    @Test func missingFileIsSkipped() async throws {
        let (paths, tracks) = try makeLibrary([("a", 0.5, 48_000), ("b", 0.5, 48_000), ("c", 0.5, 48_000)])
        try FileManager.default.removeItem(at: paths.url(forRelativePath: tracks[1].fileRelativePath))
        let engine = makeEngine(paths)
        await engine.play(tracks, startAt: 0)
        await wait(3) { engine.current?.id == "c" }
        #expect(engine.failure == .missingFile(trackID: "b"))
        #expect(engine.current?.id == "c")
        await wait(2) { !engine.isPlaying }
    }

    @Test func repeatOneAndAll() async throws {
        let (paths, tracks) = try makeLibrary([("a", 0.4, 48_000), ("b", 0.4, 48_000)])
        let engine = makeEngine(paths)
        engine.setRepeat(.one)
        await engine.play(tracks, startAt: 0)
        try await Task.sleep(for: .milliseconds(1_000))
        engine.sync()
        #expect(engine.current?.id == "a")
        #expect(engine.isPlaying)
        engine.setRepeat(.all)
        var seen: [String] = []
        await wait(3) {
            if let id = engine.current?.id, seen.last != id { seen.append(id) }
            return seen.count >= 3
        }
        #expect(Array(seen.prefix(3)) == ["a", "b", "a"])
        #expect(engine.isPlaying)
        engine.pause()
        await engine.settleEngine()
    }

    @Test func formatChangeReconnects() async throws {
        let (paths, tracks) = try makeLibrary([("a", 0.5, 48_000), ("b", 0.8, 44_100)])
        let engine = makeEngine(paths)
        await engine.play(tracks, startAt: 0)
        await wait(3) { engine.current?.id == "b" && engine.elapsedSeconds > 0.2 }
        #expect(engine.current?.id == "b")
        #expect(abs((engine.nowPlaying?.durationSeconds ?? 0) - 0.8) < 0.001)
        await wait(2) { !engine.isPlaying }
        #expect(!engine.isPlaying)
    }

    @Test func removingCurrentOnlyTrackStops() async throws {
        let (paths, tracks) = try makeLibrary([("a", 5, 48_000)])
        let engine = makeEngine(paths)
        await engine.play(tracks, startAt: 0)
        await engine.remove(trackID: "a")
        await engine.settleEngine()
        #expect(engine.current == nil)
        #expect(!engine.isPlaying)
    }

    @Test func shuffleKeepsCurrentAndReplansNext() async throws {
        let (paths, tracks) = try makeLibrary([("a", 0.6, 48_000), ("b", 0.6, 48_000), ("c", 0.6, 48_000)])
        let engine = makeEngine(paths)
        engine.shuffler = { $0.reverse() }
        await engine.play(tracks, startAt: 0)
        engine.setShuffle(true)                    // a, затем c, b
        #expect(engine.queue.map(\.id) == ["a", "c", "b"])
        var seen: [String] = []
        await wait(4) {
            if let id = engine.current?.id, seen.last != id { seen.append(id) }
            return !engine.isPlaying
        }
        #expect(seen == ["a", "c", "b"])
    }
}
