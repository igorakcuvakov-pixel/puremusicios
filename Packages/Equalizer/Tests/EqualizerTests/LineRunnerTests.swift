import Core
@testable import Equalizer
import Foundation
import Packer
import Testing

/// Runner подбора поиском по линии (спека 2026-12-07, §4.9, §6, §7.1 `runnerFailures`): стенды — офлайн (manual).
@MainActor @Suite(.serialized, .cleansTemp)
struct LineRunnerTests {
    /// Трек во временной папке `line-*`, а не `stim-*`: `HygieneTests.hearingTestWritesNoFiles` идёт параллельно и
    /// считает новые `stim-*` и звуковые файлы в корне $TMPDIR своими.
    static func trackWAV(_ channels: [[Float]]) throws -> URL {
        let dir = TempFiles.url("line")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: "track.wav")
        try DiagnosticSignals.writeWAV(channels: channels, to: url)
        return url
    }

    /// Профиль «AirPods Pro 2» (Example D плана 10) на AirPods, громкость 0,5; один трек розового шума 60 с.
    static func runner(rig: LineRig = LineRig(manual: true), abRig: ABRig = ABRig(manual: true)) throws
        -> (LineRunner, EQController, StoragePaths) {
        let noise = StimuliTests.pink(seconds: 60, seed: 5, amplitude: 0.3)
        let url = try Self.trackWAV([noise, noise])
        let paths = try ControllerTests.paths(RouteTests.start)
        let eq = EQController(paths: paths, log: { _ in }, output: RouteTests.airPods, volume: 0.5)
        let runner = LineRunner(eq: eq, tracks: [url], titles: ["Розовый шум — Пять"], rig: rig, abRig: abRig,
                                random: SplitMix64(state: 3))
        return (runner, eq, paths)
    }

    /// Ответ модельного слушателя (оптимум Example A, без шума) на текущем шаге.
    static func answerStep(_ runner: LineRunner, _ rng: inout SplitMix64) async throws {
        let line = try #require(runner.currentLine)
        if let t = LineListener(optimum: [3, -1, 1, -1.5, 1], noise: 0).answer(line, using: &rng) {
            runner.slide(to: line.reversed ? 1 - t : t)
            await runner.choose()
        } else {
            await runner.noDifference()
        }
    }

    /// Задача runner на MainActor идёт до первого await (счёт или рендер вне главного потока) — тест ждёт эту стадию и
    /// действует, пока задача в полёте.
    static func until(_ runner: LineRunner, _ stage: LineRunner.Stage) async throws {
        var spins = 0
        while runner.stage != stage, spins < 100_000 {
            await Task.yield()
            spins += 1
        }
        try #require(runner.stage == stage)
    }

    @Test func noTracksFails() async throws {
        let eq = EQController(paths: try ControllerTests.paths(), log: { _ in }, output: RouteTests.airPods, volume: 0.5)
        let runner = LineRunner(eq: eq, tracks: [], titles: [], rig: LineRig(manual: true), abRig: ABRig(manual: true))
        await runner.prepare()
        #expect(runner.stage == .failed("Скачай хотя бы один трек"))
    }

    /// Вступление → отрывки → громкость → шаг 1 «Бас»: ползунок на s₀, отрывок 1, «Здесь лучше всего» ждёт движения.
    @Test func preparesAndStartsStepOne() async throws {
        let (runner, eq, _) = try Self.runner()
        #expect(runner.correctionCaption == "AirPods Pro 2 (crinacle 711, ANC)" && runner.profileName == "AirPods Pro 2")
        await runner.prepare()
        #expect(runner.stage == .volume)
        #expect(runner.excerptTitles == Array(repeating: "Розовый шум — Пять", count: 3))
        runner.confirmVolume()
        #expect(eq.binding?.referenceVolume == 0.5)
        #expect(runner.stage == .step(1) && runner.axisTitle == "Бас")
        let line = try #require(runner.currentLine)
        #expect(runner.slider == line.start && !runner.moved && runner.excerpt == 0)
        await runner.choose()                                              // не двигали — не отвечает
        #expect(runner.stage == .step(1))
        runner.select(excerpt: 2)
        #expect(runner.excerpt == 2)
        runner.slide(to: 0.9)
        await runner.choose()
        #expect(runner.stage == .step(2) && runner.axisTitle == "Верх" && runner.stepNumber == 2)
        await runner.noDifference()
        #expect(runner.stage == .step(3) && runner.axisTitle == "Присутствие")
        await runner.prepare()                                             // второй раз — ничего
        #expect(runner.stage == .step(3))
    }

    /// Громкость не та — баннер, ответы выключены; вернули — снова можно.
    @Test func volumeBannerBlocksAnswers() async throws {
        let (runner, _, _) = try Self.runner()
        await runner.prepare()
        runner.confirmVolume()
        runner.volumeChanged(0.5 + 1e-4)                                   // шум float — не другой шаг
        #expect(runner.banner == nil)
        runner.volumeChanged(0.5625)
        #expect(runner.banner == "Громкость изменилась — верни на 8/16, тогда можно отвечать")
        runner.slide(to: 0.3)
        await runner.choose()
        await runner.noDifference()
        #expect(runner.stage == .step(1))
        runner.volumeChanged(0.5)
        #expect(runner.banner == nil)
        await runner.noDifference()
        #expect(runner.stage == .step(2))
        runner.volumeChanged(0.4375)
        #expect(runner.banner != nil)
        runner.routeChanged(RouteTests.speaker)                            // отказ — баннера нет
        #expect(runner.banner == nil)
    }

    /// Звонок посреди шага: ответы не принимаются; «Продолжить» — тот же шаг с начала (s₀, отрывок 1).
    @Test func interruptionRestartsStep() async throws {
        let (runner, _, _) = try Self.runner()
        await runner.prepare()
        runner.confirmVolume()
        let line = try #require(runner.currentLine)
        runner.select(excerpt: 1)
        runner.slide(to: 0.1)
        runner.interrupt()
        #expect(runner.isInterrupted)
        await runner.choose()
        #expect(runner.stage == .step(1))
        await runner.resumeAfterInterruption()
        #expect(!runner.isInterrupted && runner.stage == .step(1))
        #expect(runner.slider == line.start && !runner.moved && runner.excerpt == 0)
    }

    /// Звонок посреди счёта следующей линии: счёт кончается, стенд молчит (шаг 2 ждёт «Продолжить»); «Продолжить» —
    /// играет. «Продолжить» ещё посреди счёта — стенд играет сразу (как без звонка), пауза за шагом не остаётся.
    @Test func interruptionWhileComputing() async throws {
        let rig = LineRig(manual: true)
        let (runner, _, _) = try Self.runner(rig: rig)
        await runner.prepare()
        runner.confirmVolume()
        runner.slide(to: 0.9)
        let first = Task { await runner.choose() }
        try await Self.until(runner, .computing)
        runner.interrupt()
        await first.value
        #expect(runner.stage == .step(2) && runner.isInterrupted && rig.isLoaded && !rig.isRunning)
        await runner.resumeAfterInterruption()
        #expect(runner.stage == .step(2) && !runner.isInterrupted && rig.isRunning)
        let second = Task { await runner.noDifference() }
        try await Self.until(runner, .computing)
        runner.interrupt()
        #expect(!rig.isRunning)
        await runner.resumeAfterInterruption()
        #expect(!runner.isInterrupted && rig.isRunning)
        await second.value
        #expect(runner.stage == .step(3) && !runner.isInterrupted && rig.isRunning)
    }

    /// Звонок посреди подготовки отрывков: стенд загружается, но не запускается; ответа громкости нет до «Продолжить».
    @Test func interruptionWhilePreparing() async throws {
        let rig = LineRig(manual: true)
        let (runner, _, _) = try Self.runner(rig: rig)
        let preparing = Task { await runner.prepare() }
        try await Self.until(runner, .preparing)
        runner.interrupt()
        await preparing.value
        #expect(runner.stage == .volume && runner.isInterrupted && rig.isLoaded && !rig.isRunning)
        runner.confirmVolume()                                             // ответы ждут «Продолжить»
        #expect(runner.stage == .volume)
        await runner.resumeAfterInterruption()
        #expect(!runner.isInterrupted && rig.isRunning)
        runner.confirmVolume()
        #expect(runner.stage == .step(1))
    }

    /// «Закрыть» посреди подготовки и посреди счёта: задачи в полёте, вернувшись, стенды не грузят и не запускают,
    /// стадия дальше не идёт; вызовы после «Закрыть» ничего не делают.
    @Test func cancelStopsInFlightWork() async throws {
        let rig = LineRig(manual: true), abRig = ABRig(manual: true)
        let (closed, _, _) = try Self.runner(rig: rig, abRig: abRig)
        let preparing = Task { await closed.prepare() }
        try await Self.until(closed, .preparing)
        closed.cancel()
        await preparing.value
        #expect(closed.isClosed && closed.stage == .preparing && !rig.isLoaded && !abRig.isLoaded)
        let stepRig = LineRig(manual: true)
        let (runner, _, _) = try Self.runner(rig: stepRig)
        await runner.prepare()
        runner.confirmVolume()
        runner.slide(to: 0.9)
        let answering = Task { await runner.choose() }
        try await Self.until(runner, .computing)
        runner.cancel()
        await answering.value
        #expect(runner.stage == .computing && !stepRig.isLoaded && runner.currentLine?.step == 1)
        runner.interrupt()
        await runner.resumeAfterInterruption()
        runner.routeChanged(RouteTests.speaker)
        await runner.prepare()
        #expect(runner.stage == .computing && !runner.isInterrupted && !stepRig.isLoaded)
    }

    /// Наушники отключились перед автоматической записью итога: runner (без `routeChanged`) сам сверяет выход.
    @Test func routeLostBeforeConcludeSavesNothing() async throws {
        let (runner, eq, _) = try await Self.runToValidation()
        let before = eq.activeProfile
        while case .validation(let number, let total) = runner.stage, number < total {
            let probe = try #require(runner.currentProbe)
            await runner.pick(probe.newOnSide)
        }
        eq.routeChanged(RouteTests.speaker)
        let probe = try #require(runner.currentProbe)
        await runner.pick(probe.newOnSide)
        #expect(runner.stage == .failed("Наушники отключились — подбор прерван, ничего не сохранено"))
        eq.routeChanged(RouteTests.airPods)
        #expect(eq.activeProfile.taste == before.taste && eq.activeProfile.lastTest == before.lastTest)
    }

    /// Звонок на AirPods переводит порт в HFP: на паузе выход не сверяется; «Продолжить» после возврата — тот же шаг.
    @Test func callOnAirPodsPausesNotAborts() async throws {
        let hfp = RouteOutput(portType: "BluetoothHFP", portName: "AirPods Pro", uid: "AA:BB:CC:DD:EE:FF-tacl")
        let (runner, eq, _) = try Self.runner()
        await runner.prepare()
        runner.confirmVolume()
        runner.interrupt()
        eq.routeChanged(hfp)
        runner.routeChanged(hfp)
        #expect(runner.stage == .step(1) && runner.isInterrupted)
        eq.routeChanged(RouteTests.airPods)
        runner.routeChanged(RouteTests.airPods)
        await runner.resumeAfterInterruption()
        #expect(runner.stage == .step(1) && !runner.isInterrupted)
    }

    /// Во время звонка наушники вынули: «Продолжить» не возобновляет, а честно прерывает.
    @Test func resumeAfterRouteLostFails() async throws {
        let (runner, eq, _) = try Self.runner()
        await runner.prepare()
        runner.confirmVolume()
        runner.interrupt()
        eq.routeChanged(RouteTests.speaker)
        runner.routeChanged(RouteTests.speaker)
        #expect(runner.stage == .step(1))
        await runner.resumeAfterInterruption()
        #expect(runner.stage == .failed("Наушники отключились — подбор прерван, ничего не сохранено"))
    }

    /// Звонок на AirPods посреди счёта последнего шага (проверки нет): итог ждёт «Продолжить», не падает; после
    /// возврата на AirPods — применён в профиль AirPods.
    @Test func callDuringFinalComputeParksNothingNeeded() async throws {
        let hfp = RouteOutput(portType: "BluetoothHFP", portName: "AirPods Pro", uid: "AA:BB:CC:DD:EE:FF-tacl")
        let noise = StimuliTests.pink(seconds: 60, seed: 5, amplitude: 0.3)
        let url = try Self.trackWAV([noise, noise])
        let eq = EQController(paths: try ControllerTests.paths(RouteTests.start), log: { _ in },
                              output: RouteTests.airPods, volume: 0.5)
        eq.setTaste(bass: 0, treble: 0)                                    // прежний вкус — нейтраль: соперник только коррекция
        let runner = LineRunner(eq: eq, tracks: [url], titles: ["Розовый шум — Пять"], rig: LineRig(manual: true),
                                abRig: ABRig(manual: true), random: SplitMix64(state: 3))
        await runner.prepare()
        runner.confirmVolume()
        var rng = SplitMix64(state: 11)
        while case .step = runner.stage {
            let line = try #require(runner.currentLine)
            let t = LineListener(optimum: [0, 0, 0, 0, 0], noise: 0).answer(line, using: &rng)
            let task = Task {
                if let t { runner.slide(to: line.reversed ? 1 - t : t); await runner.choose() } else { await runner.noDifference() }
            }
            try await Self.until(runner, .computing)
            runner.interrupt()
            eq.routeChanged(hfp)
            await task.value
            if runner.stage == .computing { break }                        // последний шаг: итог отложен
            eq.routeChanged(RouteTests.airPods)
            await runner.resumeAfterInterruption()
        }
        guard runner.stage == .computing else {
            Issue.record("проверка нужна или шаги не кончились: \(runner.stage)")
            return
        }
        #expect(runner.isInterrupted && eq.activeProfile.lastTest?.axes != "line5")
        eq.routeChanged(RouteTests.airPods)
        await runner.resumeAfterInterruption()
        #expect(runner.stage == .done(.nothingNeeded))
        #expect(eq.activeProfile.taste.scheme == .five && eq.activeProfile.lastTest?.applied == true)
    }

    /// Движок стенда не запустился — честная ошибка.
    @Test func rigRefusalFails() async throws {
        struct Refused: Error {}
        let (runner, _, _) = try Self.runner(rig: LineRig(manual: true) { _ in throw Refused() })
        await runner.prepare()
        #expect(runner.stage == .failed("Стенд не запустился: Refused()"))
    }

    /// До проверки: модельный слушатель отвечает на все шаги (12–15).
    static func runToValidation(abRig: ABRig = ABRig(manual: true)) async throws
        -> (LineRunner, EQController, StoragePaths) {
        let (runner, eq, paths) = try Self.runner(abRig: abRig)
        await runner.prepare()
        runner.confirmVolume()
        var rng = SplitMix64(state: 11)
        var steps = 0
        while case .step = runner.stage {
            try await Self.answerStep(runner, &rng)
            steps += 1
        }
        #expect((12...15).contains(steps))
        return (runner, eq, paths)
    }

    /// Вся сессия: шаги → «Проверка вслепую · 1 из 3» → новый выбран 3 из 3 → вкус five в профиле, прежний — в
    /// previousTaste, запись line5 с applied; «Вернуть как было» — прежний вкус.
    @Test func fullRunApplies() async throws {
        let (runner, eq, _) = try await Self.runToValidation()
        #expect(runner.stage == .validation(1, of: 3))
        #expect(runner.resultDB.count == 5)
        while case .validation = runner.stage {
            let probe = try #require(runner.currentProbe)
            runner.play(1 - probe.newOnSide)
            await runner.pick(probe.newOnSide)
        }
        #expect(runner.stage == .done(.passed(of: 3)))
        let profile = eq.activeProfile
        #expect(profile.taste.scheme == .five && profile.taste.lineDB == runner.resultDB)
        #expect(profile.previousTaste == Taste(bassDB: 4, trebleDB: -1))
        #expect(profile.lastTest?.axes == "line5" && profile.lastTest?.applied == true)
        #expect((12...15).contains(profile.lastTest?.lineSteps?.count ?? 0))
        #expect(profile.lastTest?.validation?.count == 3)
        runner.rollback()
        #expect(eq.activeProfile.taste == Taste(bassDB: 4, trebleDB: -1) && eq.activeProfile.previousTaste == nil)
    }

    /// Проиграл прежнему вкусу в одной пробе: «2 из 3», вкус не тронут; «Поставить новый всё равно» — ставит.
    @Test func failedValidationKeepsTaste() async throws {
        let (runner, eq, _) = try await Self.runToValidation()
        while case .validation = runner.stage {
            let probe = try #require(runner.currentProbe)
            await runner.pick(probe.rival == .previous ? 1 - probe.newOnSide : probe.newOnSide)
        }
        #expect(runner.stage == .done(.failed(score: 2, of: 3, lostToPrevious: true)))
        #expect(eq.activeProfile.taste == Taste(bassDB: 4, trebleDB: -1))
        #expect(eq.activeProfile.lastTest?.applied == false && eq.activeProfile.previousTaste == nil)
        runner.rollback()                                                   // после «не пройдена» отката нет
        #expect(eq.activeProfile.taste == Taste(bassDB: 4, trebleDB: -1))
        runner.applyAnyway()
        #expect(eq.activeProfile.taste.scheme == .five && eq.activeProfile.lastTest?.applied == true)
        #expect(runner.appliedAnyway)
        #expect(eq.activeProfile.previousTaste == Taste(bassDB: 4, trebleDB: -1))
        runner.applyAnyway()                                                // второй раз — ничего: «Было» не переписано
        #expect(eq.activeProfile.previousTaste == Taste(bassDB: 4, trebleDB: -1))
        runner.rollback()                                                   // после «Поставить новый…» откат есть
        #expect(eq.activeProfile.taste == Taste(bassDB: 4, trebleDB: -1) && eq.activeProfile.previousTaste == nil)
        #expect(eq.activeProfile.lastTest?.applied == false)
    }

    /// Выход сменился на итоговом экране (активный профиль — «Без обработки»): «Поставить новый всё равно» и «Вернуть
    /// как было» нового активного профиля не трогают.
    @Test func resultButtonsIgnoreOtherProfile() async throws {
        let (runner, eq, _) = try await Self.runToValidation()
        while case .validation = runner.stage {
            let probe = try #require(runner.currentProbe)
            await runner.pick(probe.rival == .previous ? 1 - probe.newOnSide : probe.newOnSide)
        }
        eq.routeChanged(RouteTests.speaker)
        #expect(eq.activeProfile.kind == .flat)
        let flat = eq.activeProfile
        runner.applyAnyway()
        #expect(eq.activeProfile == flat && !runner.appliedAnyway)
        runner.rollback()
        #expect(eq.activeProfile == flat)
        eq.routeChanged(RouteTests.airPods)                                 // вернулись на AirPods — кнопки снова работают
        runner.applyAnyway()
        #expect(eq.activeProfile.taste.scheme == .five && runner.appliedAnyway)
        eq.routeChanged(RouteTests.speaker)
        runner.rollback()
        #expect(eq.activeProfile == flat)
    }

    /// Звонок ещё идёт, а «Продолжить» нажато: система отказывает по приоритету ('!pri') — экран прерывания остаётся,
    /// сессия жива; другая ошибка — честный сбой.
    @Test func resumeRefusedByPriorityStaysInterrupted() async throws {
        struct Broken: Error {}
        let priority = NSError(domain: NSOSStatusErrorDomain, code: 561_017_449)
        var refuse: (any Error)?
        let rig = LineRig(manual: true) { engine in
            if let refuse { throw refuse }
            try engine.start()
        }
        let (runner, _, _) = try Self.runner(rig: rig)
        await runner.prepare()
        runner.confirmVolume()
        runner.interrupt()
        refuse = priority
        await runner.resumeAfterInterruption()
        #expect(runner.isInterrupted && runner.stage == .step(1))
        refuse = nil
        await runner.resumeAfterInterruption()
        #expect(!runner.isInterrupted && runner.stage == .step(1))
        runner.interrupt()
        refuse = Broken()
        await runner.resumeAfterInterruption()
        #expect(runner.stage == .failed("Стенд не запустился: Broken()"))
    }

    /// Проверка: звонок, пока рендерится проба 2, — стенд A/B не запускается посреди звонка, «Продолжить» грузит пробу
    /// и играет; «Закрыть», пока рендерится проба 3, — вернувшись, рендер стенд не грузит, вызовы после — ничего.
    @Test func validationInterruptAndCancelWhileRendering() async throws {
        let abRig = ABRig(manual: true)
        let (runner, eq, _) = try await Self.runToValidation(abRig: abRig)
        let before = eq.activeProfile
        #expect(runner.stage == .validation(1, of: 3) && abRig.isRunning)
        let first = try #require(runner.currentProbe)
        let picking = Task { await runner.pick(first.newOnSide) }
        try await Self.until(runner, .computing)
        runner.interrupt()
        await picking.value
        #expect(runner.stage == .validation(2, of: 3) && runner.isInterrupted && !abRig.isRunning)
        await runner.pick(0)                                                // ответы ждут «Продолжить»
        #expect(runner.stage == .validation(2, of: 3))
        await runner.resumeAfterInterruption()
        #expect(runner.stage == .validation(2, of: 3) && !runner.isInterrupted && abRig.isLoaded && abRig.isRunning)
        let second = try #require(runner.currentProbe)
        let closing = Task { await runner.pick(second.newOnSide) }
        try await Self.until(runner, .computing)
        runner.cancel()
        await closing.value
        #expect(runner.stage == .computing && !abRig.isLoaded && runner.isClosed)
        runner.play(1)
        await runner.pick(0)
        runner.applyAnyway()
        runner.rollback()
        #expect(runner.stage == .computing && !abRig.isLoaded)
        #expect(eq.activeProfile.taste == before.taste && eq.activeProfile.lastTest == before.lastTest)
    }

    /// AirPods вынуты на шаге 7 (D5): «Наушники отключились…», вкус и lastTest в файле — прежние.
    @Test func routeChangeSavesNothing() async throws {
        let (runner, eq, paths) = try Self.runner()
        let before = EQStore(url: paths.equalizerURL).document.profile(eq.activeProfileID)
        await runner.prepare()
        runner.confirmVolume()
        var rng = SplitMix64(state: 11)
        for _ in 0..<6 { try await Self.answerStep(runner, &rng) }
        #expect(runner.stage == .step(7))
        runner.routeChanged(RouteTests.speaker)
        #expect(runner.stage == .failed("Наушники отключились — подбор прерван, ничего не сохранено"))
        await runner.choose()
        eq.flush()
        let after = EQStore(url: paths.equalizerURL).document.profile(eq.activeProfileID)
        #expect(after?.taste == before?.taste && after?.lastTest == before?.lastTest && after?.previousTaste == nil)
    }
}
