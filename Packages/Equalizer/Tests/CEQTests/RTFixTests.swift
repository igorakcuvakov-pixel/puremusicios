import AudioToolbox
import CEQ
import Equalizer
import Foundation
import Packer
import Testing

/// Правки ревью плана 10 в RT-ядре (M1, M3, M4, M6, M7, M8, I1-bypass).
struct RTFixTests {
    /// M1: писатель занял слот (счётчик уже увеличен), но ещё не писал — «последний» не отдаёт кадр прошлого круга.
    @Test func meterLatestNeverReturnsPreviousLap() {
        let engine = makeEngine([])
        eq_meters_enable(engine, true)
        let stream = makeStream(engine)
        let x = sine(440, dbfs: -12, frames: Int(EQ_METER_RING) * Int(EQ_METER_FRAME_SAMPLES))
        process(stream, ChannelBuffer([x, x]))
        let newest = Double(Int(EQ_METER_RING) - 1) * Double(EQ_METER_FRAME_SAMPLES) / 48_000
        var frame = eq_meter_frame()
        #expect(eq_meters_latest(engine, &frame))
        #expect(frame.item_time_s == newest)
        eq_debug_meter_reserve(engine)                       // слот кадра 64 = слот кадра 0 прошлого круга
        #expect(eq_meters_latest(engine, &frame))
        #expect(frame.item_time_s == newest)                 // не кадр 0 (время 0) полуторасекундной давности
        var frames = [eq_meter_frame](repeating: eq_meter_frame(), count: Int(EQ_METER_RING))
        let count = frames.withUnsafeMutableBufferPointer { Int(eq_meters_recent(engine, $0.baseAddress, EQ_METER_RING)) }
        #expect(count == Int(EQ_METER_RING) - 1)
        #expect(frames.first?.item_time_s == newest)
        #expect(frames.prefix(count).allSatisfy { $0.item_time_s > 0 })
    }

    /// M3: нечисловое усиление — тождество, а не NaN-коэффициенты (любой вид секции).
    @Test func nonFiniteGainDesignsIdentity() {
        for kind in [Section.Kind.peak, .lowShelf, .highShelf, .firstOrderLowShelf] {
            for gain in [Double.nan, .infinity, -.infinity] {
                let co = Section(kind, 1000, gain, q: 0.7).coefficients()
                #expect(co == [1, 0, 0, 0, 0], "\(kind) \(gain)")
            }
            #expect(Section(kind, .nan, 3, q: 0.7).coefficients() == [1, 0, 0, 0, 0])
            let wide = Section(kind, 1000, 3, q: .infinity).coefficients().allSatisfy { $0.isFinite }
            #expect(wide)
        }
    }

    /// M3: NaN или бесконечность во входе не доходят до выхода и не застревают в состоянии фильтра.
    @Test func nonFiniteInputNeverReachesOutput() {
        for policy in [EQ_STATE_PER_TAP, EQ_STATE_SHARED] {
            let engine = makeEngine(ExampleA.all, gainDB: -10.566, policy: policy)
            let stream = makeStream(engine)
            var x = sine(100, dbfs: -12, frames: 4_800)
            x[1_000] = .nan
            x[2_000] = .infinity
            let dirty = ChannelBuffer([x, x])
            process(stream, dirty)
            let finite = dirty[0].allSatisfy { $0.isFinite } && dirty[1].allSatisfy { $0.isFinite }
            #expect(finite)
            let clean = ChannelBuffer([sine(100, dbfs: -12, frames: 4_800), sine(100, dbfs: -12, frames: 4_800)])
            process(stream, clean, start: 4_800)
            let recovered = clean[0].allSatisfy { $0.isFinite }
            #expect(recovered)
            #expect(peakDB(clean[0][2_400...]) > -40)            // звук вернулся, фильтр не залип в нуле
        }
    }

    /// M4: каналов в буфере меньше, чем в prepare: каскад не трогает чужие указатели, только громкость трека.
    @Test func channelMismatchTouchesOnlyGivenChannels() {
        let engine = makeEngine([Section(.lowShelf, 105, 6, q: 0.7)])
        let stream = makeStream(engine, itemGainDB: -6)
        let x = sine(50, dbfs: -12, frames: 480)
        let buffer = ChannelBuffer([x, x])
        buffer.withPointers { eq_stream_process(stream, $0, 1, 480, 0, 0) }
        #expect(Array(buffer[1]) == x)                            // второй канал не трогали
        #expect(maxAbsDiff(buffer[0], x.map { $0 * 0.5011872 }) <= 1e-6)
    }

    /// Буфер AudioBufferList: каналы × кадры, перемежённые или нет.
    final class ABL {
        let list: UnsafeMutableAudioBufferListPointer
        let storage: [UnsafeMutablePointer<Float>]

        init(buffers: Int, channelsPerBuffer: Int, frames: Int, value: Float) {
            list = AudioBufferList.allocate(maximumBuffers: buffers)
            storage = (0..<buffers).map { _ in
                let p = UnsafeMutablePointer<Float>.allocate(capacity: frames * channelsPerBuffer)
                p.initialize(repeating: value, count: frames * channelsPerBuffer)
                return p
            }
            for b in 0..<buffers {
                list[b] = AudioBuffer(mNumberChannels: UInt32(channelsPerBuffer),
                                      mDataByteSize: UInt32(frames * channelsPerBuffer * 4), mData: storage[b])
            }
        }

        deinit {
            for p in storage { p.deallocate() }
            free(list.unsafeMutablePointer)
        }

        func values(_ b: Int, count: Int) -> [Float] { Array(UnsafeBufferPointer(start: storage[b], count: count)) }
    }

    static func format(channels: Int, interleaved: Bool) -> AudioStreamBasicDescription {
        let flags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | (interleaved ? 0 : kAudioFormatFlagIsNonInterleaved)
        let bytes = UInt32(4 * (interleaved ? channels : 1))
        return AudioStreamBasicDescription(mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM, mFormatFlags: flags,
                                           mBytesPerPacket: bytes, mFramesPerPacket: 1, mBytesPerFrame: bytes,
                                           mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 32, mReserved: 0)
    }

    /// M6: PASSTHROUGH (перемежённый float32, 5.1) сохраняет громкость трека — эквалайзер не применён, громкость да.
    @Test func passthroughKeepsTrackGain() {
        let engine = makeEngine([Section(.lowShelf, 105, 6, q: 0.7)])
        for (buffers, perBuffer, interleaved) in [(1, 2, true), (6, 1, false)] {
            let stream = eq_stream_create(engine, -6)!
            defer { eq_stream_destroy(stream) }
            var asbd = Self.format(channels: buffers * perBuffer, interleaved: interleaved)
            #expect(eq_stream_prepare_format(stream, &asbd) == EQ_MODE_PASSTHROUGH)
            let abl = ABL(buffers: buffers, channelsPerBuffer: perBuffer, frames: 480, value: 0.5)
            eq_stream_process_abl(stream, abl.list.unsafeMutablePointer, 480, 0, 0)
            for b in 0..<buffers {
                #expect(abl.values(b, count: 480 * perBuffer).allSatisfy { abs($0 - 0.5 * 0.5011872) <= 1e-6 })
            }
        }
    }

    /// M7: P2, новый элемент с середины (пересборка при включении): сразу новый блок, без 15 мс старого звука и провала.
    @Test func resumedItemStartsWithNewBlock() {
        let engine = makeEngine([], policy: EQ_STATE_SHARED)
        let old = makeStream(engine)
        process(old, ChannelBuffer([sine(1000, dbfs: -6, frames: 4_800), sine(1000, dbfs: -6, frames: 4_800)]))
        let shelf = [Section(.lowShelf, 105, 6, q: 0.7)]
        publish(engine, shelf, gainDB: -10, transition: EQ_DIP)
        let resumed = makeStream(engine)
        let x = sine(1000, dbfs: -6, frames: 4_800)
        let buffer = ChannelBuffer([x, x])
        process(resumed, buffer, start: 240_000)                 // позиция 5 с, не стык
        let reference = offline(shelf, [x], gainDB: -10)[0]
        #expect(peakDB(buffer[0][..<720]) <= -15.5)              // было: −6 dBFS старого блока с затуханием
        #expect(maxAbsDiff(buffer[0], delayed(reference)) <= 1e-3)
    }

    /// M8: коэффициенты vDSP переключаются за ≈ 0,5 мс (interp_rate — доля старого значения, а не шаг), поэтому
    /// падающее усиление блока обязано успевать за ними: «Бас» 0 → +10 не даёт выброса громкости, +10 → 0 — тоже.
    @Test(arguments: [(0.0, 10.0), (10.0, 0.0)])
    func gainTracksCoefficients(from: Double, to: Double) {
        let before = [Section(.lowShelf, 105, from, q: 0.7)]
        let after = [Section(.lowShelf, 105, to, q: 0.7)]
        let engine = makeEngine(before, gainDB: Float(Preamp.compute(before)))
        let stream = makeStream(engine)
        let x = sine(60, dbfs: -12, frames: 2 * 48_000)
        let buffer = ChannelBuffer([x, x])
        process(stream, buffer, to: 48_000)
        let previous = peakDB(buffer[0][(48_000 - 9_600)..<48_000])
        publish(engine, after, gainDB: Float(Preamp.compute(after)), transition: EQ_SMOOTH)
        process(stream, buffer, start: 48_000, from: 48_000)
        let settled = peakDB(buffer[0][(48_000 + 38_400)...])
        let transition = peakDB(buffer[0][48_000..<(48_000 + 9_600)])
        #expect(transition <= max(previous, settled) + 0.5, "выброс \(transition - max(previous, settled)) дБ")
    }

    /// I1: bypass — тождество бит-в-бит, громкий трек не трогает даже лимитер; без bypass лимитер снова держит −1 dBFS.
    @Test func bypassIsBitExactAndSkipsLimiter() {
        for policy in [EQ_STATE_PER_TAP, EQ_STATE_SHARED] {
            let engine = eq_engine_create()!
            eq_engine_set_state_policy(engine, policy)
            publish(engine, [], transition: EQ_DIP, bypass: true)
            let stream = makeStream(engine)
            let loud = sine(1000, dbfs: -0.1, frames: 4_800)
            let first = ChannelBuffer([loud, loud])
            process(stream, first)
            #expect(Array(first[0]) == loud)                       // свежий фильтр: bypass сразу
            #expect(eq_limiter_hits(engine) == 0)

            publish(engine, [], transition: EQ_DIP)                // эквалайзер включили: тождество + лимитер
            let on = ChannelBuffer([loud, loud])
            process(stream, on, start: 4_800)
            #expect(peakDB(on[0][2_400...]) <= -0.95)
            #expect(eq_limiter_hits(engine) > 0)

            // Выключили посреди потока: провал, дно держится ещё lag48 кадров — линия задержки лимитера сливает хвост
            // спада тишиной (без обрыва), потом бит-в-бит.
            publish(engine, [], transition: EQ_DIP, bypass: true)
            let off = ChannelBuffer([loud, loud])
            process(stream, off, start: 9_600)
            #expect(Array(off[0][(1_440 + lag48)...]) == Array(loud[(1_440 + lag48)...]))
            #expect(peakDB(off[0][..<(1_440 + lag48)]) <= -0.1)     // провал без щелчка вверх
            #expect(off[0][720 + lag48 - 1] == 0)                   // линия слита: из неё вышел ноль дна спада
            #expect(abs(off[0][720 + lag48]) <= 0.002)              // обход начинает подъём с того же нуля
        }
    }

    /// I1: bypass и на пути «только громкость» (девятая fs) — без лимитера.
    @Test func bypassOnGainOnlyPathSkipsLimiter() {
        let engine = makeEngine([], policy: EQ_STATE_SHARED)
        for fs in [8_000.0, 11_025, 16_000, 22_050, 32_000, 44_100, 48_000, 96_000] {
            let s = eq_stream_create(engine, 0)!
            _ = eq_stream_prepare(s, fs, 2, true)
            eq_stream_destroy(s)
        }
        publish(engine, [], transition: EQ_DIP, bypass: true)
        let ninth = eq_stream_create(engine, 0)!
        defer { eq_stream_destroy(ninth) }
        #expect(eq_stream_prepare(ninth, 88_200, 2, true) == EQ_MODE_GAIN_ONLY)
        let loud = sine(1000, dbfs: -0.1, frames: 4_410, fs: 88_200)
        let buffer = ChannelBuffer([loud, loud])
        process(ninth, buffer)
        #expect(Array(buffer[0]) == loud)
    }
}
