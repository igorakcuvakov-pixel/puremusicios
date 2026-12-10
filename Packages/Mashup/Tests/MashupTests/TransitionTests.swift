import AVFoundation
import Foundation
import Library
import Testing
@testable import Mashup

/// Переходы «обмен баса» и «эхо» (G6): кривые гейнов, точка передачи низов, ровная сумма LR4, хвост эха 0,55
/// на долю, срез уходящего и полный вход входящего; совет перехода.
@Suite(.serialized, .cleansTemp)
struct TransitionTests {
    let mixer = MixerTests()
    static let rate = 48_000.0

    /// Стерео-файл из функции отсчёта (оба канала одинаковые).
    func signal(seconds: Double, _ f: (Int) -> Float) throws -> (url: URL, frames: Int) {
        let n = Int(seconds * Self.rate)
        let buffer = AVAudioPCMBuffer(pcmFormat: ClipRenderer.format, frameCapacity: AVAudioFrameCount(n))!
        buffer.frameLength = AVAudioFrameCount(n)
        for i in 0..<n {
            let v = f(i)
            buffer.floatChannelData![0][i] = v
            buffer.floatChannelData![1][i] = v
        }
        let url = TempFiles.url("sig", suffix: ".caf")
        let file = try AVAudioFile(forWriting: url, settings: ClipRenderer.format.settings,
                                   commonFormat: .pcmFormatFloat32, interleaved: false)
        try file.write(from: buffer)
        file.close()
        return (url, n)
    }

    func sine(_ hz: Double, _ amplitude: Float = 0.3) -> (Int) -> Float {
        { i in amplitude * Float(sin(2 * .pi * hz * Double(i) / Self.rate)) }
    }

    /// Амплитуда частоты `hz` на отрезке (Гёрцель).
    func level(_ x: [Float], _ hz: Double, from: Int, count: Int) -> Double {
        StemStorageTests.amplitude(of: hz, in: x[from..<(from + count)], rate: Self.rate)
    }

    /// Цепочка 120 BPM (доля = 24 000 кадров): A и B, переход `kind` длиной `beats`.
    func chain(_ kind: MashupClip.Transition, beats: Double, a: (url: URL, frames: Int), b: (url: URL, frames: Int),
               seconds: Double) -> MixPlan {
        var project = MashupProject(title: "T", bpm: 120)
        project.lanes = [MashupLane(kind: .chain, name: "Ц", clips: [
            mixer.clip("a", seconds: seconds), mixer.clip("b", seconds: seconds, transition: kind, beats: beats),
        ])]
        return MixPlan.make(MashupTimeline.layout(project), clips: ["a": a, "b": b])
    }

    // MARK: - Обмен баса

    @Test func bassSwapGainCurves() {
        let window = 16 * 24_000, swapAt = 8 * 24_000, swap = 24_000
        for x in stride(from: 0, through: window, by: 1_237) {
            let g = MixSession.bassSwapGains(x: x, window: window, swapAt: swapAt, swapFrames: swap)
            #expect(abs(g.outHigh * g.outHigh + g.inHigh * g.inHigh - 1) < 1e-5)   // верха: равная мощность
            #expect(abs(g.outLow * g.outLow + g.inLow * g.inLow - 1) < 1e-5)       // низы: равная мощность
            if x <= swapAt { #expect(g.outLow == 1 && g.inLow == 0) }              // до передачи бас у уходящего
            if x >= swapAt + swap { #expect(g.outLow < 1e-6 && g.inLow == 1) }     // после — у входящего
        }
        let start = MixSession.bassSwapGains(x: 0, window: window, swapAt: swapAt, swapFrames: swap)
        #expect(start.outHigh == 1 && start.inHigh == 0)
        let mid = MixSession.bassSwapGains(x: swapAt + swap / 2, window: window, swapAt: swapAt, swapFrames: swap)
        #expect(abs(mid.outLow - Float(sqrt(0.5))) < 1e-5 && abs(mid.inLow - Float(sqrt(0.5))) < 1e-5)
    }

    /// Передача низов — на средней сильной доле окна: 16 долей → доля 8; 8 → 4; окно в такт — середина.
    @Test func swapStartsOnTheMiddleDownbeat() throws {
        #expect(MixPlan.swapStartBeats(windowStart: 32, windowBeats: 16, meter: 4, swapBeats: 1) == 8)
        #expect(MixPlan.swapStartBeats(windowStart: 32, windowBeats: 8, meter: 4, swapBeats: 1) == 4)
        #expect(MixPlan.swapStartBeats(windowStart: 32, windowBeats: 4, meter: 4, swapBeats: 1) == 1.5)
        // Окно не с сильной доли: 30…46 — сильные доли 32, 36, 40, 44; середина 38 → 36 или 40 (ближе одинаково).
        let shifted = MixPlan.swapStartBeats(windowStart: 30, windowBeats: 16, meter: 4, swapBeats: 1)
        #expect(shifted == 6 || shifted == 10)

        let a = try mixer.dc(seconds: 16), b = try mixer.dc(seconds: 16)
        let plan = chain(.bassSwap, beats: 16, a: a, b: b, seconds: 16)
        #expect(plan.items[1].start == 16 * 24_000)                       // A 32 доли, окно 16
        #expect(plan.items[0].transitionOut == .bassSwap && plan.items[0].transitionOutFrames == 16 * 24_000)
        #expect(plan.items[1].inSwapAt == 8 * 24_000 && plan.items[0].outSwapAt == 8 * 24_000)
        #expect(plan.items[1].swapFrames == 24_000 && plan.items[0].swapFrames == 24_000)
    }

    /// LR4 150 Гц: сумма полос по амплитуде ровная ±0,1 дБ от 40 Гц до 10 кГц; полосы делят как надо.
    @Test func crossoverSumIsFlat() {
        for hz in [40.0, 100, 150, 220, 1_000, 10_000] {
            let crossover = Crossover(hz: MashupConstants.bassSwapCrossoverHz)
            let n = 96_000
            var sum = [Float](repeating: 0, count: n), low = sum, high = sum
            let x = sine(hz, 0.5)
            for i in 0..<n {
                var lowL = x(i), lowR = x(i), highL = x(i), highR = x(i)
                crossover.split(lowL: &lowL, lowR: &lowR, highL: &highL, highR: &highR)
                low[i] = lowL
                high[i] = highL
                sum[i] = lowL + highL
            }
            let tail = 48_000, count = 48_000
            let db = 20 * log10(level(sum, hz, from: tail, count: count) / 0.5)
            #expect(abs(db) < 0.1, "\(hz) Гц: \(db) дБ")
            if hz <= 40 { #expect(level(high, hz, from: tail, count: count) < 0.05) }
            if hz >= 1_000 { #expect(level(low, hz, from: tail, count: count) < 0.005) }
        }
    }

    /// Обмен баса в сведении: бас (60 Гц) уходящего держится до доли 8 окна и уходит за долю; верх (3 кГц)
    /// гаснет косинусом на всё окно. Входящий — зеркально.
    @Test func bassSwapHandsTheLowsOverAtTheMiddleDownbeat() throws {
        let tone: (Int) -> Float = { i in
            0.3 * Float(sin(2 * .pi * 60 * Double(i) / Self.rate)) + 0.2 * Float(sin(2 * .pi * 3_000 * Double(i) / Self.rate))
        }
        let music = try signal(seconds: 16, tone), silence = try signal(seconds: 16) { _ in 0 }
        let beat = 24_000, window0 = 16 * beat
        // Только уходящий звучит (входящий — тишина).
        let out = try mixer.mix(chain(.bassSwap, beats: 16, a: music, b: silence, seconds: 16))
        let probe = 9_600   // 0,2 с — 12 периодов 60 Гц
        #expect(abs(level(out, 60, from: window0 + 6 * beat, count: probe) - 0.3) < 0.01)         // до передачи
        #expect(level(out, 60, from: window0 + 10 * beat, count: probe) < 0.01)                   // после
        let highAt4 = level(out, 3_000, from: window0 + 4 * beat - probe / 2, count: probe)
        #expect(abs(highAt4 - 0.2 * cos(Double.pi / 2 * 0.25)) < 0.01)                          // cos на 1/4 окна
        // Только входящий.
        let incoming = try mixer.mix(chain(.bassSwap, beats: 16, a: silence, b: music, seconds: 16))
        #expect(level(incoming, 60, from: window0 + 6 * beat, count: probe) < 0.01)
        #expect(abs(level(incoming, 60, from: window0 + 10 * beat, count: probe) - 0.3) < 0.01)
        let inHighAt12 = level(incoming, 3_000, from: window0 + 12 * beat - probe / 2, count: probe)
        #expect(abs(inHighAt12 - 0.2 * sin(Double.pi / 2 * 0.75)) < 0.01)
    }

    // MARK: - Эхо

    /// Эхо 8 долей: всплеск в последней доле до среза повторяется каждую долю с 0,55 (−5,19 дБ), восьмой
    /// повтор — −41,5 дБ. Сухой звук после среза не звучит и в линию не попадает.
    @Test func echoTailDecaysByFeedbackEveryBeat() throws {
        let beat = 24_000, seconds = 16.0
        let burstPre = 0.1, burstPost = 0.3   // доли от начала доли
        var plan = chain(.echo, beats: 8, a: try signal(seconds: seconds) { _ in 0 }, b: try signal(seconds: seconds) { _ in 0 },
                         seconds: seconds)
        let cut = plan.items[0].outWindowStart               // A: 32 доли, окно 8 → срез на доле 24
        #expect(cut == 24 * beat && plan.items[0].echoDelayFrames == beat)
        #expect(plan.items[1].start == cut && plan.items[1].transitionIn == .echo)
        // A: 2 кГц всплески 50 мс — в последней доле до среза и в первой доле после (его слышно быть не должно).
        let burst: (Int) -> Float = { i in
            let pre = cut - beat + Int(burstPre * Double(beat)), post = cut + Int(burstPost * Double(beat))
            let inPre = i >= pre && i < pre + 2_400, inPost = i >= post && i < post + 2_400
            return inPre || inPost ? 0.5 * Float(sin(2 * .pi * 2_000 * Double(i) / Self.rate)) : 0
        }
        let a = try signal(seconds: seconds, burst), silence = try signal(seconds: seconds) { _ in 0 }
        plan = chain(.echo, beats: 8, a: a, b: silence, seconds: seconds)
        let out = try mixer.mix(plan)
        let preOffset = Int(burstPre * Double(beat)) + 600, postOffset = Int(burstPost * Double(beat)) + 600
        let original = level(out, 2_000, from: cut - beat + preOffset, count: 1_200)
        #expect(abs(original - 0.5) < 0.01)
        var previous = original
        for k in 1...7 {
            let echo = level(out, 2_000, from: cut + (k - 1) * beat + preOffset, count: 1_200)
            #expect(abs(echo / previous - 0.55) < 0.02, "повтор \(k): \(echo / previous)")
            previous = echo
        }
        // Восьмой повтор: −41,5 дБ (±0,5) — последняя доля окна, до анти-щелчка конца клипа.
        let eighth = level(out, 2_000, from: cut + 7 * beat + preOffset, count: 1_200)
        let db = 20 * log10(eighth / original)
        #expect(abs(db - 20 * log10(pow(0.55, 8))) < 0.5, "\(db) дБ")
        // Всплеск после среза — не звучит и не повторяется.
        #expect(level(out, 2_000, from: cut + postOffset, count: 1_200) < 0.002)
        #expect(level(out, 2_000, from: cut + beat + postOffset, count: 1_200) < 0.002)
        // До среза эха нет: в доле перед последней — тишина.
        #expect(level(out, 2_000, from: cut - 2 * beat + preOffset, count: 1_200) < 1e-4)
        // Куски другой длины дают тот же хвост.
        let other = try mixer.mix(plan, chunk: 1_000)
        #expect(zip(out, other).allSatisfy { abs($0 - $1) < 1e-6 })
    }

    /// Входящий при эхе — сразу в полный уровень (после анти-щелчка 20 мс), без нарастания на окно.
    @Test func echoIncomingEntersAtFullLevel() throws {
        let silence = try mixer.dc(0, seconds: 16), b = try mixer.dc(0.5, seconds: 16)
        let plan = chain(.echo, beats: 8, a: silence, b: b, seconds: 16)
        let out = try mixer.mix(plan)
        let start = plan.items[1].start
        #expect(abs(out[start + 1_000] - 0.5) < 1e-6)
        #expect(abs(out[start + 4 * 24_000] - 0.5) < 1e-6)
        #expect(abs(out[start + 480] - 0.25) < 0.01)    // анти-щелчок
    }

    // MARK: - Совет

    @Test func adviceEchoesAnOutgoingVocalIntoAnInstrumental() {
        var a = mixer.clip("a", seconds: 16), b = mixer.clip("b", seconds: 16)
        a.stems = ["vocals"]
        b.stems = ["bass", "drums", "other"]
        let echo = MashupMatcher.adviseTransition(previous: a, previousAnalysis: nil, incoming: b, incomingAnalysis: nil,
                                                  projectBPM: 120)
        #expect(echo.kind == .echo && echo.beats == 8)
        #expect(echo.reason.hasPrefix("эхо 2 такта"))
        // Весь трек на входе — вокал неизвестен: не эхо.
        b.stems = nil
        let plain = MashupMatcher.adviseTransition(previous: a, previousAnalysis: nil, incoming: b, incomingAnalysis: nil,
                                                   projectBPM: 120)
        #expect(plain.kind == .crossfade)
        #expect(MashupClip.Transition.allCases == [.cut, .crossfade, .filter, .bassSwap, .echo])
    }
}
