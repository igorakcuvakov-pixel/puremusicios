import CEQ
import Equalizer
import Foundation
import Testing

/// Узел движка сохранённых треков (план 10b) поверх eq_stream.
@MainActor
struct NodeTests {
    /// eq_node_process — тот же поток, без контекста ничего не трогает.
    @Test func nodeProcessForwardsToStream() {
        let engine = makeEngine([], gainDB: -6)
        let stream = makeStream(engine)
        let x = sine(440, dbfs: -12, frames: 4_800)
        let viaNode = ChannelBuffer([x, x])
        var offset = 0
        while offset < x.count {
            let n = min(480, x.count - offset)
            viaNode.withPointers(offset: offset) {
                eq_node_process(UnsafeMutableRawPointer(stream), $0, 2, Int32(n), Int64(offset), 0)
            }
            offset += n
        }
        let expected = Float(pow(10, -6.0 / 20)) * x[2_000]
        #expect(abs(viaNode.arrays[0][2_000 + lag48] - expected) < 1e-5)   // полный режим: задержка лимитера
        let untouched = ChannelBuffer([x, x])
        untouched.withPointers(offset: 0) { eq_node_process(nil, $0, 2, 480, 0, 0) }
        #expect(untouched.arrays[0] == x)
    }

    /// Контекст элемента несёт запас по пику (авто-громкость eqfix): у кривой-вырезки громкость возвращается только
    /// в известном запасе — пик неизвестен (nil) — без подъёма. Формат не для каскада — nil (узел ставит громкость сам).
    @Test func contextCarriesHeadroom() throws {
        let eq = EQEngine(policy: EQ_STATE_SHARED)
        var profile = EQProfile.headphones
        profile.taste = Taste(bassDB: -6, trebleDB: -6)
        let chain = Chain.build(profile: profile, deltaL: 0)
        eq.publish(chain.specs, gainDB: 0, transition: EQ_DIP, auto: chain.autoGain)
        eq.flush()
        let node = eq.node
        let x = Music.synth(seconds: 6, kickDB: -6, peakDB: -12)
        func autoGainDB(peakDB: Double?) throws -> Float {
            let ctx = try #require(node.makeContext(itemID: "t", gainDB: -3, peakDB: peakDB, sampleRate: 48_000,
                                                    channels: 2))
            defer { node.freeContext(ctx) }
            let buffer = ChannelBuffer(x)
            var offset = 0
            while offset < buffer.frames {
                let n = min(512, buffer.frames - offset)
                buffer.withPointers(offset: offset) { EQNode.process(ctx, $0, 2, Int32(n), Int64(offset), 0) }
                offset += n
            }
            return eq_stream_auto_gain_db(OpaquePointer(ctx))
        }
        #expect(try autoGainDB(peakDB: nil) <= 0.01)
        #expect(try autoGainDB(peakDB: -12) > 1)
        #expect(node.makeContext(itemID: "5.1", gainDB: 0, peakDB: nil, sampleRate: 48_000, channels: 3) == nil)
    }
}
