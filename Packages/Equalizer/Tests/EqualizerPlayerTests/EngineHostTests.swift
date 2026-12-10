import CEQ
import Equalizer
import Foundation
import Player
import Testing

/// План 10b на хосте: сохранённые треки — свой движок, узел зовёт eq_node_process (контекст на элемент из `EQNode`).
@MainActor @Suite(.serialized, .realOutput, .cleansTemp)
struct EngineHostTests {
    /// Стык s1 → s2 — смена потока (serial) в полном режиме, tap нет; выключение эквалайзера очередь не пересобирает —
    /// тот же трек играет дальше, узел получает обход.
    @Test func savedTracksPlayThroughEngineNode() async throws {
        let host = EqualizerPlayerTests()
        let (paths, tracks) = try host.makeLibrary()
        let eq = host.makeController(paths)
        eq.seedExampleA()
        let node = eq.engine.node
        let processor = EngineProcessor(
            process: EQNode.process,
            makeContext: { node.makeContext(itemID: $0, gainDB: $1, peakDB: $2, sampleRate: $3, channels: $4) },
            freeContext: { node.freeContext($0) })
        let engine = PlayerEngine(paths: paths, savedTracks: .engine(processor, outputVolume: 0))
        await engine.play(tracks, startAt: 0)
        #expect(engine.current?.id == "s1")
        #expect(eq.engine.status.last_mode == EQ_MODE_FULL.rawValue)
        #expect(eq.engine.status.live_taps == 0)                      // tap у сохранённых треков больше нет
        let first = eq.engine.status.last_serial
        let start = ContinuousClock.now
        while engine.current?.id != "s2", ContinuousClock.now - start < .seconds(5) {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(engine.current?.id == "s2")
        #expect(eq.engine.status.last_serial != first)
        eq.setEnabled(false)
        #expect(await engine.reloadAudioMix() == .live)                // на движке — ничего не пересобирается
        #expect(engine.current?.id == "s2")
        #expect(engine.isPlaying)
        eq.engine.flush()
        let caught = ContinuousClock.now
        while eq.engine.status.applied_version != eq.engine.status.published_version,
              ContinuousClock.now - caught < .seconds(2) {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(eq.engine.status.applied_version == eq.engine.status.published_version)   // обход дошёл до узла
        engine.pause()
    }
}
