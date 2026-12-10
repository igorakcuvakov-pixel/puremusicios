import Core
@testable import Equalizer
import Foundation
import Testing

/// Гигиена временной папки: стимул — 23–46 МБ WAV. Тесты удаляют всё, что создали; тест подбора в приложении читает
/// треки библиотеки на месте и не пишет ни одного файла — ни после итога, ни после отмены, ни после сбоя.
@MainActor
@Suite(.cleansTemp)
struct HygieneTests {
    /// Стимул теста удаляется сразу после теста (раньше `stim-*.wav` оставались в $TMPDIR навсегда).
    @Test func stimulusIsRemovedAfterTheTest() async throws {
        let made = TempFiles()
        try await CleansTempTrait().provideScope(for: Test.current!, testCase: Test.Case.current) {
            let noise = StimuliTests.pink(seconds: 1, seed: 1, amplitude: 0.1)
            let url = try StimuliTests.tempWAV([noise, noise])
            #expect(FileManager.default.fileExists(atPath: url.path))
            made.add(url)
        }
        let url = try #require(made.all.first)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(!FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path))
    }

    /// Итог, отмена и сбой: рядом с треком ничего не появилось, во временной папке — ни одного нового звукового файла
    /// и ни одной записи `stim-*`, кроме папки самого теста.
    @Test func hearingTestWritesNoFiles() async throws {
        let noise = StimuliTests.pink(seconds: 60, seed: 5, amplitude: 0.3)
        let track = try StimuliTests.tempWAV([noise, noise])
        let library = track.deletingLastPathComponent()
        let before = Self.rootEntries()

        // Итог: вся сессия модельным слушателем.
        let (runner, eq) = try Self.runner(tracks: [track])
        await runner.prepare()
        await runner.confirmVolume()
        let listener = ModelListener(optimum: TastePoint(5, 1))
        while case .trial = runner.stage, let plan = runner.currentPlan {
            let r = listener.answer(plan.a, plan.b)
            await runner.answer(runner.isSwapped ? -r : r)
        }
        guard case .done = runner.stage else { Issue.record("стадия \(runner.stage)"); return }
        #expect(eq.activeProfile.lastTest != nil)

        // Отмена посреди пробы.
        let (cancelled, _) = try Self.runner(tracks: [track])
        await cancelled.prepare()
        await cancelled.confirmVolume()
        await cancelled.answer(1)
        cancelled.cancel()

        // Сбой: трек не читается.
        let broken = library.appending(path: "broken.wav")
        try Data("не звук".utf8).write(to: broken)
        let (failed, _) = try Self.runner(tracks: [broken])
        await failed.prepare()
        guard case .failed = failed.stage else { Issue.record("стадия \(failed.stage)"); return }
        try FileManager.default.removeItem(at: broken)

        let beside = try FileManager.default.contentsOfDirectory(atPath: library.path)
        #expect(beside == [track.lastPathComponent])
        let new = Self.rootEntries().subtracting(before)
        #expect(new.filter { $0.hasPrefix("stim") || Self.isAudio($0) }.isEmpty)
    }

    static func runner(tracks: [URL]) throws -> (TestRunner, EQController) {
        let eq = EQController(paths: try ControllerTests.paths(RouteTests.start), log: { _ in },
                              output: RouteTests.airPods, volume: 0.5)
        return (TestRunner(eq: eq, tracks: tracks, rig: ABRig(manual: true), random: SplitMix64(state: 3)), eq)
    }

    static func rootEntries() -> Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)) ?? [])
    }

    static func isAudio(_ name: String) -> Bool {
        ["wav", "caf", "m4a", "aiff", "aif", "opus", "flac", "mp3"].contains((name as NSString).pathExtension.lowercased())
    }
}
