import AVFoundation
import Foundation
import Testing
import Core
import Library
@testable import Player

/// План 26: продолжение и скорость подкаста. Трек, выбранный с начала, — с сохранённой позиции (`resumeOffset`);
/// подкаст — выбранная скорость (узел в графе, позиция бежит быстрее часов), песня следом — 1×, узла скорости
/// в графе нет; экран блокировки — со скоростью. Реальный вывод Mac, громкость 0; по одному.
@MainActor @Suite(.serialized, .realOutput, .cleansTemp)
struct PodcastPlaybackTests {
    /// Скорость, которую можно поменять посреди теста (`rateFor` читает её на каждом `sync`).
    @MainActor final class Speed {
        var value: Double
        init(_ value: Double) { self.value = value }
    }

    func makeEngine(_ paths: StoragePaths) -> PlayerEngine {
        let engine = PlayerEngine(paths: paths, savedTracks: .engine(nil, outputVolume: 0))
        engine.nowPlayingSink = { _, _, _ in }
        return engine
    }

    func wait(_ seconds: Double, until condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .milliseconds(Int(seconds * 1_000))
        while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(20)) }
    }

    @Test func podcastStartsFromSavedPositionSongFromZero() async throws {
        let (paths, tracks) = try EngineFixtures.makeLibrary([("talk", 6, 48_000), ("song", 3, 48_000)])
        let engine = makeEngine(paths)
        engine.resumeOffset = { $0.id == "talk" ? 3.5 : nil }
        await engine.play(tracks, startAt: 0)
        #expect(engine.current?.id == "talk")
        #expect(engine.elapsedSeconds >= 3.45 && engine.elapsedSeconds < 4.5, "с 3,5 с, а не с начала")
        // «В начало» — перемотка, не продолжение.
        await engine.seek(to: 0)
        #expect(engine.elapsedSeconds < 0.4)
        // Песня (позиции нет) — с начала.
        await engine.play(tracks, startAt: 1)
        #expect(engine.current?.id == "song")
        #expect(engine.elapsedSeconds < 0.4)
        engine.pause()
        await engine.settleEngine()
    }

    @Test func podcastAtChosenSpeedSongAfterItAtOneX() async throws {
        let (paths, tracks) = try EngineFixtures.makeLibrary([("talk", 2.4, 48_000), ("song", 4, 48_000)])
        let engine = makeEngine(paths)
        var published: [Double] = []
        engine.nowPlayingSink = { _, _, rate in published.append(rate) }
        engine.rateFor = { $0.id == "talk" ? 1.5 : 1 }
        await engine.play(tracks, startAt: 0)
        await engine.settleEngine()
        #expect(engine.playbackRate == 1.5)
        let speed = await engine.local!.speed
        #expect(speed.rate == 1.5 && speed.wired)
        #expect(published.last == 1.5)
        // Позиция — секунды записи: на 1,5× бежит быстрее часов.
        let start = engine.elapsedSeconds
        let clock = ContinuousClock.now
        try await Task.sleep(for: .milliseconds(600))
        engine.sync()
        let wall = (ContinuousClock.now - clock) / .seconds(1)
        let advanced = engine.elapsedSeconds - start
        #expect(advanced > wall * 1.25 && advanced < wall * 1.75, "прошло \(advanced) с записи за \(wall) с")
        // Подкаст доиграл — песня, обратно 1× без узла в графе.
        await wait(4) { engine.current?.id == "song" }
        await engine.settleEngine()
        #expect(engine.current?.id == "song")
        #expect(engine.playbackRate == 1)
        let after = await engine.local!.speed
        #expect(after.rate == 1 && !after.wired)
        #expect(engine.isPlaying)
        #expect(published.last == 1)
        engine.pause()
        await engine.settleEngine()
    }

    @Test func changingSpeedKeepsPosition() async throws {
        let (paths, tracks) = try EngineFixtures.makeLibrary([("talk", 8, 48_000)])
        let engine = makeEngine(paths)
        let speed = Speed(1)
        engine.rateFor = { _ in speed.value }
        await engine.play(tracks, startAt: 0)
        #expect(!(await engine.local!.speed.wired))
        await wait(2) { engine.elapsedSeconds > 0.6 }
        speed.value = 2
        let before = engine.elapsedSeconds
        engine.refreshPlaybackRate()
        await engine.settleEngine()
        engine.sync()
        let fast = await engine.local!.speed
        #expect(fast.rate == 2 && fast.wired)
        #expect(engine.playbackRate == 2)
        #expect(engine.isPlaying)
        #expect(engine.elapsedSeconds >= before - 0.05 && engine.elapsedSeconds < before + 0.6, "с той же точки")
        // Пауза, другая скорость на паузе, продолжение — сразу с новой скоростью.
        engine.pause()
        await engine.settleEngine()
        speed.value = 1
        engine.refreshPlaybackRate()
        await engine.settleEngine()
        #expect(!(await engine.local!.speed.wired))
        #expect(!engine.isPlaying)
        engine.resume()
        await engine.settleEngine()
        #expect(engine.isPlaying)
        engine.pause()
        await engine.settleEngine()
    }

    /// Аварийный путь AVQueuePlayer: позиция — до старта звука, скорость — `defaultRate`/`rate`, тон — timeDomain.
    @Test func queuePlayerResumesAndPlaysAtSpeed() async throws {
        let (paths, tracks) = try EngineFixtures.makeLibrary([("talk", 6, 48_000)], amplitude: 0)
        let engine = PlayerEngine(paths: paths)
        engine.nowPlayingSink = { _, _, _ in }
        engine.resumeOffset = { _ in 2 }
        engine.rateFor = { _ in 1.5 }
        await engine.play(tracks, startAt: 0)
        #expect(abs(engine.elapsedSeconds - 2) < 0.3)
        #expect(engine.playbackRate == 1.5)
        #expect(engine.queuePlayerRates.defaultRate == 1.5)
        #expect(engine.queuePlayerRates.rate == 1.5)
        #expect(engine.currentPlayerItem?.audioTimePitchAlgorithm == .timeDomain)
        engine.pause()
        #expect(engine.queuePlayerRates.rate == 0)
    }
}
