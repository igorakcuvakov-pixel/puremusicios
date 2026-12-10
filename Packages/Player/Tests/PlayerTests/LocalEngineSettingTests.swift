import Foundation
import Observation
import Testing
import Core
import Library
@testable import Player

/// «Новый движок» в «Настройках» (план 10b): настройка наблюдаемая (как `SettingsStore`), плеер следует за ней —
/// первое значение сразу, дальше каждое изменение; посреди трека — тот же трек с той же секунды на другом бэкенде.
@MainActor @Suite(.serialized, .realOutput, .cleansTemp)
struct LocalEngineSettingTests {
    let switching = EngineSwitchTests()

    /// Как `SettingsStore[.localEngine]`: наблюдаемое значение, по умолчанию — включён.
    @MainActor @Observable final class FakeSettings {
        var localEngine = true
    }

    func makeEngine(_ paths: StoragePaths, settings: FakeSettings) -> PlayerEngine {
        // Как в приложении: стартовое значение — из настройки, дальше — `follow`.
        let engine = PlayerEngine(paths: paths, savedTracks: .engine(nil, outputVolume: 0),
                                  useLocalEngine: settings.localEngine)
        engine.nowPlayingSink = { _, _, _ in }
        return engine
    }

    /// По умолчанию включён — сохранённые треки на своём движке; выключили посреди трека — тот же трек, та же секунда,
    /// уже AVQueuePlayer; включили — снова движок.
    @Test func toggleSelectsTheBackendMidTrack() async throws {
        guard #available(macOS 26, *) else { return }                     // Observations — с macOS 26
        let (paths, tracks) = try switching.makeLibrary(6)
        let settings = FakeSettings()
        let engine = makeEngine(paths, settings: settings)
        let following = engine.follow(useLocalEngine: { settings.localEngine })
        defer { following.cancel() }
        await engine.play(tracks, startAt: 0)
        #expect(engine.useLocalEngine)
        #expect(await switching.backend(engine) == .engine)
        await switching.wait(3) { engine.elapsedSeconds > 1 }
        let before = engine.elapsedSeconds
        settings.localEngine = false
        await switching.wait(3) { !engine.useLocalEngine && engine.currentPlayerItem != nil }
        #expect(!engine.useLocalEngine)
        #expect(await switching.backend(engine) == .queuePlayer)
        #expect(engine.current?.id == "a")
        #expect(abs(engine.elapsedSeconds - before) < 0.5)
        #expect(engine.isPlaying)
        settings.localEngine = true
        await switching.wait(3) { engine.useLocalEngine && engine.currentPlayerItem == nil }
        #expect(await switching.backend(engine) == .engine)
        #expect(engine.current?.id == "a")
        engine.pause()
        await engine.settleEngine()
    }

    /// Выключен ещё до старта — очередь сразу на AVQueuePlayer, движок не тронут.
    @Test func switchedOffBeforePlaybackUsesTheQueuePlayer() async throws {
        guard #available(macOS 26, *) else { return }
        let (paths, tracks) = try switching.makeLibrary()
        let settings = FakeSettings()
        settings.localEngine = false
        let engine = makeEngine(paths, settings: settings)
        let following = engine.follow(useLocalEngine: { settings.localEngine })
        defer { following.cancel() }
        await engine.play(tracks, startAt: 0)
        #expect(!engine.useLocalEngine)
        #expect(await switching.backend(engine) == .queuePlayer)
        engine.pause()
        await engine.settleEngine()
    }
}
