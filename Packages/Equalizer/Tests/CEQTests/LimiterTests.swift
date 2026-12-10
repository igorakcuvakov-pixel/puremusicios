import CEQ
import Equalizer
import Foundation
import Testing

/// Метр истинного пика ITU-R BS.1770-4, приложение 2 (4×, 48 отводов) — определение dBTP; написан здесь заново,
/// независимо от детектора в C.
enum BS1770 {
    static let phases: [[Double]] = [
        [0.0017089843750, 0.0109863281250, -0.0196533203125, 0.0332031250000, -0.0594482421875, 0.1373291015625,
         0.9721679687500, -0.1022949218750, 0.0476074218750, -0.0266113281250, 0.0148925781250, -0.0083007812500],
        [-0.0291748046875, 0.0292968750000, -0.0517578125000, 0.0891113281250, -0.1665039062500, 0.4650878906250,
         0.7797851562500, -0.2003173828125, 0.1015625000000, -0.0582275390625, 0.0330810546875, -0.0189208984375],
        [-0.0189208984375, 0.0330810546875, -0.0582275390625, 0.1015625000000, -0.2003173828125, 0.7797851562500,
         0.4650878906250, -0.1665039062500, 0.0891113281250, -0.0517578125000, 0.0292968750000, -0.0291748046875],
        [-0.0083007812500, 0.0148925781250, -0.0266113281250, 0.0476074218750, -0.1022949218750, 0.9721679687500,
         0.1373291015625, -0.0594482421875, 0.0332031250000, -0.0196533203125, 0.0109863281250, 0.0017089843750],
    ]

    /// Истинный пик каналов, dBTP (вход до начала и после конца — нули).
    static func truePeakDB(_ channels: [[Float]]) -> Double {
        var peak = 0.0
        for x in channels {
            x.withUnsafeBufferPointer { p in
                let n = p.count
                for i in 0..<(n + 12) {
                    for h in phases {
                        var s = 0.0
                        for k in 0..<12 where i - k >= 0 && i - k < n { s += h[k] * Double(p[i - k]) }
                        peak = max(peak, abs(s))
                    }
                }
            }
        }
        return 20 * log10(peak + 1e-30)
    }
}

/// Лимитер истинного пика (план 25, кусок 1): упреждение 3 мс, потолок −1 dBTP, межсэмпловые пики — 4×.
struct LimiterTests {
    static let fs = 48_000.0

    /// Худшие синтетические сигналы: полномасштабные меандры (и с некратным периодом), fs/4 с фазой 45° (+3 дБ между
    /// сэмплами), высокие синусы, перегруженный шум, «знак sinc» (наибольший выброс в опоре метра), импульсы.
    static func worstCases() -> [(String, [Float])] {
        let n = 12_000
        var cases: [(String, [Float])] = []
        for hz in [1_000.0, 997, 2_999, 5_000, 7_000, 11_000] {
            cases.append(("меандр \(Int(hz)) Гц", (0..<n).map { i in
                (Double(i) * hz / fs).truncatingRemainder(dividingBy: 1) < 0.5 ? 1 : -1
            }))
        }
        cases.append(("fs/4, 45°", (0..<n).map { Float(2.0.squareRoot() * sin(Double.pi / 2 * Double($0) + .pi / 4)) }))
        cases.append(("11 999 Гц +3 дБ", (0..<n).map {
            Float(2.0.squareRoot() * sin(2 * .pi * 11_999 / fs * Double($0) + .pi / 4))
        }))
        for hz in [15_000.0, 19_000, 20_000, 22_500, 23_500] {
            cases.append(("синус \(Int(hz)) Гц", (0..<n).map { Float(sin(2 * .pi * hz / fs * Double($0) + 0.3)) }))
        }
        var rng: UInt64 = 1
        cases.append(("шум +12 дБ", (0..<n).map { _ in
            var u = 0.0
            for _ in 0..<12 {
                rng = rng &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                u += Double(rng >> 11) / Double(1 << 53)
            }
            return Float(max(-4, min(4, u - 6)))
        }))
        var sincSign = [Float](repeating: 0, count: n)
        for r in 0..<15 {
            for k in -8...8 {
                let d = Double(k) - 0.5
                sincSign[500 + r * 700 + k] = sin(.pi * d) / (.pi * d) > 0 ? 1 : -1
            }
        }
        cases.append(("знак sinc ±8", sincSign))
        cases.append(("импульсы", (0..<n).map { $0 % 480 == 0 ? 1 : 0 }))
        return cases
    }

    /// Никогда выше −1 dBTP по BS.1770-4 — и при подъёме ещё на +6 дБ; громкий сигнал не зажат лишнего.
    @Test func neverExceedsCeiling() {
        for (name, x) in Self.worstCases() {
            for drive: Float in [1, 2] {
                let engine = makeEngine([])
                let stream = makeStream(engine)
                defer { eq_stream_destroy(stream) }
                let y = x.map { $0 * drive } + [Float](repeating: 0, count: lag48 + 4_800)
                let buffer = ChannelBuffer([y, y])
                process(stream, buffer, block: 512)
                let out = BS1770.truePeakDB(buffer.arrays)
                #expect(out <= EQ_LIM_CEILING_DBTP + 1e-6, "\(name) ×\(drive): \(out) dBTP")
                // Ровно потолок минус запас — и минус то, на сколько сам сэмпл выше точек стандарта (у Найквиста фильтр
                // BS.1770 проседает, а детектор берёт и сэмпл): лишнего лимитер не зажимает.
                let input = ChannelBuffer([y])
                let detected = input.withConstPointers { eq_true_peak_dbtp($0, 1, Int32(y.count)) }
                let expected = EQ_LIM_CEILING_DBTP - EQ_LIM_TP_MARGIN_DB - (detected - BS1770.truePeakDB([y]))
                #expect(abs(out - expected) <= 0.05, "\(name) ×\(drive): \(out), ждали \(expected)")
                #expect(eq_limiter_hits(engine) > 0, "\(name)")
            }
        }
    }

    /// Детектор лимитера читает не меньше метра стандарта (те же 4 фазы плюс сам сэмпл): истинный пик fs/4·45° +3,09.
    @Test func detectorNeverUnderreadsStandard() {
        for (name, x) in Self.worstCases() {
            let standard = BS1770.truePeakDB([x])
            let detector = ChannelBuffer([x]).withConstPointers { eq_true_peak_dbtp($0, 1, Int32(x.count)) }
            #expect(detector >= standard - 1e-4, "\(name): \(detector) < \(standard)")
            #expect(detector <= max(standard, Double(peakDB(x))) + 1e-4, "\(name)")
        }
        let isp = Self.worstCases().first { $0.0 == "fs/4, 45°" }!.1
        #expect(abs(BS1770.truePeakDB([isp]) - 3.09) < 0.01)
    }

    /// Задержка лимитера — ровно D = round(3 мс · fs) + 2·6 − 1 кадров, цепочки — ещё упреждение «Громче» round(5 мс · fs)
    /// (оно есть и без «Громче»): тихий импульс выходит без изменений, сдвинутым на всю задержку. В обходе задержки нет.
    @Test func latencyIsReportedAndExact() {
        #expect(eq_limiter_latency_frames(48_000) == 155)
        #expect(eq_limiter_latency_frames(44_100) == 143)
        #expect(eq_limiter_latency_frames(96_000) == 299)
        #expect(eq_limiter_latency_frames(0) == 0)
        #expect(eq_louder_latency_frames(48_000) == 240)
        #expect(eq_louder_latency_frames(44_100) == 221)
        #expect(eq_processing_latency_frames(48_000) == 395)
        #expect(abs(EQEngine.processingLatency(sampleRate: 48_000) - 395.0 / 48_000) < 1e-12)
        for fs in [44_100.0, 48_000, 96_000] {
            let engine = makeEngine([])
            let stream = makeStream(engine, fs: fs)
            defer { eq_stream_destroy(stream) }
            let d = Int(eq_stream_latency_frames(stream))
            #expect(d == Int(eq_processing_latency_frames(fs)))
            var x = [Float](repeating: 0, count: 4_800)
            x[1_000] = 0.25
            x[1_001] = -0.125
            let buffer = ChannelBuffer([x, x])
            process(stream, buffer)
            #expect(buffer.arrays[0] == delayed(x, by: d), "\(fs)")
        }
        let engine = eq_engine_create()!                         // версия 0 — обход
        let bypass = makeStream(engine)
        defer { eq_stream_destroy(bypass) }
        process(bypass, ChannelBuffer([[0.1, 0.2], [0.1, 0.2]]))
        #expect(eq_stream_latency_frames(bypass) == 0)
    }

    /// «Работает тяжело» (сильнее −3 дБ) считается отдельно: −0,5 dBFS — срабатывания есть, тяжёлых нет; +6 дБ — есть.
    @Test func hardHitsCountOnlyHeavyLimiting() {
        for (dbfs, hard) in [(-0.5, false), (6.0, true)] {
            let engine = makeEngine([])
            let stream = makeStream(engine)
            defer { eq_stream_destroy(stream) }
            let x = sine(1_000, dbfs: dbfs, frames: 9_600)
            process(stream, ChannelBuffer([x, x]))
            #expect(eq_limiter_hits(engine) > 0)
            #expect((eq_limiter_hard_hits(engine) > 0) == hard, "\(dbfs) dBFS")
        }
    }

    /// Без перегруза лимитер не трогает звук: синус −3 dBFS выходит бит в бит (только задержка).
    @Test func quietSignalPassesUntouched() {
        let engine = makeEngine([])
        let stream = makeStream(engine)
        defer { eq_stream_destroy(stream) }
        let x = sine(3_000, dbfs: -3, frames: 9_600)
        let buffer = ChannelBuffer([x, x])
        process(stream, buffer)
        #expect(buffer.arrays[0] == delayed(x))
        #expect(eq_limiter_hits(engine) == 0)
    }

    /// Перемотка посреди ослабления: линия и огибающая чистые, громкий хвост до перемотки не звучит после неё.
    @Test func seekClearsLimiterLine() {
        let engine = makeEngine([])
        let stream = makeStream(engine)
        defer { eq_stream_destroy(stream) }
        let loud = sine(1_000, dbfs: 3, frames: 4_800)
        process(stream, ChannelBuffer([loud, loud]))
        #expect(eq_stream_limiter_gr_db(stream) < -3)
        let quiet = sine(1_000, dbfs: -20, frames: 4_800)
        let after = ChannelBuffer([quiet, quiet])
        process(stream, after, start: 480_000)                  // перемотка
        #expect(after.arrays[0] == delayed(quiet))
        #expect(eq_stream_limiter_gr_db(stream) == 0)
    }
}
