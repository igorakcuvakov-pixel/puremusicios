import AVFoundation
import Foundation
import Testing
import Core
import Library
@testable import Player

/// Аварийный переключатель бэкенда сохранённых треков (план 10b): свой движок или AVQueuePlayer — ровно как до 10b.
/// Переключение действует со следующего `start`; посреди трека очередь пересобирается на другом бэкенде с той же
/// секунды. Файлы — тишина: AVQueuePlayer играет в реальный вывод Mac на полной громкости, движок — с громкостью 0.
@MainActor @Suite(.serialized, .realOutput, .cleansTemp)
struct EngineSwitchTests {
    /// Журнал вызовов фабрики эквалайзера (tap-путь AVQueuePlayer). Ответ nil — эквалайзер выключен.
    @MainActor final class Calls {
        var ids: [String] = []
    }

    func makeLibrary(_ seconds: Double = 4) throws -> (StoragePaths, [LibraryTrack]) {
        try EngineFixtures.makeLibrary([("a", seconds, 48_000), ("b", seconds, 48_000), ("c", seconds, 48_000)],
                                       amplitude: 0)
    }

    func makeEngine(_ paths: StoragePaths, useLocalEngine: Bool, calls: Calls = Calls()) -> PlayerEngine {
        let engine = PlayerEngine(paths: paths, audioMix: { _, _, _, id in
            calls.ids.append(id)
            return nil
        }, savedTracks: .engine(nil, outputVolume: 0), useLocalEngine: useLocalEngine)
        engine.nowPlayingSink = { _, _, _ in }
        return engine
    }

    /// Ждать условие не дольше seconds (главный поток свободен: события движка доходят).
    func wait(_ seconds: Double, until condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .milliseconds(Int(seconds * 1_000))
        while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(20)) }
    }

    enum Backend: Equatable {
        case queuePlayer, engine, none, both
    }

    /// Кто держит трек: AVQueuePlayer (есть элемент) или движок (в нём план). Команды движку — уже исполнены.
    func backend(_ engine: PlayerEngine) async -> Backend {
        await engine.settleEngine()
        let planned = await engine.local?.plannedTokens ?? []
        switch (engine.currentPlayerItem != nil, !planned.isEmpty) {
        case (true, false): return .queuePlayer
        case (false, true): return .engine
        case (false, false): return .none
        case (true, true): return .both
        }
    }

    /// Выключен — вся очередь в AVQueuePlayer через tap-фабрику, движок не тронут; включён — движок, фабрики нет.
    @Test(arguments: [false, true])
    func savedTracksFollowTheSwitch(useLocalEngine: Bool) async throws {
        let (paths, tracks) = try makeLibrary()
        let calls = Calls()
        let engine = makeEngine(paths, useLocalEngine: useLocalEngine, calls: calls)
        #expect(engine.useLocalEngine == useLocalEngine)
        await engine.play(tracks, startAt: 0)
        #expect(engine.current?.id == "a")
        #expect(engine.isPlaying)
        if useLocalEngine {
            #expect(await backend(engine) == .engine)
            #expect(await engine.local?.plannedTokens.count == 3)        // текущий и два следующих
            #expect(engine.playerQueueIDs.isEmpty)
            #expect(calls.ids.isEmpty)                                   // tap-фабрика движку не нужна
            #expect(await engine.reloadAudioMix() == .live)              // эквалайзер — внутри узла, без пересборки
        } else {
            #expect(await backend(engine) == .queuePlayer)
            await wait(3) { engine.playerQueueIDs == ["a", "b", "c"] }
            #expect(engine.playerQueueIDs == ["a", "b", "c"])           // как до 10b: вся очередь в AVQueuePlayer
            #expect(calls.ids == ["a", "b", "c"])                       // tap-путь: фабрика на каждый элемент
            #expect(await engine.reloadAudioMix() == .rebuilt)           // смена эквалайзера — пересборка, как раньше
        }
        engine.next()
        await engine.settleEngine()
        await wait(2) { engine.current?.id == "b" && engine.isPlaying }
        #expect(engine.current?.id == "b")
        #expect(await backend(engine) == (useLocalEngine ? .engine : .queuePlayer))
        engine.pause()
        await engine.settleEngine()
    }

    /// Переключили посреди трека — тот же трек с той же секунды на другом бэкенде, и играет дальше.
    @Test(arguments: [false, true])
    func flipWhilePlayingContinuesFromSamePoint(startOnEngine: Bool) async throws {
        let (paths, tracks) = try makeLibrary()
        let engine = makeEngine(paths, useLocalEngine: startOnEngine)
        await engine.play(tracks, startAt: 0)
        await engine.seek(to: 2)
        engine.sync()
        let before = engine.elapsedSeconds
        #expect(abs(before - 2) < 0.2)
        await engine.setUseLocalEngine(!startOnEngine)
        #expect(engine.useLocalEngine == !startOnEngine)
        #expect(await backend(engine) == (startOnEngine ? .queuePlayer : .engine))
        #expect(engine.current?.id == "a")
        #expect(engine.isPlaying)
        engine.sync()
        #expect(abs(engine.elapsedSeconds - before) < 0.3)              // та же секунда на другом бэкенде
        try await Task.sleep(for: .milliseconds(400))
        engine.sync()
        #expect(engine.elapsedSeconds > before + 0.15)                  // и играет дальше
        #expect(engine.isPlaying)
        engine.pause()
        await engine.settleEngine()
    }

    /// Переключили на паузе — пауза остаётся паузой на той же секунде; «играть» — уже на другом бэкенде.
    @Test(arguments: [false, true])
    func flipWhilePausedStaysPausedAtSamePoint(startOnEngine: Bool) async throws {
        let (paths, tracks) = try makeLibrary()
        let engine = makeEngine(paths, useLocalEngine: startOnEngine)
        await engine.play(tracks, startAt: 1)
        await engine.seek(to: 1.5)
        engine.pause()
        await engine.settleEngine()
        let paused = engine.elapsedSeconds
        #expect(abs(paused - 1.5) < 0.2)
        await engine.setUseLocalEngine(!startOnEngine)
        #expect(await backend(engine) == (startOnEngine ? .queuePlayer : .engine))
        #expect(!engine.isPlaying)
        #expect(engine.current?.id == "b")
        #expect(abs(engine.elapsedSeconds - paused) < 0.05)
        engine.resume()
        await engine.settleEngine()
        try await Task.sleep(for: .milliseconds(250))
        engine.sync()
        #expect(engine.isPlaying)
        #expect(engine.current?.id == "b")
        #expect(engine.elapsedSeconds > paused)                         // продолжил с той же секунды
        #expect(engine.elapsedSeconds < paused + 0.45)
        #expect(await backend(engine) == (startOnEngine ? .queuePlayer : .engine))
        engine.pause()
        await engine.settleEngine()
    }

    /// «Играть», пока движок собирает очередь на паузе (удалили текущий на паузе): движок догоняет намерение —
    /// играет, а не стоит молча при «играет» на экране.
    @Test func resumeWhileEngineStartsPausedPlays() async throws {
        let (paths, tracks) = try makeLibrary()
        let engine = makeEngine(paths, useLocalEngine: true)
        await engine.play(tracks, startAt: 0)
        engine.pause()
        await engine.settleEngine()
        let removal = Task { await engine.remove(trackID: "a") }    // b собирается на паузе (autoplay: false)
        await Task.yield()
        engine.resume()                                              // пока собирается
        await removal.value
        await engine.settleEngine()
        try await Task.sleep(for: .milliseconds(400))
        engine.sync()
        #expect(engine.current?.id == "b")
        #expect(engine.isPlaying)
        #expect(engine.elapsedSeconds > 0.15)                         // звук идёт: позиция узла растёт
        engine.pause()
        await engine.settleEngine()
    }

    /// Ничего не играет — меняется только выбор, он подействует на следующий `play`. Без движка (`.queuePlayer`) —
    /// всегда AVQueuePlayer, что бы ни выбрали.
    @Test func flipWhileIdleAppliesToNextPlay() async throws {
        let (paths, tracks) = try makeLibrary()
        let engine = makeEngine(paths, useLocalEngine: true)
        await engine.setUseLocalEngine(false)
        #expect(await backend(engine) == .none)
        await engine.play(tracks, startAt: 0)
        #expect(await backend(engine) == .queuePlayer)
        engine.pause()
        let plain = PlayerEngine(paths: paths)
        plain.nowPlayingSink = { _, _, _ in }
        #expect(plain.local == nil)
        await plain.setUseLocalEngine(true)
        await plain.play(tracks, startAt: 0)
        #expect(await backend(plain) == .queuePlayer)
        plain.pause()
    }

    /// Поток переключатель не трогает (он всегда на AVQueuePlayer); следующий `play` — уже по новому выбору.
    @Test func flipDuringStreamLeavesStream() async throws {
        let (paths, tracks) = try makeLibrary()
        let engine = makeEngine(paths, useLocalEngine: true)
        await engine.play(tracks, startAt: 0)
        #expect(await backend(engine) == .engine)
        let stream = StreamItem(id: "youtube:silence", title: "Тишина", artist: nil, durationSeconds: 4,
                                url: paths.url(forRelativePath: tracks[2].fileRelativePath), artworkURL: nil)
        await engine.playStream(stream)
        let item = try #require(engine.currentPlayerItem)
        #expect(await engine.local?.plannedTokens == [])                // движок остановлен
        await engine.setUseLocalEngine(false)
        #expect(engine.currentPlayerItem === item)                       // поток не пересобран
        #expect(engine.nowPlaying?.isStream == true)
        #expect(engine.isPlaying)
        await engine.setUseLocalEngine(true)
        #expect(engine.currentPlayerItem === item)
        await engine.play(tracks, startAt: 1)
        #expect(await backend(engine) == .engine)
        #expect(engine.current?.id == "b")
        engine.pause()
        await engine.settleEngine()
    }
}
