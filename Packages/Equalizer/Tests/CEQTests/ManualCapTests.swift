import CEQ
import Equalizer
import Foundation
import Packer
import Testing

/// Ручной эквалайзер (план 10, часть 2): каскад держит 23 активные секции — вкус 2, тонкомпенсация 1,
/// коррекция 10, ручные полосы 10. Все на краях диапазонов: звук конечен, ограничен лимитером, совпадает с эталоном.
struct ManualCapTests {
    /// 23 секции на пределах: полки и пики ±12 дБ, Q от 0,3 до 8, частоты от 20 Гц до 20 кГц.
    static let extreme: [Section] = {
        let taste = [Section(.lowShelf, 105, 12, q: 0.7), Section(.highShelf, 3000, 6, q: 0.7)]
        let loudness = [Section(.firstOrderLowShelf, 130, 12.48, q: 0)]
        let correction = [20.0, 45, 90, 400, 1500, 3200, 6000, 9000, 14_000, 20_000].enumerated().map { i, f in
            Section(.peak, f, i.isMultiple(of: 2) ? 12 : -12, q: i.isMultiple(of: 3) ? 8 : 0.3)
        }
        let centers = [63.0, 125, 250, 500, 1000, 2000, 4000, 8000]
        let manual = [Section(.lowShelf, 31.5, 12, q: 1.41)]
            + centers.enumerated().map { i, f in Section(.peak, f, i.isMultiple(of: 2) ? 12 : -12, q: i < 4 ? 8 : 0.3) }
            + [Section(.highShelf, 16_000, 12, q: 0.3)]
        return taste + loudness + correction + manual
    }()

    @Test func cascadeHoldsTwentyThreeActiveSections() throws {
        try #require(Int(EQ_MAX_SECTIONS) >= 23, "в каскаде \(EQ_MAX_SECTIONS) секций")
        let sections = Self.extreme
        #expect(sections.count == 23)
        let gainDB = Float(Preamp.compute(sections))
        #expect(gainDB.isFinite && gainDB < 0)
        for policy in [EQ_STATE_PER_TAP, EQ_STATE_SHARED] {
            let engine = makeEngine(sections, gainDB: gainDB, policy: policy)
            let stream = makeStream(engine)
            defer { eq_stream_destroy(stream) }
            let frames = 48_000
            let x = (0..<frames).map { i -> Float in
                let t = Double(i) / 48_000
                return Float(0.3 * sin(2 * .pi * 31 * t) + 0.3 * sin(2 * .pi * 997 * t) + 0.3 * sin(2 * .pi * 15_000 * t))
            }
            let buffer = ChannelBuffer([x, x])
            process(stream, buffer, block: 512)
            let finite = buffer[0].allSatisfy { $0.isFinite } && buffer[1].allSatisfy { $0.isFinite }
            #expect(finite)
            #expect(peakDB(buffer[0]) <= -0.9)                         // честный преамп + лимитер −1 dBFS
            let reference = offline(sections, [x], gainDB: gainDB)[0]
            #expect(maxAbsDiff(buffer[0][24_000...], delayed(reference)[24_000...]) <= 2e-3)   // все 23 секции звучат
            #expect(Array(buffer[0]) == Array(buffer[1]))
        }
    }

    /// То же с авто-громкостью: усиление в границах, выход конечен и под лимитером.
    @Test func autoGainWithTwentyThreeSectionsIsBounded() throws {
        try #require(Int(EQ_MAX_SECTIONS) >= 23)
        let sections = Self.extreme
        let boost = Float(max(0, Preamp.maxBoost(sections)))
        let engine = eq_engine_create()!
        eq_engine_set_state_policy(engine, EQ_STATE_SHARED)
        _ = Section.channelSpecs(sections).withUnsafeBufferPointer {
            eq_publish_auto(engine, $0.baseAddress, boost, Float(-Preamp.bypassOffset(sections)), EQ_DIP)
        }
        let stream = eq_stream_create(engine, -3)!
        defer { eq_stream_destroy(stream) }
        eq_stream_set_headroom(stream, 2)
        _ = eq_stream_prepare(stream, 48_000, 2, true)
        let noise = DiagnosticSignals.pinkNoise(frames: 2 * 48_000, seed: 9, amplitude: 0.5)
        let buffer = ChannelBuffer([noise, noise])
        process(stream, buffer, block: 512)
        let finite = buffer[0].allSatisfy { $0.isFinite }
        #expect(finite)
        #expect(peakDB(buffer[0]) <= 0)
        var lo = 0.0, hi = 0.0
        eq_auto_bounds(boost, 2, &lo, &hi)
        let auto = Double(eq_stream_auto_gain_db(stream))
        #expect(auto >= lo - 1e-3 && auto <= hi + 1e-3, "авто \(auto) вне [\(lo), \(hi)]")
    }
}
