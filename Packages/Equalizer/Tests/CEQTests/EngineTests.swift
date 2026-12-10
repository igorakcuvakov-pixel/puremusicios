import CEQ
import Equalizer
import Foundation
import Packer
import Synchronization
import Testing

/// Результаты потоков стресс-теста кольца: каждый пишет только свою ячейку.
final class RingTally: @unchecked Sendable {
    var torn = [0, 0, 0]
    var backwards = [0, 0, 0]
    var versions = [Set<UInt32>(), [], []]
}

/// `eq_engine *` для потоков стресс-теста: писатель и читатели кольца по замыслу ядра живут в разных потоках.
struct SharedEngine: @unchecked Sendable {
    let raw: OpaquePointer
}

/// Барьер старта и флаг конца для потоков стресс-теста.
final class RingSignals: Sendable {
    let readersStarted = Atomic<Int>(0)
    let writerDone = Atomic<Bool>(false)
}

struct EngineTests {
    /// Кольцо (§7.1): писатель публикует 100 000 блоков, 2 читателя — 0 рваных, версии не убывают.
    @Test func ringHasNoTornReads() {
        let shared = SharedEngine(raw: eq_engine_create()!)
        let tally = RingTally()
        // Свои потоки (не concurrentPerform): под нагрузкой пул мог выполнить работников по очереди, и читатели
        // не застали бы писателя. Писатель ждёт, пока оба читателя запустятся; читатели крутятся, пока он пишет.
        let signals = RingSignals()
        let finished = DispatchGroup()
        @Sendable func run(_ worker: Int) {
            let engine = shared.raw
            if worker == 0 {
                while signals.readersStarted.load(ordering: .acquiring) < 2 { sched_yield() }
                var specs = [eq_section_spec](repeating: eq_section_spec(), count: Int(EQ_SPEC_COUNT))
                for v in 1...100_000 {
                    let x = Float(v)
                    for i in specs.indices { specs[i] = eq_section_spec(kind: 1, freq_hz: x, gain_db: x, q: x) }
                    specs.withUnsafeBufferPointer { _ = eq_publish(engine, $0.baseAddress, x, EQ_SMOOTH, 0) }
                }
                signals.writerDone.store(true, ordering: .releasing)
                return
            }
            signals.readersStarted.add(1, ordering: .releasing)
            var last: UInt32 = 0
            var p = eq_params()
            var reads = 0
            while !signals.writerDone.load(ordering: .acquiring) || reads < 1_000 {
                reads += 1
                guard eq_debug_read_params(engine, &p) else { continue }
                if p.version < last { tally.backwards[worker] += 1 }
                last = p.version
                tally.versions[worker].insert(p.version)
                guard p.version > 0 else { continue }
                let v = Float(p.version)
                let whole = p.chain_gain_db == v && withUnsafeBytes(of: p.specs) { raw in
                    raw.bindMemory(to: eq_section_spec.self).allSatisfy { $0.freq_hz == v && $0.gain_db == v && $0.q == v }
                }
                if !whole { tally.torn[worker] += 1 }
            }
        }
        for worker in 0..<3 {
            finished.enter()
            let thread = Thread {
                run(worker)
                finished.leave()
            }
            thread.start()
        }
        finished.wait()
        #expect(tally.torn == [0, 0, 0])
        #expect(tally.backwards == [0, 0, 0])
        #expect(tally.versions[1].count > 100 && tally.versions[2].count > 100)   // читатели видели писателя в работе
    }

    /// Выключенный эквалайзер: все секции тождественны, 0 dB → вход × 0,5559 (Example E).
    @Test func identityAppliesItemGain() {
        let engine = makeEngine([])
        let stream = makeStream(engine, itemGainDB: -5.1)
        let x = sine(1000, dbfs: -6, frames: 4800)
        let buffer = ChannelBuffer([x, x])
        process(stream, buffer)
        #expect(maxAbsDiff(buffer[0], delayed(x.map { $0 * 0.5559043 })) <= 1e-6)
        #expect(eq_stream_applied_version(stream) == 1)
        #expect(Int(eq_stream_latency_frames(stream)) == lag48)        // лимитер истинного пика: 3 мс + детектор
    }

    /// Новый поток применяет блок сразу: Example A, преамп −10,57, трек −5,1.
    @Test func freshStreamAppliesBlockAtOnce() {
        let engine = makeEngine(ExampleA.all, gainDB: -10.566)
        let stream = makeStream(engine, itemGainDB: -5.1)
        let noise = DiagnosticSignals.pinkNoise(frames: 48_000, seed: 1)
        let buffer = ChannelBuffer([noise, noise])
        process(stream, buffer)
        let reference = offline(ExampleA.all, [noise], gainDB: -15.666)
        #expect(DiagnosticSignals.snrDB(reference: [delayed(reference[0])], test: [Array(buffer[0])]) >= 70)   // float32 против double
    }

    /// Плавный переход (ползунок): LSC 0 → +6 дБ за τ 20 мс, без щелчков.
    @Test func smoothTransition() {
        let engine = makeEngine([Section(.lowShelf, 105, 0, q: 0.7)])
        let stream = makeStream(engine)
        let x = sine(50, dbfs: -12, frames: 3 * 48_000)
        let buffer = ChannelBuffer([x, x])
        process(stream, buffer, to: 48_000)
        let shelf = [Section(.lowShelf, 105, 6, q: 0.7)]
        publish(engine, shelf, transition: EQ_SMOOTH)
        process(stream, buffer, start: 48_000, from: 48_000)
        let gain = Section.responseDB(shelf, at: 50)
        #expect(abs(peakDB(buffer[0][(2 * 48_000)...]) - (-12 + gain)) <= 0.05)
        let steps = zip(buffer[0].dropFirst(), buffer[0]).map { abs($0 - $1) }
        let steady = steps[(2 * 48_000)...].max()!
        let transition = steps[48_000..<(48_000 + 9_600)].max()!
        #expect(transition <= steady * 1.05)
        #expect(eq_stream_applied_version(stream) == 2)
    }

    /// Провал (профиль, bypass): 720 кадров вниз по старым коэффициентам, на дне — новые и ResetState, 720 вверх.
    /// Выход полного режима задержан лимитером на lag48 кадров.
    @Test func dipTransition() {
        let engine = makeEngine([])
        let stream = makeStream(engine)
        let x = sine(1000, dbfs: -6, frames: 9_600)
        let buffer = ChannelBuffer([x, x])
        process(stream, buffer, to: 480)
        let shelf = [Section(.lowShelf, 105, 6, q: 0.7)]
        publish(engine, shelf, gainDB: -3, transition: EQ_DIP)
        process(stream, buffer, start: 480, from: 480)            // дно 1199 попадает внутрь буфера [960, 1440)
        #expect(buffer[0][1199 + lag48] == 0)
        #expect(peakDB(buffer[0][480..<(1199 + lag48)]) <= -6 + 0.01)
        let tail = offline(shelf, [Array(x[1200...])], gainDB: -3)[0]
        #expect(maxAbsDiff(buffer[0][(1920 + lag48)...], tail[720...]) <= 1e-4)
        #expect(eq_stream_applied_version(stream) == 2)
    }

    /// Перемотка: timeRange не совпал с ожидаемым → ResetState. Без разрыва — состояние тянется.
    @Test func seekResetsState() {
        let shelf = [Section(.lowShelf, 105, 10, q: 0.7)]
        let engine = makeEngine(shelf, gainDB: -12)
        let a = sine(50, dbfs: -6, frames: 48_000)
        let b = sine(50, dbfs: -6, frames: 9_600, phase: .pi)
        let fresh = offline(shelf, [b], gainDB: -12)[0]

        let seeking = makeStream(engine)
        process(seeking, ChannelBuffer([a, a]))
        let afterSeek = ChannelBuffer([b, b])
        process(seeking, afterSeek, start: 500_000)
        #expect(maxAbsDiff(afterSeek[0], delayed(fresh)) <= 1e-3)       // точность float32; линия лимитера чистая

        let continuous = makeStream(engine)
        process(continuous, ChannelBuffer([a, a]))
        let joined = ChannelBuffer([b, b])
        process(continuous, joined, start: 48_000)
        #expect(maxAbsDiff(joined[0][..<2400], delayed(fresh)[..<2400]) > 1e-2)
    }

    /// Стык A→B на непрерывном синусе 50 Hz с LSC +10: ошибка первых 2400 кадров B против эталона. Начало B — хвост A
    /// из линии задержки лимитера (lag48 кадров): при P2 он звучит, а не теряется.
    func joinError(_ policy: eq_state_policy) -> Float {
        let shelf = [Section(.lowShelf, 105, 10, q: 0.7)]
        let engine = makeEngine(shelf, gainDB: -10, policy: policy)
        eq_engine_set_join_window(engine, 3_600)                  // окно стыка не зависит от загрузки Mac (M18c)
        let x = sine(50, dbfs: -6, frames: 288_000)
        let cut = 144_123
        let a = makeStream(engine)
        let b = makeStream(engine)
        let first = ChannelBuffer([Array(x[..<cut]), Array(x[..<cut])])
        let second = ChannelBuffer([Array(x[cut...]), Array(x[cut...])])
        process(a, first)
        process(b, second)                                        // B начинается со своего нуля
        let reference = offline(shelf, [x], gainDB: -10)[0]
        return maxAbsDiff(second[0][..<(lag48 + 2400)], reference[(cut - lag48)..<(cut + 2400)])
    }

    @Test func sharedStateContinuesAcrossJoin() {
        #expect(joinError(EQ_STATE_SHARED) <= 3e-4)
    }

    @Test func perTapStateRestartsAtJoin() {
        #expect(joinError(EQ_STATE_PER_TAP) > 1e-2)
    }

    /// Лимитер в потоке: статика по истинному пику (колено с запасом детектора) и счётчик срабатываний (gr < −0,1 дБ).
    @Test func limiterThroughStream() {
        for (dbfs, hit) in [(-2.5, false), (-1.7, false), (-0.5, true), (0.5, true)] {
            let engine = makeEngine([])
            let stream = makeStream(engine)
            let x = sine(1000, dbfs: dbfs, frames: 9_600)
            let buffer = ChannelBuffer([x, x])
            process(stream, buffer)
            let want = dbfs + eq_limiter_static_gr_db(dbfs + EQ_LIM_TP_MARGIN_DB)
            #expect(abs(peakDB(buffer[0][4_800...]) - want) <= 0.03, "\(dbfs) dBFS")   // пик сэмплов 1 кГц ≈ истинный
            #expect((eq_limiter_hits(engine) > 0) == hit, "\(dbfs) dBFS")
        }
    }

    /// Упреждение: выброс +0,5 dBFS ослаблен уже в кадре, где выходит из линии (−1,1 dBTP), отпускание τ 100 мс:
    /// через 600 мс ≥ −0,005 дБ.
    @Test func limiterRelease() {
        let engine = makeEngine([])
        let stream = makeStream(engine)
        var x = [Float](repeating: 0, count: 28_801 + lag48)
        x[0] = Float(pow(10, 0.5 / 20))
        let buffer = ChannelBuffer([x, x])
        process(stream, buffer, to: lag48 + 1)
        let gr = Double(eq_stream_limiter_gr_db(stream))
        #expect(abs(gr - eq_limiter_static_gr_db(0.5 + EQ_LIM_TP_MARGIN_DB)) <= 1e-4)
        #expect(abs(peakDB(buffer[0][lag48...lag48]) - (EQ_LIM_CEILING_DBTP - EQ_LIM_TP_MARGIN_DB)) <= 1e-4)
        #expect(buffer[0][..<lag48].allSatisfy { $0 == 0 })
        process(stream, buffer, start: Int64(lag48 + 1), from: lag48 + 1)
        let released = eq_stream_limiter_gr_db(stream)
        #expect(released >= -0.005 && released < 0)
    }

    /// Не float32 или перемежённый: звук не трогается (§6.1).
    @Test func unsupportedFormatPassesThrough() {
        let engine = makeEngine([Section(.lowShelf, 105, 6, q: 0.7)])
        let stream = eq_stream_create(engine, -6)!
        #expect(eq_stream_prepare(stream, 48_000, 2, false) == EQ_MODE_PASSTHROUGH)
        let x = sine(50, dbfs: -12, frames: 4800)
        let buffer = ChannelBuffer([x, x])
        process(stream, buffer)
        #expect(Array(buffer[0]) == x)
        #expect(eq_engine_status(engine).last_mode == EQ_MODE_PASSTHROUGH.rawValue)
    }

    /// P2: восемь пар (fs, каналы) — сетапы; девятая — только громкость трека.
    @Test func ninthSampleRateIsGainOnly() {
        let engine = makeEngine([Section(.lowShelf, 105, 6, q: 0.7)], policy: EQ_STATE_SHARED)
        for fs in [8_000.0, 11_025, 16_000, 22_050, 32_000, 44_100, 48_000, 96_000] {
            let stream = eq_stream_create(engine, 0)!
            #expect(eq_stream_prepare(stream, fs, 2, true) == EQ_MODE_FULL)
            eq_stream_destroy(stream)
        }
        let ninth = eq_stream_create(engine, -6)!
        #expect(eq_stream_prepare(ninth, 88_200, 2, true) == EQ_MODE_GAIN_ONLY)
        let x = sine(50, dbfs: -12, frames: 4_410, fs: 88_200)
        let buffer = ChannelBuffer([x, x])
        process(ninth, buffer)
        #expect(maxAbsDiff(buffer[0], x.map { $0 * 0.5011872 }) <= 1e-6)
        let status = eq_engine_status(engine)
        #expect(status.last_mode == EQ_MODE_GAIN_ONLY.rawValue)
        #expect(status.last_sample_rate == 88_200)
    }

    /// specs канал-major: L получает свои секции, R — свои; моно берёт L.
    @Test func channelSpecsAreChannelMajor() {
        let engine = eq_engine_create()!
        let shelf = Section(.lowShelf, 105, 6, q: 0.7)
        var specs = Section.channelSpecs([])
        specs[0] = shelf.spec                                    // канал L, секция 0
        specs.withUnsafeBufferPointer { _ = eq_publish(engine, $0.baseAddress, 0, EQ_DIP, 0) }
        let x = sine(50, dbfs: -12, frames: 4800)
        let reference = offline([shelf], [x])[0]

        let stereo = makeStream(engine)
        let both = ChannelBuffer([x, x])
        process(stereo, both)
        #expect(maxAbsDiff(both[0], delayed(reference)) <= 1e-4)
        #expect(maxAbsDiff(both[1], delayed(x)) <= 1e-6)

        let mono = makeStream(engine, channels: 1)
        let one = ChannelBuffer([x])
        process(mono, one)
        #expect(maxAbsDiff(one[0], delayed(reference)) <= 1e-4)
    }

    #if os(macOS)
    /// Скан символов RT-единиц (§7.1).
    @Test func rtUnitsHaveNoForbiddenSymbols() throws {
        let package = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let script = package.deletingLastPathComponent().deletingLastPathComponent().appending(path: "Tools/check-rt-symbols.sh")
        let process = Process()
        process.executableURL = URL(filePath: "/bin/bash")
        process.arguments = [script.path(percentEncoded: false),
                             package.appending(path: "Sources/CEQ").path(percentEncoded: false)]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        #expect(process.terminationStatus == 0, "\(output)")
        #expect(output.contains("RT OK eq_rt.c"))
    }
    #endif
}
