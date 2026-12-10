import CEQ
import Equalizer
import Foundation
import Packer
import Testing

/// Секции осей для стенда: вид, f и Q из `EQConstants.lineAxes`, усиление задаёт стенд.
let lineAxisSpecs: [eq_section_spec] = EQConstants.lineAxes.map { Section($0.kind, $0.freqHz, 0, q: $0.q).spec }
/// Задержка лимитера стенда на 48 кГц: выход отстаёт на столько кадров.
let lineLag = Int(eq_limiter_latency_frames(48_000))

/// Стенд над тремя отрывками (каналы L = R у каждого).
func makeLine(_ excerpts: [[Float]]) -> OpaquePointer? {
    let channels = ChannelBuffer(excerpts.flatMap { [$0, $0] })
    return channels.withConstPointers { pointers in
        lineAxisSpecs.withUnsafeBufferPointer { eq_line_create(pointers, Int32(excerpts[0].count), 48_000, $0.baseAddress) }
    }
}

/// Следующие frames кадров стенда, стерео.
func renderLine(_ state: OpaquePointer, _ frames: Int) -> [[Float]] {
    let out = ChannelBuffer(channels: 2, frames: frames)
    out.withPointers { eq_line_render(state, $0, 2, Int32(frames)) }
    return out.arrays
}

/// Стенд подбора поиском по линии, C (спека 2026-12-07, §4.3): создание, тишина на старте, звук = офлайн-эталон.
struct LineRigCTests {
    /// Отрывок короче двух швов (2 × 2400 кадров) и пустые указатели — NULL.
    @Test func createRejectsShort() {
        #expect(makeLine(Array(repeating: [Float](repeating: 0, count: 4_800), count: 3)) == nil)
        #expect(lineAxisSpecs.withUnsafeBufferPointer { eq_line_create(nil, 48_000, 48_000, $0.baseAddress) } == nil)
        let ok = makeLine(Array(repeating: [Float](repeating: 0, count: 4_801), count: 3))
        #expect(ok != nil)
        eq_line_destroy(ok)
        eq_line_destroy(nil)
    }

    /// Старт — из тишины подъёмом 30 мс (1440 кадров), дальше — отрывок как есть (оси 0 dB), с задержкой лимитера.
    @Test func startsSilentThenRises() throws {
        let dc = [Float](repeating: 0.1, count: 48_000)
        let line = try #require(makeLine([dc, dc, dc]))
        defer { eq_line_destroy(line) }
        let out = renderLine(line, 4_800)
        #expect(out[0][lineLag] == 0)
        #expect(abs(out[0][lineLag + 720] - 0.05) < 1e-4)                 // половина подъёма
        #expect(abs(out[0][lineLag + 1_500] - 0.1) < 1e-6 && abs(out[1][4_799] - 0.1) < 1e-6)
        #expect(eq_line_position(line) == 4_800 && eq_line_excerpt(line) == 0)
    }

    /// После jump: цели сразу, фильтры с нуля, отрывок с начала → выход = офлайн-рендер осей × 10^(G/20).
    @Test func steadyMatchesOffline() throws {
        let noise = DiagnosticSignals.pinkNoise(frames: 48_000, seed: 3, amplitude: 0.25)
        let line = try #require(makeLine([noise, noise, noise]))
        defer { eq_line_destroy(line) }
        let gains: [Float] = [3, -1, 1, -1.5, 1], comp: [Float] = [-0.5, -0.5, -0.5]
        eq_line_jump(line, gains, comp, 0)
        let out = renderLine(line, 12_000)
        let sections = zip(EQConstants.lineAxes, gains).map { Section($0.kind, $0.freqHz, Double($1), q: $0.q) }
        let reference = offline(sections, [noise])[0].map { $0 * Float(pow(10, -0.5 / 20)) }
        // Дно провала — кадр 0 (уровень уже 0): кадр i ≥ 1 играет позицию i − 1, полный уровень — с кадра 1441.
        let start = 1_441 + lineLag
        let got = out[0][start..<12_000], expected = reference[(start - lineLag - 1)..<(12_000 - lineLag - 1)]
        #expect(maxAbsDiff(got, expected) < 1e-5)
        #expect(eq_line_limiter_hits(line) == 0)
    }

    @Test func constantsMatchSwift() {
        #expect(EQ_LINE_RAMP_MS == EQConstants.lineRampMS && EQ_LINE_DIP_MS == EQConstants.lineDipMS)
        #expect(Int(EQ_LINE_AXES) == EQConstants.lineAxes.count && Int(EQ_LINE_EXCERPTS) == EQConstants.excerptCount)
    }

    /// Другой отрывок: провал 30 мс до нуля, на дне — отрывок 2 с начала, подъём 30 мс; позиция — от нуля.
    @Test func selectSwitchesAtBottom() throws {
        let line = try #require(makeLine([[Float](repeating: 0.1, count: 48_000), [Float](repeating: 0.2, count: 48_000),
                                          [Float](repeating: 0.3, count: 48_000)]))
        defer { eq_line_destroy(line) }
        _ = renderLine(line, 4_800)
        eq_line_select(line, 1)
        let out = renderLine(line, 4_800)[0]
        #expect(abs(out[lineLag] - 0.1) < 1e-6)                          // провал начался в этом блоке
        let bottom = try #require(out.indices.first { $0 >= lineLag && out[$0] == 0 })
        #expect((1_400...1_480).contains(bottom - lineLag))                // 30 мс вниз
        #expect(abs(out[bottom + 720] - 0.1) < 1e-3)                       // половина подъёма к 0,2
        #expect(abs(out[4_799] - 0.2) < 1e-6)
        #expect(eq_line_excerpt(line) == 1 && eq_line_position(line) < 4_800 - 1_400)
        let steps = zip(out.dropFirst(), out).map { abs($0 - $1) }
        #expect(steps.max()! < 0.3 / 1_000)                                // без щелчка: шаг < 0,3/1000 (подъём к 0,2 — 1,4·10⁻⁴)
        eq_line_select(line, 7)                                            // вне 0…2 — последний отрывок
        _ = renderLine(line, 4_800)
        #expect(eq_line_excerpt(line) == 2)
    }

    /// Новая цель — рампа 40 мс (1920 кадров), линейная в dB: компенсация 0 → −6 dB, в середине −3 dB.
    @Test func rampTakes40ms() throws {
        let dc = [Float](repeating: 0.1, count: 48_000)
        let line = try #require(makeLine([dc, dc, dc]))
        defer { eq_line_destroy(line) }
        _ = renderLine(line, 4_800)                                        // кратно 32: следующий кадр — начало блока
        eq_line_set(line, [0, 0, 0, 0, 0], [-6, -6, -6])
        let out = renderLine(line, 4_800)[0]
        #expect(abs(out[lineLag] - 0.1) < 1e-6)
        #expect(abs(out[lineLag + 960] - Float(0.1 * pow(10, -3.0 / 20))) < 1e-5)
        #expect(abs(out[lineLag + 1_920] - Float(0.1 * pow(10, -6.0 / 20))) < 1e-5)
        #expect(abs(out[4_799] - Float(0.1 * pow(10, -6.0 / 20))) < 1e-6)
    }

    /// Петля: после последнего кадра — кадр шва (2400 при 48 кГц); стык — равная мощность, без щелчка: шаг выхода у шва
    /// не больше полутора шагов вне его. Тон 997 Гц, а не 1000: у 1000 Гц конец и начало петли синфазны и стык без
    /// перекрёстного затухания тоже гладкий; у 997 Гц фазы расходятся на ≈ 54°, без затухания шаг у шва ≈ 5 × шага вне.
    @Test func loopSeam() throws {
        let tone = sine(997, dbfs: -12, frames: 48_000)
        let line = try #require(makeLine([tone, tone, tone]))
        defer { eq_line_destroy(line) }
        let out = renderLine(line, 48_000 + 4_800)[0]
        #expect(eq_line_position(line) == 2_400 + 4_800)
        func maxStep(_ x: ArraySlice<Float>) -> Float { zip(x.dropFirst(), x).map { abs($0 - $1) }.max()! }
        let seam = maxStep(out[(48_000 - 2_400 + lineLag)..<(48_000 + lineLag + 50)])
        #expect(seam <= 1.5 * maxStep(out[(3_000 + lineLag)..<40_000]))
    }

    /// Скачок через весь куб через jump: провал прячет его — шаг выхода в окне провала не больше полутора шагов вне его.
    @Test func jumpHidesStep() throws {
        let noise = DiagnosticSignals.pinkNoise(frames: 48_000, seed: 5, amplitude: 0.25)
        let line = try #require(makeLine([noise, noise, noise]))
        defer { eq_line_destroy(line) }
        eq_line_jump(line, [-4, -2.5, -2.5, -3, -3], [2, 2, 2], 0)
        let calm = renderLine(line, 9_600)[0]
        eq_line_jump(line, [6, 2.5, 2.5, 3, 3], [-2.5, -2.5, -2.5], 2)
        let jump = renderLine(line, 9_600)[0]
        let calmMax = zip(calm.dropFirst(3_000), calm.dropFirst(2_999)).map { abs($0 - $1) }.max()!
        let dipMax = zip(jump.dropFirst(), jump).prefix(3_000 + lineLag).map { abs($0 - $1) }.max()!
        #expect(dipMax <= calmMax * 1.5)
        #expect(eq_line_excerpt(line) == 2)
    }

    /// Цели вне ±24 dB зажимаются (`EQ_LINE_LIMIT_DB`): jump и set на ±100 dB и ±10⁹ звучат ровно как на ±24 dB.
    @Test func targetsClampTo24dB() throws {
        let noise = DiagnosticSignals.pinkNoise(frames: 48_000, seed: 4, amplitude: 0.25)
        func run(_ gains: [Float], _ comp: [Float], then next: [Float]) throws -> [Float] {
            let line = try #require(makeLine([noise, noise, noise]))
            defer { eq_line_destroy(line) }
            eq_line_jump(line, gains, comp, 0)
            let a = renderLine(line, 4_800)[0]
            eq_line_set(line, next, comp)
            return a + renderLine(line, 4_800)[0]
        }
        let m = Float(EQ_LINE_LIMIT_DB)
        #expect(m == 24)
        let wild = try run([100, -100, 1e9, -1e9, 30], [-100, -50, -1e9], then: [-100, 100, -30, 1e9, -1e9])
        let clamped = try run([m, -m, m, -m, m], [-m, -m, -m], then: [-m, m, -m, m, -m])
        #expect(wild == clamped && clamped.contains { $0 != 0 })
    }

    /// Провал прячет скачок (ceq.h: «на дне — цели сразу»): пока уровень спадает, звучит старый звук без изменений —
    /// огибающая тона 100 Гц не выше A · уровень (бас не ползёт к +6 dB на спаде); новый бас — только с дна: кадр за
    /// кадром = офлайн-рендер новых осей с нулевого состояния × подъём.
    @Test func jumpFadesOldSoundUnchanged() throws {
        let tone = sine(100, dbfs: -12, frames: 48_000), a = Float(pow(10, -12.0 / 20))
        let line = try #require(makeLine([tone, tone, tone]))
        defer { eq_line_destroy(line) }
        _ = renderLine(line, 9_600)                                        // кратно 32: провал — с первого кадра
        let gains: [Float] = [6, 0, 0, 0, 0]
        eq_line_jump(line, gains, [0, 0, 0], 0)
        let out = renderLine(line, 9_600)[0]
        let excess = (0..<1_440).map { k in abs(out[lineLag + k]) - a * Float(1 - Double(k) / 1_440) }.max()!
        #expect(excess <= 1e-4, "спад громче старого звука на \(excess)")
        let bottom = try #require(out.indices.first { $0 >= lineLag + 1_400 && out[$0] == 0 })
        #expect((lineLag + 1_439...lineLag + 1_441).contains(bottom))
        let sections = zip(EQConstants.lineAxes, gains).map { Section($0.kind, $0.freqHz, Double($1), q: $0.q) }
        let reference = offline(sections, [tone])[0]
        let expected = (0..<(9_600 - bottom)).map { j in reference[j] * Float(min(1, Double(j) / 1_440)) }
        #expect(maxAbsDiff(out[bottom...], expected) < 1e-5)
    }

    /// Усиления осей — та же рампа 40 мс, но ступенями: коэффициенты раз в 32 кадра по середине блока. Воздух (полка
    /// 12 кГц) 0 → +3 dB на тоне Найквиста ±0,1 (там у полки ровно её усиление): ступени не убывают, середина
    /// (+1,5 dB) — около 20 мс (960 кадров), +3 dB — к 40 мс (1920 кадров), не раньше.
    @Test func axisRampStepsTo40ms() throws {
        let nyquist = (0..<48_000).map { Float($0 % 2 == 0 ? 0.1 : -0.1) }
        let line = try #require(makeLine([nyquist, nyquist, nyquist]))
        defer { eq_line_destroy(line) }
        _ = renderLine(line, 4_800)                                        // кратно 32: следующий кадр — начало блока
        eq_line_set(line, [0, 0, 0, 0, 3], [0, 0, 0])
        let out = renderLine(line, 4_800)[0]
        let db = (0..<(4_800 - lineLag)).map { 20 * log10(Double(abs(out[lineLag + $0])) / 0.1) }
        let steps = stride(from: 0, to: 2_048, by: 32).map { db[$0 + 16] }      // середина каждого блока
        #expect(zip(steps.dropFirst(), steps).allSatisfy { $0 >= $1 - 1e-6 }, "ступени: \(steps)")
        #expect(abs(steps[0] - 3.0 * 16 / 1_920) < 0.005 && abs(steps[30] - 3.0 * 976 / 1_920) < 0.005)
        let half = try #require(db.firstIndex { $0 >= 1.5 })
        #expect((940...1_000).contains(half), "середина рампы — кадр \(half)")
        let full = try #require(db.firstIndex { $0 >= 3 - 1e-3 })
        #expect((1_920...1_930).contains(full), "конец рампы — кадр \(full)")
        #expect(db[full...].allSatisfy { abs($0 - 3) < 0.005 })                 // переход полки — ≤ 0,003 dB
    }
}
