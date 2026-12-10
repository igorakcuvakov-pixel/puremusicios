import Foundation
import Testing
@testable import Mashup

/// Рубка Chopped & Screwed (план 24, срез 3): план на синтетической сетке, звук рубленого такта, рампы без щелчка,
/// старт с середины, без сетки — звено молчит.
@Suite
struct StyleChopTests {
    /// 120 BPM 4/4 при 48 кГц: такт 96 000 кадров, доля 24 000.
    static let bar = 96_000, beat = 24_000
    static func downbeats(_ bars: Int) -> [Int] { (0...bars).map { $0 * bar } }

    @Test func chopPlacementOnASyntheticGrid() {
        typealias S = ChopPlan.Switch
        let (bar, beat) = (Self.bar, Self.beat)
        let plan = ChopPlan.make(downbeats: Self.downbeats(12), meter: 4, everyBars: 4, stutter: false)
        // рубится последний такт каждой четвёрки: такты 3, 7, 11 — со второй доли задержка в долю, на сильной доле — 0
        var expected: [S] = []
        for k in [3, 7, 11] {
            expected.append(S(frame: k * bar + beat, delay: beat))
            expected.append(S(frame: (k + 1) * bar, delay: 0))
        }
        #expect(plan.switches == expected)
        #expect(plan.maxDelay == beat)

        let stutter = ChopPlan.make(downbeats: Self.downbeats(4), meter: 4, everyBars: 2, stutter: true)
        var stuttered: [S] = []
        for k in [1, 3] {
            stuttered.append(S(frame: k * bar + beat / 2, delay: beat / 2))
            stuttered.append(S(frame: k * bar + beat, delay: beat))
            stuttered.append(S(frame: (k + 1) * bar, delay: 0))
        }
        #expect(stutter.switches == stuttered)
    }

    /// Доля — от длины своего такта (темп плывёт), метр 3 — три доли; доля короче 0,1 с не рубится.
    @Test func chopFollowsBarLengthAndMeter() {
        let drifting = ChopPlan.make(downbeats: [0, 96_000, 200_000], meter: 4, everyBars: 2, stutter: false)
        #expect(drifting.switches == [ChopPlan.Switch(frame: 96_000 + 26_000, delay: 26_000),
                                      ChopPlan.Switch(frame: 200_000, delay: 0)])
        let waltz = ChopPlan.make(downbeats: [0, 72_000, 144_000], meter: 3, everyBars: 2, stutter: false)
        #expect(waltz.switches.first == ChopPlan.Switch(frame: 72_000 + 24_000, delay: 24_000))
        let tooFast = ChopPlan.make(downbeats: [0, 9_600, 19_200], meter: 4, everyBars: 2, stutter: true)
        #expect(tooFast.switches.isEmpty)
        #expect(ChopPlan.make(downbeats: [0], meter: 4, everyBars: 2, stutter: false).switches.isEmpty)
    }

    /// Каждая доля входа — своё значение; рубленый такт звучит как [1, 1, 2, 3], с заиканием — [½1, ½1, 1, 2, 3],
    /// следующий такт — свой (последняя доля рубленого пропала, сетка на месте).
    @Test(arguments: [false, true])
    func choppedBarRepeatsTheFirstBeat(_ stutter: Bool) {
        let bars = 3
        let input = (0..<(bars * Self.bar)).map { Float($0 / Self.beat + 1) * 0.01 }
        let grid = StyleGrid(downbeats: Self.downbeats(bars), meter: 4)
        var params = StyleParams()
        params.chop = StyleParams.Chop(everyBars: 2, stutter: stutter)
        let processor = StyleProcessor(params: params, grid: grid)
        let (out, _) = StyleModulationTests.run(processor, input, input)
        func value(at frame: Int) -> Int { Int((out[frame] * 100).rounded()) }   // номер доли входа (с 1)
        let mid = Self.beat / 2 + 300
        // такт 0 не рублен: доли 1…4
        #expect((0..<4).map { value(at: $0 * Self.beat + mid) } == [1, 2, 3, 4])
        // такт 1 рублен: доли 5, 5, 6, 7
        #expect((0..<4).map { value(at: Self.bar + $0 * Self.beat + mid) } == [5, 5, 6, 7])
        if stutter {
            // первая доля такта: обе половины — её первая половина
            #expect(value(at: Self.bar + 2_000) == 5 && value(at: Self.bar + Self.beat / 2 + 2_000) == 5)
        }
        // такт 2 — снова свой: доля 9 (8-я пропала)
        #expect(value(at: 2 * Self.bar + mid) == 9)
    }

    /// Рампа 5 мс: синус через рубку — скачок между соседними отсчётами не больше, чем у самого синуса (×1,5),
    /// в том числе на каждом переключении.
    @Test func chopSwitchesAreRamped() {
        let n = 4 * Self.bar
        let input = (0..<n).map { Float(0.5 * sin(2 * .pi * 220 * Double($0) / 48_000)) }
        let grid = StyleGrid(downbeats: Self.downbeats(4), meter: 4)
        var params = StyleParams()
        params.chop = StyleParams.Chop(everyBars: 2, stutter: true)
        let (out, _) = StyleModulationTests.run(StyleProcessor(params: params, grid: grid), input, input)
        let step = Float(2 * Double.pi * 220 / 48_000 * 0.5)
        var worst: Float = 0
        for i in 1..<n { worst = max(worst, abs(out[i] - out[i - 1])) }
        #expect(worst < step * 1.5, "\(worst) / \(step)")
    }

    /// Старт с середины рубленого такта: прогрев (доля + 50 мс) даёт тот же звук, что игра с начала.
    @Test func chopMidwayMatchesFromTheStart() {
        let n = 3 * Self.bar
        let input = (0..<n).map { Float(0.5 * sin(2 * .pi * 330 * Double($0) / 48_000)) }
        let grid = StyleGrid(downbeats: Self.downbeats(3), meter: 4)
        let params = StyleSetting(.choppedScrewed, intensity: 1).params.forClip
        let whole = StyleProcessor(params: params, grid: grid)
        #expect(whole.historyFrames == 2_400 + Self.beat)
        let (full, _) = StyleModulationTests.run(whole, input, input)
        let start = Self.bar + Self.beat + 5_000
        let part = StyleProcessor(params: params, grid: grid)
        let warmFrom = start - part.historyFrames
        let (warm, _) = StyleModulationTests.run(part, Array(input[warmFrom...]), Array(input[warmFrom...]), start: warmFrom)
        var worst: Float = 0
        for i in start..<n { worst = max(worst, abs(warm[i - warmFrom] - full[i])) }
        #expect(worst < 1e-6)
    }

    /// Без сетки рубке не по чему резать: звено не создаётся, звук как есть.
    @Test func noGridNoChop() {
        let params = StyleSetting(.choppedScrewed).params.forClip
        let input = (0..<10_000).map { Float($0 % 100) / 100 }
        let (out, _) = StyleModulationTests.run(StyleProcessor(params: params), input, input)
        #expect(out == input)
        #expect(StyleProcessor(params: params).historyFrames == 2_400)
    }

    /// «Сила» на ходу: план меняется, линия задержки та же — без пересоздания и без провала.
    @Test func intensityChangeKeepsTheLine() {
        let grid = StyleGrid(downbeats: Self.downbeats(16), meter: 4)
        let processor = StyleProcessor(params: StyleSetting(.choppedScrewed, intensity: 0).params, grid: grid)
        #expect(processor.historyFrames == 2_400 + Self.beat)
        processor.update(StyleSetting(.choppedScrewed, intensity: 1).params)
        #expect(processor.historyFrames == 2_400 + Self.beat)
    }
}
