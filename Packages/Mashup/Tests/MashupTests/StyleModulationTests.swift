import AVFoundation
import Foundation
import Testing
@testable import Mashup

/// Звенья стилей среза 2 (план 24): 8D (равная мощность, непрерывность, стык оборота, такты), треск (уровень,
/// детерминизм, затухание), ФНЧ lo-fi и «Из другой комнаты», бит-краш, сатурация, линейность по дорожкам, подложка превью.
@Suite(.cleansTemp)
struct StyleModulationTests {
    static let sr = 48_000

    /// Прогнать процессор по стерео-сигналу кусками по 4096 кадров с кадра `start`.
    static func run(_ processor: StyleProcessor, _ left: [Float], _ right: [Float], start: Int = 0) -> ([Float], [Float]) {
        var l = left, r = right
        l.withUnsafeMutableBufferPointer { lp in
            r.withUnsafeMutableBufferPointer { rp in
                var i = 0
                while i < lp.count {
                    let n = min(4_096, lp.count - i)
                    processor.process(lp.baseAddress! + i, rp.baseAddress! + i, count: n, at: start + i)
                    i += n
                }
            }
        }
        return (l, r)
    }

    static func sine(_ hz: Double, seconds: Double, amplitude: Double = 0.5) -> [Float] {
        (0..<Int(seconds * Double(sr))).map { Float(amplitude * sin(2 * .pi * hz * Double($0) / Double(sr))) }
    }

    static func rmsDB(_ x: ArraySlice<Float>) -> Double {
        let sum = x.reduce(0.0) { $0 + Double($1) * Double($1) }
        return 10 * log10(max(sum / Double(max(x.count, 1)), 1e-30))
    }

    // MARK: - 8D

    /// Панорама равной мощности: gL² + gR² = 1 при любой ширине и положении; в центре — по 1/√2, справа до упора — 0 и 1.
    @Test func eightDPanLawIsEqualPower() {
        for width in [0.55, 0.8, 0.95, 1] {
            for step in 0...200 {
                let x = Double(step) / 100 - 1
                let g = Panner8D.gains(x: x, width: width)
                #expect(abs(g.left * g.left + g.right * g.right - 1) < 1e-12)
            }
        }
        let center = Panner8D.gains(x: 0, width: 0.8)
        #expect(abs(center.left - 0.5.squareRoot()) < 1e-12 && abs(center.right - 0.5.squareRoot()) < 1e-12)
        let right = Panner8D.gains(x: 1, width: 1)
        #expect(abs(right.left) < 1e-12 && abs(right.right - 1) < 1e-12)
    }

    /// Источник действительно обходит голову: справа (θ = π/2) правое ухо громче, слева — левое, спереди — поровну.
    @Test func eightDMovesTheSourceAroundTheHead() {
        let pan = StyleParams.Pan8D(width: 0.95, maxITDms: 0.66, shadowHz: 2_500, periodSeconds: 1)
        let panner = Panner8D(pan, speed: 1, grid: nil)
        var at: [Int: (Float, Float)] = [:]
        for f in 0..<Self.sr {
            var l: Float = 0.5, r: Float = 0.5   // постоянный сигнал: видны только гейны
            panner.process(&l, &r, frame: f)
            if [0, 12_000, 36_000].contains(f) { at[f] = (l, r) }
        }
        let side = at[12_000]!, other = at[36_000]!
        #expect(side.1 > 10 * side.0)           // справа
        #expect(other.0 > 10 * other.1)         // слева
        #expect(abs(panner.azimuth(frame: 12_000) - .pi / 2) < 1e-9)
        #expect(abs(panner.azimuth(frame: Self.sr) - 0) < 1e-9)   // оборот замкнулся
    }

    /// Нет щелчков: синус 440 Гц через 8D три оборота подряд (два стыка) — скачок между соседними отсчётами не больше,
    /// чем у самого синуса (с запасом на усиление √2 сбоку), и у стыка оборота — так же.
    @Test func eightDIsContinuousAcrossTheWrap() {
        let pan = StyleParams.Pan8D(width: 0.95, maxITDms: 0.66, shadowHz: 2_500, periodSeconds: 1)
        let processor = StyleProcessor(params: { var p = StyleParams(); p.pan8D = pan; return p }())
        let input = Self.sine(440, seconds: 3)
        let (l, r) = Self.run(processor, input, input)
        let sineStep = Float(2 * Double.pi * 440 / Double(Self.sr) * 0.5)   // наибольший шаг входа
        var worst: Float = 0
        for i in 1..<l.count {
            worst = max(worst, abs(l[i] - l[i - 1]), abs(r[i] - r[i - 1]))
        }
        #expect(worst < sineStep * 1.5, "\(worst) / \(sineStep)")
        for wrap in [Self.sr, 2 * Self.sr] {
            let jump = max(abs(l[wrap] - l[wrap - 1]), abs(r[wrap] - r[wrap - 1]))
            #expect(jump < sineStep * 1.5, "стык \(wrap): \(jump)")
        }
        // постоянный сигнал: огибающая гладкая, на стыке тоже
        let dc = [Float](repeating: 0.5, count: 2 * Self.sr + 10)
        let fresh = StyleProcessor(params: { var p = StyleParams(); p.pan8D = pan; return p }())
        let (dl, dr) = Self.run(fresh, dc, dc)
        var dcWorst: Float = 0
        for i in 100..<dl.count { dcWorst = max(dcWorst, abs(dl[i] - dl[i - 1]), abs(dr[i] - dr[i - 1])) }
        #expect(dcWorst < 1e-3, "\(dcWorst)")
    }

    /// С сеткой оборот — целое число тактов около 10 с: 120 BPM 4/4 (такт 2 с) → 5 тактов; 128 BPM → 5 тактов = 9,375 с.
    @Test func eightDRotationLocksToBars() {
        let pan = StyleSetting(.eightD).params.pan8D!
        let grid120 = StyleGrid.project(bpm: 120, meter: 4, totalFrames: 60 * Self.sr)
        #expect(Panner8D(pan, speed: 1, grid: grid120).periodFrames == 10 * Double(Self.sr))
        let grid128 = StyleGrid.project(bpm: 128, meter: 4, totalFrames: 60 * Self.sr)
        #expect(abs(Panner8D(pan, speed: 1, grid: grid128).periodFrames - 9.375 * Double(Self.sr)) < 1)
        let grid100 = StyleGrid.project(bpm: 100, meter: 3, totalFrames: 60 * Self.sr)   // такт 1,8 с → 6 тактов
        #expect(abs(Panner8D(pan, speed: 1, grid: grid100).periodFrames - 10.8 * Double(Self.sr)) < 1)
        #expect(Panner8D(pan, speed: 1, grid: nil).periodFrames == 10 * Double(Self.sr))
    }

    // MARK: - Треск

    /// Подложка lo-fi держит уровень таблицы (±1,5 дБ RMS), пик — щелчки — не выше уровня + 24 дБ и −6 dBFS.
    @Test(arguments: [0.0, 0.5, 1.0])
    func crackleStaysWithinItsLevel(_ intensity: Double) {
        let crackle = StyleSetting(.lofi, intensity: intensity).params.crackle!
        let bed = CrackleBed(crackle)
        let n = 10 * Self.sr
        var l = [Float](repeating: 0, count: n), r = l
        l.withUnsafeMutableBufferPointer { lp in
            r.withUnsafeMutableBufferPointer { rp in
                var i = 0
                while i < n {
                    let k = min(4_096, n - i)
                    bed.add(lp.baseAddress! + i, rp.baseAddress! + i, count: k, at: i)
                    i += k
                }
            }
        }
        let settled = Self.sr / 2   // нарастание 30 мс давно прошло
        for channel in [l, r] {
            let level = Self.rmsDB(channel[settled...])
            #expect(abs(level - crackle.levelDB) < 1.5, "\(intensity): \(level) дБ при цели \(crackle.levelDB)")
            let peak = 20 * log10(Double(channel.map { abs($0) }.max() ?? 0))
            #expect(peak < crackle.levelDB + 24 && peak < -6, "\(intensity): пик \(peak)")
        }
        #expect(l.allSatisfy(\.isFinite) && r.allSatisfy(\.isFinite))
    }

    /// Шум — по кадру выхода: одинаков у двух подложек; затихает после выключения стиля; без стиля — тишина.
    @Test func crackleIsDeterministicAndFadesOut() {
        let crackle = StyleSetting(.lofi).params.crackle!
        func render(_ bed: CrackleBed, from: Int, count: Int) -> [Float] {
            var l = [Float](repeating: 0, count: count), r = l
            l.withUnsafeMutableBufferPointer { lp in
                r.withUnsafeMutableBufferPointer { rp in bed.add(lp.baseAddress!, rp.baseAddress!, count: count, at: from) }
            }
            return l
        }
        let a = CrackleBed(crackle), b = CrackleBed(crackle)
        #expect(render(a, from: 96_000, count: 24_000) == render(b, from: 96_000, count: 24_000))
        a.set(nil)
        let fading = render(a, from: 120_000, count: 24_000)
        #expect(fading[..<2_000].contains { $0 != 0 })            // затихает плавно, не обрывом
        #expect(fading[14_400...].allSatisfy { abs($0) < 1e-5 })   // через 300 мс — тишина
        #expect(render(CrackleBed(nil), from: 0, count: 4_096).allSatisfy { $0 == 0 })
        // конец рендера: последние 100 мс затихают к нулю
        let end = CrackleBed(crackle)
        _ = render(end, from: 0, count: 24_000)
        var l = [Float](repeating: 0, count: 4_800), r = l
        l.withUnsafeMutableBufferPointer { lp in
            r.withUnsafeMutableBufferPointer { rp in
                end.add(lp.baseAddress!, rp.baseAddress!, count: 4_800, at: 24_000, fadeOutEnd: 28_800)
            }
        }
        #expect(abs(l[4_799]) < 1e-3 && l[..<480].contains { abs($0) > 1e-3 })
    }

    // MARK: - Фильтры и нелинейности

    /// Lo-fi (сила 0,5): ФНЧ 4,5 кГц — 1 кГц проходит (±1 дБ), 10 кГц на выходе минимум на 12 дБ тише 1 кГц
    /// (с бит-крашем и wow на пути).
    @Test func loFiFilterResponse() {
        let params = StyleSetting(.lofi).params
        func level(_ hz: Double) -> Double {
            let input = Self.sine(hz, seconds: 1)
            let (l, _) = Self.run(StyleProcessor(params: params), input, input)
            return Self.rmsDB(l[24_000...]) - Self.rmsDB(input[24_000...])
        }
        let low = level(1_000), high = level(10_000)
        #expect(abs(low) < 1, "\(low)")
        #expect(high - low < -12, "\(high) vs \(low)")
        let lp = Biquad(.lowPass(q: 0.7071), hz: params.lowPassHz!)
        #expect(abs(lp.magnitudeDB(at: 4_500) + 3.01) < 0.1)
    }

    /// «Из другой комнаты» (0,5): ФНЧ 24 дБ/окт на 800 Гц — 200 Гц проходит (±0,5 дБ), 3,2 кГц (две октавы) глушится
    /// больше чем на 40 дБ.
    @Test func anotherRoomIsSteep() {
        let params = StyleSetting(.anotherRoom).params
        func level(_ hz: Double) -> Double {
            let input = Self.sine(hz, seconds: 1)
            let (l, _) = Self.run(StyleProcessor(params: params), input, input)
            return Self.rmsDB(l[24_000...]) - Self.rmsDB(input[24_000...])
        }
        #expect(abs(level(200)) < 0.5)
        #expect(level(3_200) < -40)
    }

    /// Бит-краш: 9 бит — значения кратны 1/256; удержание 3 — тройки по кадру контента (кадр % 3 == 0 — новый отсчёт).
    @Test func bitcrusherQuantizesAndHolds() {
        var crusher = Bitcrusher(bits: 9, hold: 3)
        var out: [Float] = []
        for f in 0..<30 {
            var l = Float(sin(Double(f) * 0.37)) * 0.8, r = l
            crusher.process(&l, &r, frame: f)
            out.append(l)
        }
        #expect(out.allSatisfy { ($0 * 256).rounded() == $0 * 256 })
        for k in stride(from: 0, to: 30, by: 3) { #expect(out[k] == out[k + 1] && out[k] == out[k + 2]) }
    }

    /// Сатурация: полная шкала остаётся полной, тихое громче на drive / tanh(drive), перегруз упирается в потолок.
    @Test func saturationKeepsFullScale() {
        let sat = Saturator(drive: 2.5)
        var l: Float = 1, r: Float = -1
        sat.process(&l, &r)
        #expect(abs(l - 1) < 1e-6 && abs(r + 1) < 1e-6)
        var quiet: Float = 0.001, q2: Float = 0
        sat.process(&quiet, &q2)
        #expect(abs(Double(quiet) / 0.001 - 2.5 / tanh(2.5)) < 1e-3)
        var hot: Float = 4, h2: Float = 0
        sat.process(&hot, &h2)
        #expect(hot < 1.02)
    }

    /// Линейные звенья (wow, хорус, ФНЧ, 8D) одинаковы на каждой дорожке и зависят только от кадра контента:
    /// сумма обработанных дорожек = обработанная сумма (так звучит превью по дорожкам и рендер по сумме).
    @Test(arguments: [StylePreset.vaporwave, .eightD, .anotherRoom, .choppedScrewed])
    func linearStylesOnLanesSumToTheStyledSum(_ preset: StylePreset) {
        let params = StyleSetting(preset, intensity: 1).params
        let grid = StyleGrid.project(bpm: 120, meter: 4, totalFrames: 2_000_000)   // такт 11 (1 056 000…) рублен
        let a = Self.sine(330, seconds: 0.5), b = Self.sine(1_250, seconds: 0.5, amplitude: 0.3)
        let sum = zip(a, b).map { $0 + $1 }
        let start = 1_000_000   // фаза модуляций — от кадра контента, не от начала рендера
        let (al, ar) = Self.run(StyleProcessor(params: params, grid: grid), a, a, start: start)
        let (bl, br) = Self.run(StyleProcessor(params: params, grid: grid), b, b, start: start)
        let (sl, sr) = Self.run(StyleProcessor(params: params, grid: grid), sum, sum, start: start)
        var worst: Float = 0
        for i in 0..<sum.count {
            worst = max(worst, abs(al[i] + bl[i] - sl[i]), abs(ar[i] + br[i] - sr[i]))
        }
        #expect(worst < 1e-4, "\(preset): \(worst)")
    }

    // MARK: - Подложка превью

    /// Превью: плеер подложки подключён к «посту» (после varispeed и реверба); источник подложки даёт треск lo-fi,
    /// без стиля — тишину, и не кончается.
    @Test func previewBedFollowsTheStyle() throws {
        let graph = LiveMixGraph()
        let point = graph.engine.outputConnectionPoints(for: graph.bed, outputBus: 0).first
        #expect(point?.node === graph.post)
        let source = BedSource(params: nil, startFrame: 0)
        let buffer = AVAudioPCMBuffer(pcmFormat: ClipRenderer.format, frameCapacity: 4_096)!
        #expect(try source.render(into: buffer) == 4_096)
        #expect(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: 4_096).allSatisfy { $0 == 0 })
        source.updateStyle(StyleSetting(.lofi).params)
        for _ in 0..<12 { _ = try source.render(into: buffer) }
        let level = Self.rmsDB(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: 4_096).map { $0 }[...])
        #expect(level > -48 && level < -30, "\(level)")
    }
}
