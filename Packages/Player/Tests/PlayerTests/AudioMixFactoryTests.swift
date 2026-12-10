import AVFoundation
import Foundation
import Testing
import Core
import Library
@testable import Player

/// Фабрика AVAudioMix (план 10): Player не знает про эквалайзер, только зовёт фабрику.
@MainActor
@Suite(.cleansTemp)
struct AudioMixFactoryTests {
    struct Failure: Error {}

    final class Calls {
        var items: [(id: String, gainDB: Double, peakDB: Double?)] = []
        /// Эквалайзер включён: выключенный — фабрика отвечает nil.
        var enabled = true

        /// Микс фабрики. `AVPlayerItem.audioMix` отдаёт копию, поэтому не по ссылке: у микса фабрики нет рампы громкости,
        /// у `setVolume`-микса плеера — есть.
        func made(_ mix: AVAudioMix?) -> Bool {
            guard let parameters = mix?.inputParameters.first else { return false }
            var volume: Float = 0
            return !parameters.getVolumeRamp(for: .zero, startVolume: &volume, endVolume: nil, timeRange: nil)
        }
    }

    /// Фабрика, которая помнит вызовы и отдаёт пустой AVAudioMix (или бросает, или nil при выключенном).
    func factory(_ calls: Calls, fails: Bool = false) -> PlayerEngine.AudioMixFactory {
        { track, gainDB, peakDB, itemID in
            calls.items.append((itemID, gainDB, peakDB))
            if fails { throw Failure() }
            guard calls.enabled else { return nil }
            let parameters = AVMutableAudioMixInputParameters(track: track)
            let mix = AVMutableAudioMix()
            mix.inputParameters = [parameters]
            return mix
        }
    }

    func volume(of item: AVPlayerItem) throws -> Float {
        let parameters = try #require(item.audioMix?.inputParameters.first)
        var volume: Float = 0
        _ = parameters.getVolumeRamp(for: .zero, startVolume: &volume, endVolume: nil, timeRange: nil)
        return volume
    }

    @Test func factoryBuildsEveryItemEvenAtZeroGain() async throws {
        let (paths, tracks) = try PlayerEngineTests().makeLibrary()
        let calls = Calls()
        let engine = PlayerEngine(paths: paths, audioMix: factory(calls))
        var loud = tracks[1]
        loud.gainDB = 0
        var measured = tracks[0]
        measured.peakDB = -0.3
        let quiet = try await engine.makeItem(measured)
        let plain = try await engine.makeItem(loud)
        #expect(quiet.audioMix != nil && plain.audioMix != nil)         // без фабрики у gain 0 микса не было
        #expect(calls.items.map(\.id) == ["a", "b"])
        #expect(calls.items.map(\.gainDB) == [-5.1, 0])
        #expect(calls.items.map(\.peakDB) == [-0.3, nil])               // пик файла — запас для авто-громкости
    }

    /// Баг «в машине тише», подозрение (c): громкость трека с эквалайзером применяется один раз — её несёт только tap
    /// (фабрике передан gainDB), у элемента нет второй громкости `setVolume`.
    @Test func trackGainIsAppliedOnceWithEqualizer() async throws {
        let (paths, tracks) = try PlayerEngineTests().makeLibrary()
        let calls = Calls()
        let engine = PlayerEngine(paths: paths, audioMix: factory(calls))
        let item = try await engine.makeItem(tracks[0])                 // gainDB −5,1
        let parameters = try #require(item.audioMix?.inputParameters)
        #expect(parameters.count == 1)
        var volume: Float = 0
        #expect(!parameters[0].getVolumeRamp(for: .zero, startVolume: &volume, endVolume: nil, timeRange: nil))
        #expect(calls.items.map(\.gainDB) == [-5.1])
    }

    /// Фабрика бросила → старая громкость setVolume, строка в DebugLog, элемент играет.
    @Test func failingFactoryFallsBackToVolume() async throws {
        let (paths, tracks) = try PlayerEngineTests().makeLibrary()
        let engine = PlayerEngine(paths: paths, audioMix: factory(Calls(), fails: true))
        let item = try await engine.makeItem(tracks[0])
        #expect(abs(try volume(of: item) - 0.556) <= 0.001)
        let log = try String(contentsOf: DebugLog.fileURL(paths: paths), encoding: .utf8)
        #expect(log.contains("eq: Failure() track a"))
        var loud = tracks[1]
        loud.gainDB = 0
        #expect(try await engine.makeItem(loud).audioMix == nil)
    }

    /// Эквалайзер выключен (фабрика — nil): элемент как без эквалайзера — у gain 0 микса нет вовсе, у −5,1 —
    /// только `setVolume`. Склейка AVQueuePlayer та же, что до плана 10.
    @Test func disabledFactoryLeavesItemsWithoutTap() async throws {
        let (paths, tracks) = try PlayerEngineTests().makeLibrary()
        let calls = Calls()
        calls.enabled = false
        let engine = PlayerEngine(paths: paths, audioMix: factory(calls))
        var loud = tracks[1]
        loud.gainDB = 0
        let quiet = try await engine.makeItem(tracks[0])
        let plain = try await engine.makeItem(loud)
        #expect(calls.items.map(\.id) == ["a", "b"])                    // фабрику спросили, она отказалась
        #expect(plain.audioMix == nil)
        #expect(!calls.made(quiet.audioMix))
        #expect(abs(try volume(of: quiet) - 0.556) <= 0.001)
    }

    /// Остановка (удалён единственный трек): у снятого элемента audioMix = nil не раньше чем через 1 с.
    @Test func retiredItemsDropMixAfterOneSecond() async throws {
        let (paths, tracks) = try PlayerEngineTests().makeLibrary()
        let engine = PlayerEngine(paths: paths, audioMix: factory(Calls()))
        await engine.play([tracks[0]], startAt: 0)
        let item = try #require(engine.currentPlayerItem)
        #expect(item.audioMix != nil)
        await engine.remove(trackID: "a")
        #expect(engine.currentPlayerItem == nil)
        try await Task.sleep(for: .milliseconds(500))
        #expect(item.audioMix != nil)
        let start = ContinuousClock.now
        while item.audioMix != nil, ContinuousClock.now - start < .seconds(3) {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(item.audioMix == nil)
    }

    /// «Вперёд»: прежний элемент отпускается, следующий — нет.
    @Test func nextRetiresPreviousItemOnly() async throws {
        let (paths, tracks) = try PlayerEngineTests().makeLibrary()
        let engine = PlayerEngine(paths: paths, audioMix: factory(Calls()))
        await engine.play(tracks, startAt: 0)
        let first = try #require(engine.currentPlayerItem)
        engine.next()
        let second = try #require(engine.currentPlayerItem)
        #expect(first !== second)
        // Не раньше 1 с; ждём до 3 с: под параллельными тестами главный поток бывает занят.
        let start = ContinuousClock.now
        while first.audioMix != nil, ContinuousClock.now - start < .seconds(3) {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(ContinuousClock.now - start >= TapReleaser.delay)
        #expect(first.audioMix == nil)
        #expect(second.audioMix != nil)
        engine.pause()
    }

    /// Выключили эквалайзер на паузе посреди трека: текущий трек пересобран без микса фабрики с той же секунды,
    /// очередь та же, пауза осталась паузой; включили — снова микс фабрики, позиция та же.
    @Test func reloadOnPauseKeepsTrackPositionAndQueue() async throws {
        let (paths, tracks) = try PlayerEngineTests().makeLibrary()
        let calls = Calls()
        let engine = PlayerEngine(paths: paths, audioMix: factory(calls))
        await engine.play(tracks, startAt: 0)
        try await waitUntil { engine.playerQueueIDs == ["a", "b"] }
        engine.pause()
        await engine.seek(to: 3)
        let tapped = try #require(engine.currentPlayerItem)
        #expect(calls.made(tapped.audioMix))

        calls.enabled = false
        await engine.reloadAudioMix()
        let plain = try #require(engine.currentPlayerItem)
        #expect(plain !== tapped)
        #expect(engine.current?.id == "a")
        #expect(!engine.isPlaying)
        #expect(abs(plain.currentTime().seconds - 3) < 0.3)
        #expect(abs(engine.elapsedSeconds - 3) < 0.3)
        #expect(!calls.made(plain.audioMix))
        #expect(abs(try volume(of: plain) - 0.556) <= 0.001)            // громкость трека осталась
        try await waitUntil { engine.playerQueueIDs == ["a", "b"] }
        let start = ContinuousClock.now
        while tapped.audioMix != nil, ContinuousClock.now - start < .seconds(3) {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(tapped.audioMix == nil)                                  // прежний элемент отпустил tap

        calls.enabled = true
        await engine.reloadAudioMix()
        let again = try #require(engine.currentPlayerItem)
        #expect(again !== plain)
        #expect(calls.made(again.audioMix))
        #expect(abs(again.currentTime().seconds - 3) < 0.3)
        #expect(!engine.isPlaying)
        try await waitUntil { engine.playerQueueIDs == ["a", "b"] }
    }

    /// Пересборка во время игры: играет дальше с той же секунды, без возврата к началу.
    @Test func reloadWhilePlayingContinuesFromPosition() async throws {
        let (paths, tracks) = try PlayerEngineTests().makeLibrary()
        let calls = Calls()
        let engine = PlayerEngine(paths: paths, audioMix: factory(calls))
        await engine.play(tracks, startAt: 0)
        await engine.seek(to: 5)
        calls.enabled = false
        await engine.reloadAudioMix()
        #expect(engine.current?.id == "a")
        #expect(engine.isPlaying)
        let t = try #require(engine.currentPlayerItem).currentTime().seconds
        #expect(t >= 4.7 && t < 6.5)
        #expect(!calls.made(engine.currentPlayerItem?.audioMix))
        engine.pause()
    }

    /// Сборка элемента, которая ждёт, пока тест её отпустит: гонки пересборок без `Task.yield()` (M18a).
    @MainActor final class Gate {
        private var waiting: [CheckedContinuation<Void, Never>] = []
        private var open = false
        private(set) var blocked = 0

        func pass() async {
            guard !open else { return }
            blocked += 1
            await withCheckedContinuation { waiting.append($0) }
        }

        func release() {
            open = true
            waiting.forEach { $0.resume() }
            waiting = []
        }
    }

    /// Пересборка, пока первый элемент ещё собирается (сборка стоит на шве): тот же трек, без потери очереди.
    @Test func reloadDuringStartKeepsTrack() async throws {
        let (paths, tracks) = try PlayerEngineTests().makeLibrary()
        let calls = Calls()
        let engine = PlayerEngine(paths: paths, audioMix: factory(calls))
        let gate = Gate()
        engine.itemHook = { _ in await gate.pass() }
        let play = Task { await engine.play(tracks, startAt: 1) }
        try await waitUntil { gate.blocked == 1 }                       // первый start ждёт makeItem
        calls.enabled = false
        let reload = Task { await engine.reloadAudioMix() }
        try await waitUntil { gate.blocked == 2 }                       // пересборка застала его недособранным
        gate.release()
        await play.value
        #expect(await reload.value == .rebuilt)
        try await waitUntil { engine.currentPlayerItem != nil }
        #expect(engine.current?.id == "b")
        #expect(engine.queue.map(\.id) == ["a", "b"])
        #expect(!calls.made(engine.currentPlayerItem?.audioMix))
        engine.pause()
    }

    /// Два переключения подряд: вторая пересборка застаёт первую на шве сборки — позиция не теряется.
    @Test func rapidDoubleReloadKeepsPosition() async throws {
        let (paths, tracks) = try PlayerEngineTests().makeLibrary()
        let calls = Calls()
        let engine = PlayerEngine(paths: paths, audioMix: factory(calls))
        await engine.play(tracks, startAt: 0)
        engine.pause()
        await engine.seek(to: 3)
        let gate = Gate()
        engine.itemHook = { _ in await gate.pass() }
        calls.enabled = false
        let first = Task { _ = await engine.reloadAudioMix() }
        try await waitUntil { gate.blocked == 1 }
        calls.enabled = true
        let second = Task { _ = await engine.reloadAudioMix() }
        try await waitUntil { gate.blocked == 2 }
        gate.release()
        await first.value
        await second.value
        let item = try #require(engine.currentPlayerItem)
        #expect(engine.current?.id == "a")
        #expect(calls.made(item.audioMix))
        #expect(abs(item.currentTime().seconds - 3) < 0.3)
        #expect(!engine.isPlaying)
    }

    /// I1: поток при переключении эквалайзера не пересобирается — тот же элемент, та же позиция, сеть не трогается.
    /// Микс (tap) остаётся: выключенный эквалайзер публикует ему тождество.
    @Test func streamIsNeverRebuiltOnToggle() async throws {
        let (paths, _) = try PlayerEngineTests().makeLibrary()
        let calls = Calls()
        let engine = PlayerEngine(paths: paths, audioMix: factory(calls), streamAudioMix: factory(calls))
        await engine.playStream(StreamPlaybackTests.item(artworkURL: nil))
        let tapped = try #require(engine.currentPlayerItem)
        #expect(calls.made(tapped.audioMix))
        #expect(calls.items.last?.gainDB == 0)
        let asked = calls.items.count
        engine.pause()
        await engine.seek(to: 4)
        calls.enabled = false
        #expect(await engine.reloadAudioMix() == .streamKept(hasMix: true))
        #expect(engine.currentPlayerItem === tapped)
        #expect(calls.made(tapped.audioMix))
        #expect(calls.items.count == asked)                              // фабрику не спрашивали заново
        #expect(engine.nowPlaying?.isStream == true)
        #expect(!engine.isPlaying)
        #expect(abs(tapped.currentTime().seconds - 4) < 0.3)
    }

    /// I1: поток собран без микса (эквалайзер был выключен) — включение не пересобирает его, а действует со следующего.
    @Test func streamWithoutMixWaitsForNextItem() async throws {
        let (paths, _) = try PlayerEngineTests().makeLibrary()
        let calls = Calls()
        calls.enabled = false
        let engine = PlayerEngine(paths: paths, audioMix: factory(calls), streamAudioMix: factory(calls))
        await engine.playStream(StreamPlaybackTests.item(artworkURL: nil))
        let plain = try #require(engine.currentPlayerItem)
        #expect(plain.audioMix == nil)
        calls.enabled = true
        #expect(await engine.reloadAudioMix() == .streamKept(hasMix: false))
        #expect(engine.currentPlayerItem === plain)
        #expect(plain.audioMix == nil)
        await engine.playStream(StreamPlaybackTests.item(artworkURL: nil))   // следующий поток
        #expect(calls.made(engine.currentPlayerItem?.audioMix))
        engine.pause()
    }

    /// M9: пересборка на паузе (переключатель эквалайзера) не активирует аудиосессию — чужой звук не глохнет.
    @Test func pausedReloadDoesNotActivateSession() async throws {
        let (paths, tracks) = try PlayerEngineTests().makeLibrary()
        let calls = Calls()
        let engine = PlayerEngine(paths: paths, audioMix: factory(calls))
        var activations = 0
        engine.sessionActivator = { activations += 1 }
        await engine.play(tracks, startAt: 0)
        #expect(activations == 1)
        engine.pause()
        await engine.seek(to: 2)     // пользователь на паузе посреди трека (ответ AVPlayer на play() уже пришёл)
        #expect(!engine.isPlaying)
        calls.enabled = false
        #expect(await engine.reloadAudioMix() == .rebuilt)
        #expect(activations == 1)
        #expect(!engine.isPlaying)
        engine.resume()
        #expect(activations == 2)
        engine.pause()
    }

    /// M10: микс не нужен (эквалайзер выключен) — фабрику не спрашивают и дорожки ради неё не грузят;
    /// громкость трека −5,1 — по-прежнему `setVolume`.
    @Test func unwantedMixSkipsFactory() async throws {
        let (paths, tracks) = try PlayerEngineTests().makeLibrary()
        let calls = Calls()
        let engine = PlayerEngine(paths: paths, audioMix: factory(calls), wantsAudioMix: { false })
        var loud = tracks[1]
        loud.gainDB = 0
        let quiet = try await engine.makeItem(tracks[0])
        let plain = try await engine.makeItem(loud)
        #expect(calls.items.isEmpty)
        #expect(plain.audioMix == nil)
        #expect(abs(try volume(of: quiet) - 0.556) <= 0.001)
    }

    /// M18e: пересборка при перемешивании и при повторе одного — порядок, режимы и трек на месте.
    @Test func reloadKeepsShuffleAndRepeatOne() async throws {
        let (paths, tracks) = try PlayerEngineTests().makeLibrary()
        let calls = Calls()
        let engine = PlayerEngine(paths: paths, audioMix: factory(calls))
        engine.shuffler = { $0.reverse() }
        engine.setShuffle(true)
        engine.setRepeat(.one)
        await engine.play(tracks, startAt: 1)
        #expect(engine.queue.map(\.id) == ["b", "a"])
        engine.pause()
        await engine.seek(to: 2)
        calls.enabled = false
        await engine.reloadAudioMix()
        #expect(engine.queue.map(\.id) == ["b", "a"])
        #expect(engine.current?.id == "b")
        #expect(engine.isShuffled && engine.repeatMode == .one)
        #expect(abs(engine.elapsedSeconds - 2) < 0.3)
        try await waitUntil { engine.playerQueueIDs == ["b", "a"] }
        #expect(!calls.made(engine.currentPlayerItem?.audioMix))
    }

    func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            guard ContinuousClock.now < deadline else { Issue.record("не дождались"); return }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
