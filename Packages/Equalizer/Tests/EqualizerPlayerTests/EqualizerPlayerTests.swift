import AVFoundation
import CEQ
import Core
import Equalizer
import Foundation
import Library
import Packer
import Player
import Testing

/// Хост-тест §7.3: PlayerEngine с фабрикой EQ на трёх CAF, нарезанных из одного непрерывного свипа.
@MainActor
@Suite(.cleansTemp)
struct EqualizerPlayerTests {
    func makeLibrary() throws -> (StoragePaths, [LibraryTrack]) {
        let paths = StoragePaths(root: TempFiles.url("eqp"))
        try paths.createDirectories()
        let sweep = DiagnosticSignals.sweep(seconds: 9, from: 40, to: 8_000)
        let third = sweep.count / 3
        var tracks: [LibraryTrack] = []
        for (i, id) in ["s1", "s2", "s3"].enumerated() {
            let part = Array(sweep[(i * third)..<((i + 1) * third)])
            try DiagnosticSignals.writeWAV(channels: [part, part], to: paths.musicDir.appending(path: "\(id).caf"))
            tracks.append(LibraryTrack(id: id, title: "Свип \(i + 1)", artistName: "Тест", albumTitle: "Свип",
                                       durationMs: 3_000, gainDB: -5.1, createdAt: "2026-12-06T20:00:00Z",
                                       provider: .youtube, providerID: id, fileRelativePath: "Music/\(id).caf",
                                       codec: .aac, kbps: 1_536, sizeBytes: 1_152_000, coverSHA256: nil, coverTintHex: nil))
        }
        return (paths, tracks)
    }

    func makeController(_ paths: StoragePaths) -> EQController {
        EQController(paths: paths, log: { _ in },
                     output: RouteOutput(portType: "Speaker", portName: "Mac", uid: "mac"), volume: 0.5)
    }

    /// Ждать, пока TapReleaser отпустит tap (через 1 с после снятия), не дольше 3 с.
    func waitForLiveTaps(_ eq: EQController, _ count: Int32) async throws {
        let start = ContinuousClock.now
        while eq.engine.status.live_taps != count, ContinuousClock.now - start < .seconds(3) {
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    @Test func queueWithEqualizerTaps() async throws {
        let (paths, tracks) = try makeLibrary()
        let eq = makeController(paths)
        eq.seedExampleA()
        let engine = PlayerEngine(paths: paths, audioMix: eq.audioMixFactory)
        await engine.play(tracks, startAt: 0)
        #expect(engine.queue.map(\.id) == ["s1", "s2", "s3"])
        #expect(engine.current?.id == "s1")
        #expect(eq.engine.status.live_taps == 3)                      // по tap на элемент очереди
        #expect(eq.failedItems.isEmpty)
        engine.next()
        #expect(engine.current?.id == "s2")
        for track in tracks { await engine.remove(trackID: track.id) }
        #expect(engine.current == nil)
        try await waitForLiveTaps(eq, 0)
        #expect(eq.engine.status.live_taps == 0)                      // TapReleaser отпустил все tap
    }

    /// Выключенный эквалайзер: ни одного tap — стыки играют, как до плана 10 (tap даёт ≈ 0,4 с паузы, S10.1 M3).
    @Test func disabledEqualizerQueueHasNoTaps() async throws {
        let (paths, tracks) = try makeLibrary()
        let eq = makeController(paths)
        eq.seedExampleA()
        eq.setEnabled(false)
        let engine = PlayerEngine(paths: paths, audioMix: eq.audioMixFactory)
        await engine.play(tracks, startAt: 0)
        #expect(engine.current?.id == "s1")
        #expect(eq.engine.status.live_taps == 0)
        #expect(eq.failedItems.isEmpty)
        #expect(eq.statusText(nowPlayingID: "s1", isStream: false) == nil)
        engine.pause()
    }

    /// Переключатель посреди трека: выключили — текущий трек с той же секунды без tap, все tap отпущены;
    /// включили — снова tap у всей очереди, позиция та же, пауза осталась паузой.
    @Test func togglingRebuildsQueueAtSamePosition() async throws {
        let (paths, tracks) = try makeLibrary()
        let eq = makeController(paths)
        eq.seedExampleA()
        let engine = PlayerEngine(paths: paths, audioMix: eq.audioMixFactory)
        var toggles: [Bool] = []
        eq.onTapNeedChange = { toggles.append($0) }
        await engine.play(tracks, startAt: 0)
        #expect(eq.engine.status.live_taps == 3)
        engine.pause()
        await engine.seek(to: 1)

        eq.setEnabled(false)
        eq.setEnabled(false)                                         // то же значение — не повод пересобирать
        #expect(toggles == [false])
        #expect(await engine.reloadAudioMix() == .rebuilt)
        #expect(engine.current?.id == "s1")
        #expect(engine.queue.map(\.id) == ["s1", "s2", "s3"])
        #expect(!engine.isPlaying)
        #expect(abs(engine.elapsedSeconds - 1) < 0.2)
        try await waitForLiveTaps(eq, 0)
        #expect(eq.engine.status.live_taps == 0)

        eq.setEnabled(true)
        #expect(toggles == [false, true])
        #expect(await engine.reloadAudioMix() == .rebuilt)
        #expect(engine.current?.id == "s1")
        #expect(eq.engine.status.live_taps == 3)
        #expect(!engine.isPlaying)
        #expect(abs(engine.elapsedSeconds - 1) < 0.2)
        for track in tracks { await engine.remove(trackID: track.id) }
        try await waitForLiveTaps(eq, 0)
        #expect(eq.engine.status.live_taps == 0)
    }

    /// M18(d): после короткой игры AVQueuePlayer действительно зовёт tap — режим FULL, опубликованный блок применён.
    @Test func tapProcessesAudio() async throws {
        let (paths, tracks) = try makeLibrary()
        let eq = makeController(paths)
        eq.seedExampleA()
        let engine = PlayerEngine(paths: paths, audioMix: eq.audioMixFactory)
        await engine.play(tracks, startAt: 0)
        let start = ContinuousClock.now
        func caughtUp() -> Bool {
            let status = eq.engine.status
            return status.last_mode == EQ_MODE_FULL.rawValue && status.applied_version == status.published_version
        }
        while !caughtUp(), ContinuousClock.now - start < .seconds(3) { try await Task.sleep(for: .milliseconds(50)) }
        engine.pause()
        #expect(caughtUp())
        #expect(eq.engine.status.published_version > 0)
        for track in tracks { await engine.remove(trackID: track.id) }
    }

    /// I1 на хосте: поток с tap при выключении не пересобирается — tap получает bypass (и применяет его).
    @Test func streamKeepsTapAndGetsBypass() async throws {
        let (paths, tracks) = try makeLibrary()
        let eq = makeController(paths)
        eq.seedExampleA()
        let engine = PlayerEngine(paths: paths, audioMix: eq.audioMixFactory, streamAudioMix: eq.audioMixFactory,
                                  wantsAudioMix: { eq.wantsTap })
        let url = paths.musicDir.appending(path: "s1.caf")
        await engine.playStream(StreamItem(id: "youtube:test", title: "Поток", artist: nil, durationSeconds: 3, url: url,
                                           artworkURL: nil))
        #expect(engine.nowPlaying?.isStream == true)
        #expect(eq.engine.status.live_taps == 1)
        eq.setEnabled(false)
        #expect(await engine.reloadAudioMix() == .streamKept(hasMix: true))
        #expect(engine.nowPlaying?.id == "youtube:test")
        try await Task.sleep(for: .milliseconds(1_300))                // TapReleaser отпустил бы снятый элемент
        #expect(eq.engine.status.live_taps == 1)                       // тот же элемент, тот же tap
        var params = eq_params()
        eq.engine.flush()
        _ = eq_debug_read_params(eq.engine.raw, &params)
        #expect(params.flags == EQ_PARAMS_BYPASS)
        engine.pause()
        _ = tracks
    }
}
