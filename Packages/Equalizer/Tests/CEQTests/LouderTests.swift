import CEQ
import Equalizer
import Foundation
import Testing

/// «Громче» (план 25, кусок 2): трёхполосный максимайзер перед лимитером истинного пика.
struct LouderTests {
    static let fs = 48_000.0

    /// Стерео через поток с целью «Громче» goal, дБ (блок без кривой, не обход).
    static func run(_ x: [[Float]], goal: Float, engine: OpaquePointer? = nil, block: Int = 480) -> [[Float]] {
        let engine = engine ?? makeEngine([])
        eq_set_louder(engine, goal)
        let stream = makeStream(engine)
        defer { eq_stream_destroy(stream) }
        let buffer = ChannelBuffer(x)
        process(stream, buffer, block: block)
        return buffer.arrays
    }

    static func scaled(_ x: [[Float]], toLUFS target: Double) -> [[Float]] {
        let k = Float(pow(10, (target - Music.lufs(x)) / 20))
        return x.map { $0.map { $0 * k } }
    }

    /// Прирост громкости выхода против входа на кадрах [from, …) (выход сдвинут на задержку цепочки).
    static func gain(_ input: [[Float]], _ output: [[Float]], from: Int) -> Double {
        let n = input[0].count - from - lag48
        let a = input.map { Array($0[from..<(from + n)]) }
        let b = output.map { Array($0[(from + lag48)..<(from + lag48 + n)]) }
        return Music.lufs(b) - Music.lufs(a)
    }

    /// Бочка с басом (как в `Music.synth`, без шума) и тон 1 кГц −20 dBFS: «качание» тона под ударами.
    static func kickAndTone(seconds: Int) -> [[Float]] {
        let n = seconds * 48_000
        let notes = [41.2, 55.0, 49.0, 61.7]
        var x = (0..<n).map { i -> Double in
            let t = Double(i) / 48_000, beat = t.truncatingRemainder(dividingBy: 0.5)
            let kick = 0.5 * exp(-beat * 9) * sin(2 * .pi * (55 * beat + 40 * (1 - exp(-beat * 30)) / 30))
            let bass = 0.25 * sin(2 * .pi * notes[Int(t / 2) % 4] * t) * (0.6 + 0.4 * exp(-t.truncatingRemainder(dividingBy: 0.25) * 6))
            return kick + bass
        }
        let peak = x.map(abs).max() ?? 1
        x = x.map { $0 * pow(10, -3.0 / 20) / peak }
        let y = (0..<n).map { Float(x[$0] + 0.1 * sin(2 * .pi * 1_000 * Double($0) / 48_000)) }
        return [y, y]
    }

    /// Размах огибающей тона 1 кГц (две полосы Q 8, RMS по 10 мс) на кадрах [from, …), дБ.
    static func toneRipple(_ x: [Float], from: Int) -> Double {
        let w = 2 * Double.pi * 1_000 / 48_000, alpha = sin(w) / 16, a0 = 1 + alpha
        let b0 = alpha / a0, b2 = -alpha / a0, a1 = -2 * cos(w) / a0, a2 = (1 - alpha) / a0
        var z = [[0.0, 0.0], [0.0, 0.0]]
        var acc = 0.0, lo = Double.infinity, hi = -Double.infinity
        for (i, s) in x.enumerated() {
            var v = Double(s)
            for k in 0..<2 {
                let y = b0 * v + z[k][0]
                z[k][0] = -a1 * y + z[k][1]
                z[k][1] = b2 * v - a2 * y
                v = y
            }
            acc += v * v
            if (i + 1) % 480 == 0 {
                if i >= from {
                    let db = 10 * log10(acc / 480 + 1e-30)
                    lo = min(lo, db)
                    hi = max(hi, db)
                }
                acc = 0
            }
        }
        return hi - lo
    }

    // MARK: - Кроссовер и статика

    /// Сумма полос — всепропускающий: АЧХ ровная ±0,1 дБ на 20 Гц…20 кГц, подъём ровно цель (+8 дБ), когда компрессоры
    /// молчат. Сначала тихий шум (замер громкости входа, цель дошла до +8), потом тишина и импульс.
    @Test func crossoverSumsFlat() {
        let engine = makeEngine([])
        eq_set_louder(engine, 8)
        let stream = makeStream(engine)
        defer { eq_stream_destroy(stream) }
        var rng: UInt64 = 5
        let noise = (0..<48_000).map { _ -> Float in
            rng = rng &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Float(Double(rng >> 11) / Double(1 << 53) * 2 - 1) * 0.01
        }
        process(stream, ChannelBuffer([noise, noise]))
        process(stream, ChannelBuffer(channels: 2, frames: 14_400), start: 48_000)
        let n = 16_384
        var impulse = [Float](repeating: 0, count: n)
        impulse[0] = 0.001
        let buffer = ChannelBuffer([impulse, impulse])
        process(stream, buffer, start: 62_400)
        #expect(abs(eq_louder_makeup_db(engine) - 8) < 1e-4)
        let h = buffer.arrays[0].map { Double($0) / 0.001 }
        for k in 0..<60 {
            let f = 20 * pow(1_000, Double(k) / 59)
            var re = 0.0, im = 0.0
            for (i, v) in h.enumerated() {
                let phase = 2 * Double.pi * f * Double(i) / Self.fs
                re += v * cos(phase)
                im -= v * sin(phase)
            }
            let db = 10 * log10(re * re + im * im)
            #expect(abs(db - 8) <= 0.1, "\(Int(f)) Гц: \(db) дБ")
        }
    }

    /// Статика компрессора: ниже колена 0; в колене — квадратичная; выше — (1/R − 1)·превышение. Пороги −12/−12/−16,
    /// отношения 3/2/2, колено 8 дБ.
    @Test func compressorStaticCurve() {
        #expect(eq_louder_static_gr_db(0, -30) == 0)
        #expect(eq_louder_static_gr_db(0, -16) == 0)                         // T − K/2
        #expect(abs(eq_louder_static_gr_db(0, -12) - -2.0 / 3) < 1e-12)      // на пороге: (1/R − 1)·K/8
        #expect(abs(eq_louder_static_gr_db(0, -4) - -16.0 / 3) < 1e-12)
        #expect(abs(eq_louder_static_gr_db(1, -6) - -3) < 1e-12)
        #expect(abs(eq_louder_static_gr_db(2, -10) - -3) < 1e-12)
        #expect(abs(eq_louder_static_gr_db(2, -16) - -0.5) < 1e-12)
        for band: Int32 in 0..<3 {                                          // непрерывно на краях колена
            let t = [-12.0, -12, -16][Int(band)]
            for edge in [t - 4, t + 4] {
                #expect(abs(eq_louder_static_gr_db(band, edge - 1e-9) - eq_louder_static_gr_db(band, edge + 1e-9)) < 1e-6)
            }
            #expect(eq_louder_static_gr_db(band, .nan) == 0)
        }
        #expect(eq_louder_static_gr_db(3, 0) == 0)
    }

    /// Атака 5 мс, отпускание 150 мс (сглаживание ослабления в дБ, после RMS-детектора 5 мс): 63 % пути — атака за
    /// τ атаки плюс запаздывание детектора (замер 12,5 мс; при атаке 10 мс было бы ≈ 17), отпускание — за τ (153 мс).
    /// Моно: сначала секунда громкого тона (оценка громкости входа устоялась: −15,7 LUFS, цель +7,7 под потолком),
    /// потом тихо (тихие блоки оценку не трогают), потом снова громко — атака, и снова тихо — отпускание.
    @Test func attackAndReleaseTimes() {
        let engine = makeEngine([])
        eq_set_louder(engine, 8)
        let stream = makeStream(engine, channels: 1)
        defer { eq_stream_destroy(stream) }
        process(stream, ChannelBuffer([sine(1_000, dbfs: -12, frames: 48_000)]))
        process(stream, ChannelBuffer([sine(1_000, dbfs: -40, frames: 24_000)]), start: 48_000)
        func track(_ x: [Float], start: Int64) -> [Double] {
            let buffer = ChannelBuffer([x])
            var gr: [Double] = []
            var offset = 0
            while offset < x.count {
                buffer.withPointers(offset: offset) { eq_stream_process(stream, $0, 1, 24, start + Int64(offset), 0) }
                gr.append(Double(eq_stream_louder_gr_db(stream, 1)))
                offset += 24
            }
            return gr
        }
        func t63(_ gr: [Double]) -> Double {
            let start = gr[0], end = gr.last!
            let i = gr.firstIndex { abs($0 - start) >= 0.632 * abs(end - start) }!
            return Double(i + 1) * 24 / Self.fs
        }
        let attack = track(sine(1_000, dbfs: -12, frames: 24_000, phase: 0.3), start: 72_000)
        #expect(attack.last! < -1.5)
        #expect((0.005...0.015).contains(t63(attack)), "атака \(t63(attack))")
        let release = track(sine(1_000, dbfs: -40, frames: 48_000), start: 96_000)
        #expect(abs(release.last!) < 0.2)
        #expect((0.140...0.175).contains(t63(release)), "отпускание \(t63(release))")
    }

    // MARK: - Громкость

    static let louderCeilingDBTP = EQ_LIM_CEILING_DBTP + EQ_LOUDER_LIM_BOOST_DB

    /// Тихая запись (−24 LUFS, есть запас): прирост ровно цель ±0,5 дБ при 0/50/100 %; 0 % — бит-в-бит со сдвигом.
    @Test func loudnessGainHitsTarget() {
        let x = Self.scaled(Music.synth(seconds: 12, kickDB: -6, peakDB: -6), toLUFS: -24)
        for (goal, want) in [(Float(0), 0.0), (6, 6), (12, 12)] {
            let y = Self.run(x, goal: goal)
            let got = Self.gain(x, y, from: 4 * 48_000)
            #expect(abs(got - want) <= 0.5, "цель \(goal): \(got)")
            if goal == 0 { #expect(y[0] == delayed(x[0])) }
            #expect(BS1770.truePeakDB(y) <= Self.louderCeilingDBTP + 1e-6)
        }
    }

    /// Плотная запись, нормализованная к −14 LUFS: потолок −5 LUFS и лимитер −0,3 dBTP дают ощутимый запас громкости
    /// (замер: 50 % ≈ +4,8 дБ, 100 % ≈ +5,8 дБ), громче — монотонно, истинный пик ≤ −0,3 dBTP.
    @Test func denseMasterGetsLouderWithinCeiling() {
        let x = Self.scaled(Music.synth(seconds: 12, kickDB: -6, peakDB: -1, drive: 3), toLUFS: -14)
        let half = Self.gain(x, Self.run(x, goal: 6), from: 4 * 48_000)
        let full = Self.run(x, goal: 12)
        let fullGain = Self.gain(x, full, from: 4 * 48_000)
        #expect(half >= 4.5, "50 %: \(half)")
        #expect(fullGain >= 5.5 && fullGain <= 9.2, "100 %: \(fullGain)")
        #expect(fullGain > half)
        #expect(BS1770.truePeakDB(full) <= Self.louderCeilingDBTP + 1e-6)
    }

    /// Уже предельно громкая запись (−5 LUFS, запаса до потолка нет): «Громче» не звучит вовсе — выход совпадает
    /// с целью 0 дБ (только лимитер от клиппинга).
    @Test func hotMasterIsLeftAlone() {
        let x = Self.scaled(Music.synth(seconds: 6, kickDB: -6, peakDB: -1, drive: 3), toLUFS: -5)
        let engine = makeEngine([])
        let y = Self.run(x, goal: 12, engine: engine)
        let plain = Self.run(x, goal: 0)
        #expect(y[0] == plain[0])
        #expect(y[1] == plain[1])
        #expect(eq_louder_makeup_db(engine) == 0)
    }

    /// «Качание»: тон 1 кГц под бочкой с басом качается не сильнее, чем при голом подъёме в лимитер до той же громкости
    /// (замер: 50 % — 2,2 против 2,3 дБ, 100 % — 3,8 против 3,6; на входе 0,8). Честно: на этой синтетике многополосная
    /// стадия при равной громкости почти ничего не выигрывает — громче не значит качает больше; потолок −8 LUFS держит
    /// работу лимитера в пределах.
    @Test func pumpsNoMoreThanPlainGain() {
        let x = Self.kickAndTone(seconds: 12)
        let from = 5 * 48_000
        for goal: Float in [4, 8] {
            let louder = Self.run(x, goal: goal)
            let g = Self.gain(x, louder, from: from)
            let k = Float(pow(10, g / 20))
            let plain = Self.run(x.map { $0.map { $0 * k } }, goal: 0)
            let a = Self.toneRipple(louder[0], from: from), b = Self.toneRipple(plain[0], from: from)
            #expect(a <= b + 0.3, "цель \(goal): «Громче» \(a), голый подъём \(b)")
            #expect(a <= (goal == 8 ? 4.3 : 2.6), "цель \(goal): \(a)")
        }
    }

    // MARK: - Истинный пик, задержка, выключение

    /// Худшие сигналы короткими вспышками (громкость входа низкая — «Громче» звучит на все +12 дБ, пики — полные):
    /// выше −0,3 dBTP не выходит. Полномасштабные — стадия молчит, держит лимитер.
    @Test func truePeakNeverExceedsCeiling() {
        for (name, x) in LimiterTests.worstCases() {
            for sparse in [false, true] {
                let y = sparse ? x.enumerated().map { $0.offset % 9_600 < 480 ? $0.element : 0 } : x
                let tail = [Float](repeating: 0, count: lag48 + 4_800)
                let out = Self.run([y + tail, y + tail], goal: 12)
                let tp = BS1770.truePeakDB(out)
                #expect(tp <= Self.louderCeilingDBTP + 1e-6, "\(name)\(sparse ? " вспышками" : ""): \(tp) dBTP")
            }
        }
    }

    /// Задержка цепочки не зависит от «Громче» (упреждение 5 мс есть всегда, не в обходе): 395 кадров на 48 кГц, тихий
    /// импульс выходит ровно на ней; обход — без задержки, «Громче» там не звучит.
    @Test func latencyIsConstantAndCompensated() {
        for goal: Float in [0, 8] {
            let engine = makeEngine([])
            eq_set_louder(engine, goal)
            let stream = makeStream(engine)
            defer { eq_stream_destroy(stream) }
            process(stream, ChannelBuffer(channels: 2, frames: 480))
            #expect(eq_stream_latency_frames(stream) == 395)
        }
        let x = sine(440, dbfs: -20, frames: 9_600)
        let engine = eq_engine_create()!                         // версия 0 — обход
        let y = Self.run([x, x], goal: 8, engine: engine)
        #expect(y[0] == x)
    }

    /// Выключили «Громче» (цель 0): цель рампой к нулю, сжатие гаснет, затем стадия снова только задержка — бит-в-бит.
    @Test func turningOffReturnsToBitExact() {
        let engine = makeEngine([])
        eq_set_louder(engine, 8)
        let stream = makeStream(engine)
        defer { eq_stream_destroy(stream) }
        let x = Self.scaled(Music.synth(seconds: 3, kickDB: -6, peakDB: -6), toLUFS: -20)
        let on = ChannelBuffer(x)
        process(stream, on)
        #expect(eq_louder_makeup_db(engine) > 7)
        eq_set_louder(engine, 0)
        let fading = ChannelBuffer(x)
        process(stream, fading, start: 144_000)
        #expect(eq_louder_makeup_db(engine) == 0)
        let after = ChannelBuffer(x)
        process(stream, after, start: 288_000)
        let shifted = x[0] + x[0]
        #expect(Array(after[0]) == Array(shifted[(x[0].count - lag48)..<(2 * x[0].count - lag48)]))
    }

    /// Выход в обход со звучащим «Громче»: дно провала держится ещё упреждение + лимитер + хвост кроссоверов —
    /// линии сливаются тишиной, обход начинает с нуля, дальше бит-в-бит.
    @Test func bypassLeaveDrainsLouderLines() {
        let engine = makeEngine([])
        eq_set_louder(engine, 8)
        let stream = makeStream(engine)
        defer { eq_stream_destroy(stream) }
        let x = sine(100, dbfs: -20, frames: 48_000)
        process(stream, ChannelBuffer([x, x]))
        #expect(eq_louder_makeup_db(engine) > 7)
        publish(engine, [], transition: EQ_DIP, bypass: true)
        let off = ChannelBuffer([x, x])
        process(stream, off, start: 48_000)
        let hold = 395 + 960
        #expect(abs(off[0][720 + hold - 1]) <= 0.002)            // слито: хвост кроссоверов затих
        #expect(abs(off[0][720 + hold]) <= 0.002)                // обход поднимается с нуля
        #expect(Array(off[0][(1_440 + hold)...]) == Array(x[(1_440 + hold)...]))
    }

    /// Перемотка: линии упреждения чистые — звук до перемотки после неё не звучит.
    @Test func seekClearsLouderLines() {
        let engine = makeEngine([])
        eq_set_louder(engine, 8)
        let stream = makeStream(engine)
        defer { eq_stream_destroy(stream) }
        let x = sine(1_000, dbfs: -20, frames: 48_000)
        process(stream, ChannelBuffer([x, x]))
        let silent = ChannelBuffer(channels: 2, frames: 4_800)
        process(stream, silent, start: 480_000)
        #expect(silent.arrays[0].allSatisfy { abs($0) < 1e-6 })
    }
}
