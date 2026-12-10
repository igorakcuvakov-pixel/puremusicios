import CEQ
import Equalizer
import Foundation
import Testing

/// Кроссфид в C-ядре (план 10b, задача 6): середина неизменна, сосед получает ФНЧ с задержкой на −4,5 дБ.
struct CrossfeedTests {
    static let fs = 48_000.0
    static var delay: Int { Int((EQ_CROSSFEED_DELAY_MS * 0.001 * fs).rounded()) }
    static var a: Double { 1 - exp(-2 * Double.pi * EQ_CROSSFEED_CUT_HZ / fs) }
    static var g: Double {
        let r = pow(10, -EQ_CROSSFEED_FEED_DB / 20)
        return r / (1 + r)
    }

    /// Моно (L = R) и одноканальный поток проходят бит в бит: стадия видит только разность каналов.
    @Test func monoPassesBitExact() {
        let engine = makeEngine([])
        eq_set_crossfeed(engine, 1)
        let x = sine(220, dbfs: -12, frames: 9_600)
        let stereo = ChannelBuffer([x, x])
        process(makeStream(engine), stereo)
        #expect(stereo.arrays[0] == delayed(x))                  // полный режим: задержка лимитера, звук бит в бит
        #expect(stereo.arrays[1] == delayed(x))
        let mono = ChannelBuffer([x])
        process(makeStream(engine, channels: 1), mono)
        #expect(mono.arrays[0] == delayed(x))
    }

    /// Импульс в L при доле 1: в R ноль до задержки, на задержке g·a, дальше хвост ФНЧ с суммой g
    /// (на низах сосед на 4,5 дБ тише прямого: g / (1 − g) = 10^(−4,5/20)); L + R не меняется.
    @Test func hardPannedImpulseLeaksLowPassedAndDelayed() {
        let engine = makeEngine([])
        eq_set_crossfeed(engine, 1)
        let n0 = 4_800                                   // рампа 20 мс (960 кадров) уже прошла
        var left = [Float](repeating: 0, count: 14_400)
        left[n0] = 0.5
        let buffer = ChannelBuffer([left, [Float](repeating: 0, count: left.count)])
        process(makeStream(engine), buffer)
        let out = buffer.arrays
        let n1 = n0 + lag48                              // весь выход полного режима задержан лимитером
        #expect(Self.delay == 5)
        #expect(out[1][..<(n1 + Self.delay)].allSatisfy { $0 == 0 })
        #expect(abs(Double(out[1][n1 + Self.delay]) - 0.5 * Self.g * Self.a) < 1e-6)
        let leak = out[1][(n1 + Self.delay)...].reduce(0.0) { $0 + Double($1) }
        #expect(abs(leak - 0.5 * Self.g) < 1e-4)
        #expect(abs(20 * log10(Self.g / (1 - Self.g)) - -4.5) < 1e-9)
        #expect(out[0][n1] == 0.5)                       // прямой — без задержки кроссфида
        let mid = zip(zip(out[0], out[1]), delayed(left)).map { abs($0.0 + $0.1 - $1) }.max() ?? 1
        #expect(mid < 1e-6)
    }

    /// Выключен — бит в бит; включение посреди звука — рампа 20 мс без щелчка; ширина на 100 Гц сжата.
    @Test func toggleRampsWithoutClicks() {
        let engine = makeEngine([])
        let stream = makeStream(engine)
        let x = sine(100, dbfs: -12, frames: 19_200)
        let buffer = ChannelBuffer([x, x.map { -$0 }])  // чистая сторона: кроссфид слышен сильнее всего
        process(stream, buffer, to: 9_600)
        #expect(Array(buffer.arrays[0][..<9_600]) == Array(delayed(x)[..<9_600]))
        eq_set_crossfeed(engine, 1)
        #expect(eq_crossfeed(engine) == 1)
        process(stream, buffer, start: 9_600, from: 9_600)
        let out = buffer.arrays[0]
        let jumpIn = zip(x.dropFirst(), x).map { abs($0 - $1) }.max() ?? 0
        let jumpOut = zip(out.dropFirst(), out).map { abs($0 - $1) }.max() ?? 0
        #expect(jumpOut <= jumpIn * 1.5)
        let tail = out[17_000...].map { abs($0) }.max() ?? 1
        #expect(Double(tail) < 0.25 * 0.4)              // сторона на 100 Гц: |1 − 2g·H| ≈ 0,27
        eq_set_crossfeed(engine, 5)                     // доля ограничена 0…1
        #expect(eq_crossfeed(engine) == 1)
    }

    /// Обход (выключен эквалайзер или «Без обработки»), а кроссфид включён: стадия работает, лимитера нет — громкое
    /// моно (0,95 > колена −2 dBFS) проходит бит в бит, жёсткая панорама — с соседом.
    @Test func bypassKeepsCrossfeedWithoutLimiter() {
        let engine = eq_engine_create()!                // версия 0 — обход: тождество, без лимитера
        eq_set_crossfeed(engine, 1)
        let loud = sine(100, dbfs: -0.45, frames: 9_600)
        let mono = ChannelBuffer([loud, loud])
        process(makeStream(engine), mono)
        #expect(mono.arrays[0] == loud)
        #expect(mono.arrays[1] == loud)
        var left = [Float](repeating: 0, count: 9_600)
        left[4_800] = 0.5
        let panned = ChannelBuffer([left, [Float](repeating: 0, count: left.count)])
        process(makeStream(engine), panned)
        #expect(abs(Double(panned.arrays[1][4_800 + Self.delay]) - 0.5 * Self.g * Self.a) < 1e-6)
        #expect(eq_limiter_hits(engine) == 0)
    }

    /// Сломанный буфер (NaN) — тишина и чистое состояние: кроссфид не тянет NaN в следующие буферы (иначе его линия
    /// задержки и ФНЧ глушили бы звук навсегда).
    @Test func brokenBufferDoesNotPoisonCrossfeed() {
        let engine = makeEngine([])
        eq_set_crossfeed(engine, 1)
        let stream = makeStream(engine)
        let x = sine(100, dbfs: -12, frames: 4_800)
        let warm = ChannelBuffer([x, x.map { -$0 }])
        process(stream, warm)
        var broken = x
        broken[100] = .nan
        let bad = ChannelBuffer([broken, x.map { -$0 }])
        process(stream, bad, start: 4_800)                   // буферы по 480: сломан только первый
        #expect(bad.arrays[0][..<480].allSatisfy { $0 == 0 })
        #expect(bad.arrays[1][..<480].allSatisfy { $0 == 0 })
        let after = bad.arrays[0][480...]
        #expect(after.allSatisfy { $0.isFinite })
        #expect((after.map { abs($0) }.max() ?? 0) > 0.05)
        let next = ChannelBuffer([x, x.map { -$0 }])
        process(stream, next, start: 9_600)
        #expect(next.arrays[0].allSatisfy { $0.isFinite })
        #expect((next.arrays[0].map { abs($0) }.max() ?? 0) > 0.05)
    }
}
