import AVFoundation
import Core
@testable import Equalizer
import Foundation
import Packer
import Testing

@Suite(.cleansTemp)
struct StimuliTests {
    /// WAV в своей папке `stim-<UUID>/` (23–46 МБ): удаляется после теста (`.cleansTemp`), иначе — при выходе.
    static func tempWAV(_ channels: [[Float]]) throws -> URL {
        let dir = TempFiles.url("stim")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: "track.wav")
        try DiagnosticSignals.writeWAV(channels: channels, to: url)
        return url
    }

    /// Розовый шум уровнем dbfs (по пику ~ amplitude).
    static func pink(seconds: Int, seed: UInt64, amplitude: Float) -> [Float] {
        DiagnosticSignals.pinkNoise(frames: seconds * 48_000, seed: seed, amplitude: amplitude)
    }

    /// 0–60 с −30, 60–70 с −10, 70–120 с −30 → окно с 60 с (§7.1).
    @Test func loudestWindow() throws {
        let quiet = DiagnosticSignals.amplitude(dbfs: -30), loud = DiagnosticSignals.amplitude(dbfs: -10)
        let mono = Self.pink(seconds: 60, seed: 1, amplitude: quiet) + Self.pink(seconds: 10, seed: 2, amplitude: loud)
            + Self.pink(seconds: 50, seed: 3, amplitude: quiet)
        let url = try Self.tempWAV([mono, mono])
        let energies = try Stimuli.secondEnergies(of: url)
        #expect(energies.count == 120)
        #expect(Stimuli.windowStart(energies: energies) == 60)
        let excerpt = try Stimuli.load(url, startSecond: 60)
        #expect(excerpt.channels.count == 2 && excerpt.channels[0].count == 480_000)
        #expect(excerpt.channels[0][0] == mono[60 * 48_000])
    }

    @Test func windowRules() {
        #expect(Stimuli.windowStart(energies: Array(repeating: 1, count: 30)) == 7)          // < 35 с → 25 %
        #expect(Stimuli.windowStart(energies: Array(repeating: 1, count: 35)) == 15)         // ровно одно окно
        #expect(Stimuli.windowStart(energies: Array(repeating: 1, count: 35), taken: [15..<25]) == nil)
        // Один трек 120 с → 3 непересекающихся окна; трек 40 с → окна вплотную.
        let long = Stimuli.plan(energies: [Array(repeating: 1, count: 120)])
        #expect(long.map(\.start) == [15, 25, 35])
        let short = Stimuli.plan(energies: [Array(repeating: 1, count: 40)])
        #expect(short.map(\.start) == [15, 25, 5])
        let two = Stimuli.plan(energies: [Array(repeating: 1, count: 120), Array(repeating: 1, count: 120)])
        #expect(two.map(\.track) == [0, 1, 0] && two.map(\.start) == [15, 15, 25])
    }

    /// Розовый шум 10 с: A = коррекция, B = коррекция + (10, 6) → |L_A − L_B| ≤ 0,1 LU, пик ≤ −1 dBFS.
    @Test func levelMatchIsWithinTenthLU() {
        let noise = Self.pink(seconds: 10, seed: 7, amplitude: 0.5)
        let input = [noise, noise]
        let a = Stimuli.render(input, sections: ExampleA.correction)
        let b = Stimuli.render(input, sections: ExampleA.correction + TestRunner.taste(TastePoint(10, 6)))
        let matched = Stimuli.levelMatch(a, b, targetLUFS: -16.85)
        let la = Stimuli.measure(matched.a), lb = Stimuli.measure(matched.b)
        #expect(abs(la.lufs - lb.lufs) <= 0.1)
        #expect(la.peak <= -1 + 1e-3 && lb.peak <= -1 + 1e-3)
        #expect(matched.target <= -16.85)
    }

    /// Пик мешает: оба варианта ниже на одно и то же превышение, разность усилений прежняя.
    @Test func peakLowersBoth() {
        let noise = Self.pink(seconds: 10, seed: 9, amplitude: 0.9)
        let matched = Stimuli.levelMatch([noise, noise], [noise, noise].map { $0.map { $0 * 0.5 } }, targetLUFS: -6)
        #expect(abs((matched.gainB - matched.gainA) - 6.0206) < 0.01)
        #expect(matched.target < -6)
        #expect(Stimuli.measure(matched.a).peak <= -1 + 1e-3)
    }
}

@MainActor final class Refusal { var on = true }

@MainActor
struct ABRigTests {
    /// Офлайн-рендер стенда: A, затем выбор B — через 15 мс звучит B.
    @Test func switchesInManualMode() throws {
        let rig = ABRig(manual: true)
        defer { rig.stop() }
        let n = 48_000
        try rig.load(a: [Array(repeating: 0.25, count: n), Array(repeating: 0.25, count: n)],
                     b: [Array(repeating: -0.25, count: n), Array(repeating: -0.25, count: n)])
        let first = try rig.renderManual(frames: 4_096)
        #expect(abs(first[0][4_000] - 0.25) < 1e-4)
        rig.select(1)
        let second = try rig.renderManual(frames: 4_096)
        #expect(abs(second[0][1_000] - -0.25) < 1e-4)
        #expect(rig.position == 8_192)
    }

    /// M16: движок не запустился — узел отцеплен, состояние стенда освобождено, стенд снова годен.
    @Test func failedStartLeavesNothingBehind() throws {
        struct Refused: Error {}
        let refuse = Refusal()
        let rig = ABRig(manual: true, start: { engine in
            if refuse.on { throw Refused() }
            try engine.start()
        })
        defer { rig.stop() }
        let n = 48_000
        let a = [Array(repeating: Float(0.25), count: n), Array(repeating: Float(0.25), count: n)]
        #expect(throws: Refused.self) { try rig.load(a: a, b: a) }
        #expect(!rig.isLoaded)
        #expect(rig.attachedSourceNodes == 0)
        refuse.on = false
        try rig.load(a: a, b: a)
        #expect(rig.isLoaded)
        #expect(rig.attachedSourceNodes == 1)
        let out = try rig.renderManual(frames: 1_024)
        #expect(abs(out[0][1_000] - 0.25) < 1e-4)
    }
}

@MainActor
@Suite(.cleansTemp)
struct TestRunnerTests {
    /// Сквозной прогон: 1 трек, модельный слушатель (оптимум (5, 1)) → результат записан в профиль, эталон задан.
    @Test func runsWholeSession() async throws {
        let noise = StimuliTests.pink(seconds: 60, seed: 5, amplitude: 0.3)
        let url = try StimuliTests.tempWAV([noise, noise])
        let eq = EQController(paths: try ControllerTests.paths(RouteTests.start), log: { _ in },
                              output: RouteTests.airPods, volume: 0.5)
        let runner = TestRunner(eq: eq, tracks: [url], rig: ABRig(manual: true), random: SplitMix64(state: 3))
        #expect(runner.axes == .headphones)
        #expect(abs(runner.targetLUFS - -16.847) < 0.01)
        await runner.prepare()
        #expect(runner.stage == .volume)
        await runner.confirmVolume()
        #expect(eq.binding?.referenceVolume == 0.5)
        let listener = ModelListener(optimum: TastePoint(5, 1))
        var steps = 0
        while case .trial = runner.stage, let plan = runner.currentPlan {
            let r = listener.answer(plan.a, plan.b)
            await runner.answer(runner.isSwapped ? -r : r)
            steps += 1
        }
        guard case .done(let outcome) = runner.stage else { Issue.record("стадия \(runner.stage)"); return }
        #expect(steps >= 10)
        #expect(eq.activeProfile.lastTest?.result == outcome.result.taste)
        #expect(eq.activeProfile.taste == outcome.result.taste)
        #expect(ModelListener(optimum: TastePoint(5, 1)).utility(outcome.result) >= -1)
    }

    @Test func noTracksFails() async throws {
        let eq = EQController(paths: try ControllerTests.paths(), log: { _ in }, output: RouteTests.airPods, volume: 0.5)
        let runner = TestRunner(eq: eq, tracks: [], rig: ABRig(manual: true))
        await runner.prepare()
        #expect(runner.stage == .failed("Скачай хотя бы один трек"))
    }

    /// До пробы: 1 трек розового шума, отрывки готовы, громкость подтверждена.
    static func runnerAtFirstTrial() async throws -> (TestRunner, EQController) {
        let noise = StimuliTests.pink(seconds: 60, seed: 5, amplitude: 0.3)
        let url = try StimuliTests.tempWAV([noise, noise])
        let eq = EQController(paths: try ControllerTests.paths(RouteTests.start), log: { _ in },
                              output: RouteTests.airPods, volume: 0.5)
        let runner = TestRunner(eq: eq, tracks: [url], rig: ABRig(manual: true), random: SplitMix64(state: 3))
        await runner.prepare()
        await runner.confirmVolume()
        return (runner, eq)
    }

    /// M16: звонок посреди пробы — ответы не принимаются, возврат из фона пробу не перезапускает;
    /// «Продолжить» — та же проба с начала, ответы снова идут.
    @Test func interruptionHoldsTrialUntilContinue() async throws {
        let (runner, _) = try await Self.runnerAtFirstTrial()
        #expect(runner.stage == .trial(number: 1, confirmation: false))
        runner.interrupt()
        #expect(runner.isInterrupted)
        await runner.answer(2)
        #expect(runner.stage == .trial(number: 1, confirmation: false))
        await runner.resumeFromStart()
        #expect(runner.isInterrupted)
        await runner.resumeAfterInterruption()
        #expect(!runner.isInterrupted)
        #expect(runner.stage == .trial(number: 1, confirmation: false))
        await runner.answer(2)
        #expect(runner.stage == .trial(number: 2, confirmation: false))
    }

    /// Прерывание вне проб (вступление, итог) ничего не держит.
    @Test func interruptionOutsideTrialsIsIgnored() async throws {
        let eq = EQController(paths: try ControllerTests.paths(), log: { _ in }, output: RouteTests.airPods, volume: 0.5)
        let runner = TestRunner(eq: eq, tracks: [], rig: ABRig(manual: true))
        runner.interrupt()
        #expect(!runner.isInterrupted)
    }

    @Test func routeChangeAborts() async throws {
        let eq = EQController(paths: try ControllerTests.paths(), log: { _ in }, output: RouteTests.airPods, volume: 0.5)
        let runner = TestRunner(eq: eq, tracks: [], rig: ABRig(manual: true))
        runner.routeChanged(RouteTests.speaker)
        #expect(runner.stage == .failed("Наушники отключились — тест прерван"))
    }
}
