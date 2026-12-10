import AVFoundation
import CEQ
@testable import Equalizer
import Foundation
import Testing

/// Стенд линии целиком (спека 2026-12-07, §4.6 п. 7, §7.1): громкость держится при движении ползунка и скачках.
@MainActor @Suite(.serialized)
struct LineRigTests {
    /// Три отрывка розового шума 10 с (сиды 7, 8, 9) после коррекции AirPods Pro 2, на −14 LUFS.
    static func excerpts() throws -> [[[Float]]] {
        let correction = try AutoEQ.builtin("airpods-pro-2").filters.map(Section.init)
        return [7, 8, 9].map { seed in
            let pink = StimuliTests.pink(seconds: 10, seed: UInt64(seed), amplitude: 0.5)
            let x = Stimuli.render([pink, pink], sections: correction)
            return Stimuli.scaled(x, -14 - LineLoudnessTests.lufs(x))
        }
    }

    /// Кратковременная громкость (окна 3 с, шаг 100 мс) по K-энергиям кадров 100 мс: (конец окна в кадрах, LUFS).
    static func shortTerm(_ channels: [[Float]]) -> [(end: Int, lufs: Double)] {
        var state = eq_kstate()
        eq_kstate_reset(&state)
        var steps: [Double] = []
        var pos = 0
        while pos + 4_800 <= channels[0].count {
            let sum = channels[0].withUnsafeBufferPointer { a in
                channels[1].withUnsafeBufferPointer { b in
                    var pointers: [UnsafePointer<Float>?] = [a.baseAddress! + pos, b.baseAddress! + pos]
                    return eq_kweight_block(&state, &pointers, 2, 4_800)
                }
            }
            steps.append(sum / 4_800)
            pos += 4_800
        }
        return (29..<steps.count).map { i in
            ((i + 1) * 4_800, -0.691 + 10 * log10(steps[(i - 29)...i].reduce(0, +) / 30))
        }
    }

    /// Ползунок проходит каждую ось 0 → 1 за 5 с (событие раз в 800 кадров), затем 10 скачков через куб через jump
    /// по 4 с: окна 3 с вне провалов — −14 ± 0,3 LUFS; щелчков нет — шаг сэмпла в провалах не больше, чем вне их.
    @Test func lineRigHoldsLoudness() throws {
        let excerpts = try Self.excerpts()
        let power = excerpts.map { LineLoudness.bandPower($0) }
        let rig = LineRig(manual: true)
        try rig.load(excerpts)
        defer { rig.stop() }
        var out: [[Float]] = [[], []]
        func render(_ frames: Int) throws {
            let chunk = try rig.renderManual(frames: frames)
            out[0] += chunk[0]
            out[1] += chunk[1]
        }
        var dips: [Range<Int>] = []
        rig.jump(gainsDB: [0, 0, 0, 0, 0], compensationDB: [0, 0, 0], excerpt: 0)
        try render(4_800)
        for axis in 0..<5 {
            let range = EQConstants.lineAxes[axis].range
            for k in 0...300 {
                var db = [0.0, 0, 0, 0, 0]
                db[axis] = range.lowerBound + Double(k) / 300 * (range.upperBound - range.lowerBound)
                rig.set(gainsDB: db, compensationDB: LineLoudness.compensation(power: power, gainsDB: db))
                try render(800)
            }
        }
        var rng = SplitMix64(state: 5)
        for k in 0..<10 {
            let db = EQConstants.lineAxes.map { Double.random(in: $0.range, using: &rng) }
            dips.append(out[0].count..<(out[0].count + 2 * 1_440 + 400))
            rig.jump(gainsDB: db, compensationDB: LineLoudness.compensation(power: power, gainsDB: db), excerpt: k % 3)
            try render(4 * 48_000)
        }
        let lag = Int(eq_limiter_latency_frames(48_000))
        var worst = 0.0, windows = 0
        for (end, lufs) in Self.shortTerm(out) where end - 30 * 4_800 >= 9_600 {
            let window = (end - 30 * 4_800 - lag - 2_000)..<end
            guard !dips.contains(where: { $0.overlaps(window) }) else { continue }
            windows += 1
            worst = max(worst, abs(lufs + 14))
        }
        #expect(windows > 100)
        #expect(worst <= 0.3, "худшее окно \(worst) LU")
        var dipStep: Float = 0, restStep: Float = 0
        for i in 1..<out[0].count {
            let step = abs(out[0][i] - out[0][i - 1])
            if dips.contains(where: { $0.contains(i) }) { dipStep = max(dipStep, step) } else { restStep = max(restStep, step) }
        }
        #expect(dipStep <= restStep)
    }

    /// Стенд в движке: узел один, stop — ни узла, ни состояния; отказ запуска — ошибка, утечки нет.
    @Test func loadAndStop() throws {
        let silent = Array(repeating: [[Float]](repeating: [Float](repeating: 0, count: 48_000), count: 2), count: 3)
        let rig = LineRig(manual: true)
        try rig.load(silent)
        #expect(rig.isLoaded && rig.attachedSourceNodes == 1 && rig.excerpt == 0)
        rig.select(2)
        _ = try rig.renderManual(frames: 4_800)
        #expect(rig.excerpt == 2)
        rig.stop()
        #expect(!rig.isLoaded && rig.attachedSourceNodes == 0)
        struct Refused: Error {}
        let failing = LineRig(manual: true) { _ in throw Refused() }
        #expect(throws: Refused.self) { try failing.load(silent) }
        #expect(!failing.isLoaded && failing.attachedSourceNodes == 0)
    }

    static let silent = Array(repeating: [[Float]](repeating: [Float](repeating: 0, count: 48_000), count: 2), count: 3)

    /// Не та форма отрывков — честная ошибка с причиной, а не падение; прежний стенд не тронут.
    @Test func loadRejectsWrongShape() throws {
        let ok = Self.silent[0], short = [ok[0], [Float](repeating: 0, count: 47_999)]
        let rig = LineRig(manual: true)
        for bad in [[ok, ok], [ok, ok, [ok[0]]], [ok, ok, short]] {
            let error = #expect(throws: LineRigError.self) { try rig.load(bad) }
            guard case .shape(let reason) = error else { Issue.record("не .shape: \(String(describing: error))"); continue }
            #expect(reason.hasPrefix("нужно 3 стерео-отрывка одной длины, а пришло \(bad.count): "))
        }
        #expect(!rig.isLoaded && rig.attachedSourceNodes == 0)
        try rig.load(Self.silent)
        #expect(throws: LineRigError.self) { try rig.load([ok]) }
        #expect(rig.isLoaded && rig.isRunning && rig.attachedSourceNodes == 1)
        rig.stop()
    }

    /// resume без отрывков (до load, после stop, после неудачной load) — `notLoaded`, пустой движок не стартует; с
    /// отрывками — через тот же шов запуска, что и load.
    @Test func resumeNeedsExcerptsAndUsesStartSeam() throws {
        let starts = EngineHolder()
        let rig = LineRig(manual: true) { starts.count += 1; try $0.start() }
        #expect(throws: LineRigError.notLoaded) { try rig.resume() }
        #expect(starts.count == 0 && !rig.isRunning)
        try rig.load(Self.silent)
        rig.pause()
        #expect(!rig.isRunning)
        try rig.resume()
        #expect(starts.count == 2 && rig.isRunning)
        rig.stop()
        #expect(throws: LineRigError.notLoaded) { try rig.resume() }
        #expect(starts.count == 2 && !rig.isRunning)
        struct Refused: Error {}
        let failing = LineRig(manual: true) { _ in throw Refused() }
        #expect(throws: Refused.self) { try failing.load(Self.silent) }
        #expect(throws: LineRigError.notLoaded) { try failing.resume() }
    }

    /// Стенд выброшен без stop(): deinit останавливает движок и снимает узел (и освобождает C-состояние).
    @Test func deinitStopsEngine() throws {
        let held = EngineHolder()
        do {
            let rig = LineRig(manual: true) { held.engine = $0; try $0.start() }
            try rig.load(Self.silent)
            #expect(held.engine?.isRunning == true && rig.attachedSourceNodes == 1)
        }
        let engine = try #require(held.engine)
        #expect(!engine.isRunning && !engine.attachedNodes.contains { $0 is AVAudioSourceNode })
    }

    /// Бюджет §4.10: офлайн 10 с стерео ≤ 50 мс на Mac (оптимизированная сборка, C — -O2).
    @Test(.enabled(if: Build.isOptimized)) func lineRigRealtime() throws {
        let excerpts = try Self.excerpts()
        let rig = LineRig(manual: true)
        try rig.load(excerpts)
        defer { rig.stop() }
        rig.jump(gainsDB: [3, -1, 1, -1.5, 1], compensationDB: [0, 0, 0], excerpt: 0)
        let clock = ContinuousClock()
        let start = clock.now
        _ = try rig.renderManual(frames: 480_000)
        let elapsed = clock.now - start
        #expect(elapsed <= .milliseconds(50), "10 с за \(elapsed)")
    }
}

/// Движок, который стенд отдал шву запуска, и число запусков.
@MainActor final class EngineHolder {
    var engine: AVAudioEngine?
    var count = 0
}
