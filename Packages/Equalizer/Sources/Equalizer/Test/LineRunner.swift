import Foundation
import Observation
import os

/// Связка сессии подбора поиском по линии, стенда линии и слепой проверки для экрана `EQLineTestFlow`
/// (спека 2026-12-07, §4.9). Экран только показывает состояние и зовёт методы; образец — `TestRunner`.
@MainActor @Observable
public final class LineRunner {
    public enum Stage: Equatable {
        case intro
        case preparing
        case volume
        case step(Int)
        /// Модель считает следующую линию или рендерится проба проверки: стенд играет прежнее.
        case computing
        case validation(Int, of: Int)
        case done(LineOutcome)
        case failed(String)
    }

    public private(set) var stage: Stage = .intro
    /// Положение ползунка s ∈ [0; 1] на текущем шаге.
    public private(set) var slider = 0.5
    /// Ползунок двигали на этом шаге: «Здесь лучше всего» активна.
    public private(set) var moved = false
    /// Звучащий отрывок 0…2 (переключатель «1 · 2 · 3»).
    public private(set) var excerpt = 0
    /// «Исполнитель — Название» каждого отрывка.
    public private(set) var excerptTitles: [String] = []
    /// Номер текущего (или только что отвеченного) шага: экран держит шаг, пока считается следующий.
    public private(set) var stepNumber = 0
    /// Имя оси на шагах 1–5 («Шаг 2 · Верх»); nil — линия.
    public private(set) var axisTitle: String?
    /// Громкость не та: баннер, ответы выключены. На итоге, после отказа и после «Закрыть» баннера нет.
    public var banner: String? { isFinished ? nil : volumeBanner }
    /// Звонок или другое приложение забрали звук: ответы ждут «Продолжить».
    public private(set) var isInterrupted = false
    /// Проверка: что звучит, 0 — «1», 1 — «2».
    public private(set) var playing = 0
    /// Итог x̂, dB (бас, тепло, присутствие, верх, воздух), и заметки «у края».
    public private(set) var resultDB: [Double] = []
    public private(set) var edgeNotes: [String] = []
    /// «Поставить новый всё равно» нажата: итог в профиле, кнопки больше нет, «Вернуть как было» работает.
    public private(set) var appliedAnyway = false
    /// Подпись коррекции для вступления; nil — у профиля коррекции нет.
    public let correctionCaption: String?
    public let profileName: String
    /// Вкус до подбора (слой «Было» на графике итога).
    public let previous: Taste

    @ObservationIgnored private let eq: EQController
    @ObservationIgnored private let rig: LineRig
    @ObservationIgnored private let abRig: ABRig
    @ObservationIgnored private let tracks: [URL]
    @ObservationIgnored private let titles: [String]
    @ObservationIgnored private let routeKey: RouteKey
    /// Профиль, под который шёл подбор: «Поставить новый всё равно» и «Вернуть как было» после смены выхода (активный
    /// профиль уже другой) его не трогают — иначе вкус наушников лёг бы в профиль динамика.
    let profileID: String
    @ObservationIgnored private let describe: (any Error) -> String
    @ObservationIgnored private var random: any RandomNumberGenerator
    @ObservationIgnored private var session = LineSession()
    @ObservationIgnored private var excerpts: [[[Float]]] = []
    @ObservationIgnored private var power: [[Double]] = []
    @ObservationIgnored private var line: LineSession.Line?
    @ObservationIgnored private var heard: [Int] = []
    @ObservationIgnored private var stepStarted = ContinuousClock.now
    @ObservationIgnored private var referenceVolume: Float?
    @ObservationIgnored private var plan: [ValidationProbe] = []
    @ObservationIgnored private var trials: [ValidationTrial] = []
    @ObservationIgnored private(set) var record: TestRecord?
    /// «Закрыть», уход экрана или фон (`cancel()`): дальше runner ничего не делает, а задачи в полёте, вернувшись, не
    /// трогают стенды.
    private(set) var isClosed = false
    private var volumeBanner: String?
    @ObservationIgnored private let signposter = OSSignposter(subsystem: "plastinka", category: "eq-line")
    /// Итог без проверки ждёт «Продолжить»: звонок пришёл, пока считался последний шаг.
    @ObservationIgnored private var pendingNothingNeeded = false
    @ObservationIgnored private let log = Logger(subsystem: "plastinka", category: "eq-line")

    /// tracks — локальные файлы «Моё», titles — «Исполнитель — Название» тех же треков по порядку.
    /// describe — причина сбоя по-русски (в приложении — `ErrorText`).
    public init(eq: EQController, tracks: [URL], titles: [String], rig: LineRig = LineRig(), abRig: ABRig = ABRig(),
                random: any RandomNumberGenerator = SystemRandomNumberGenerator(),
                describe: @escaping (any Error) -> String = { String(describing: $0) }) {
        self.eq = eq
        self.tracks = tracks
        self.titles = titles
        self.rig = rig
        self.abRig = abRig
        self.random = random
        self.describe = describe
        let profile = eq.activeProfile
        profileID = profile.id
        profileName = profile.name
        previous = profile.taste
        correctionCaption = profile.correction.map { AutoEQ.caption($0.source) }
        routeKey = eq.output.key
    }

    /// Отрывки: 3 окна по 10 с, коррекция офлайн, −14 LUFS, спектр для компенсации; стенд играет отрывок 1.
    public func prepare() async {
        guard stage == .intro, !isClosed else { return }
        guard !tracks.isEmpty else {
            stage = .failed("Скачай хотя бы один трек")
            return
        }
        stage = .preparing
        var rng = random
        let order = Array(tracks.indices.shuffled(using: &rng).prefix(EQConstants.excerptCount))
        random = rng
        let chosen = order.map { tracks[$0] }
        let correction = (eq.activeProfile.correction?.filters ?? []).map(Section.init)
        let prepared: (excerpts: [[[Float]]], power: [[Double]], tracks: [Int])
        do {
            prepared = try await Task.detached(priority: .userInitiated) {
                let energies = try chosen.map(Stimuli.secondEnergies)
                let windows = Stimuli.plan(energies: energies)
                let excerpts = try windows.map { window in
                    let raw = try Stimuli.load(chosen[window.track], startSecond: window.start).channels
                    let corrected = Stimuli.render(raw, sections: correction)
                    return Stimuli.scaled(corrected, EQConstants.lineTargetLUFS - Stimuli.measure(corrected).lufs)
                }
                return (excerpts, excerpts.map { LineLoudness.bandPower($0) }, windows.map(\.track))
            }.value
        } catch {
            guard !isFinished else { return }
            fail("Не прочитал отрывки: \(describe(error))")
            return
        }
        guard !isFinished else { return }
        excerpts = prepared.excerpts
        power = prepared.power
        excerptTitles = prepared.tracks.map { order[$0] < titles.count ? titles[order[$0]] : "" }
        do {
            try rig.load(excerpts, play: !isInterrupted)                   // звонок посреди подготовки — с «Продолжить»
        } catch {
            fail("Стенд не запустился: \(describe(error))")
            return
        }
        stage = .volume
    }

    /// «Готово» на шаге громкости: текущая громкость — эталон выхода, первый шаг.
    public func confirmVolume() {
        guard !isClosed, stage == .volume, !isInterrupted else { return }
        if eq.output.kind == .headphones { eq.setReferenceVolumeNow() }
        referenceVolume = eq.volume
        var rng = seeded()
        begin(session.nextLine(using: &rng))
    }

    /// Ползунок: s ∈ [0; 1]; звук меняется сразу (рампа 40 мс), громкость держит компенсация.
    public func slide(to s: Double) {
        guard !isClosed, case .step = stage, let line, !isInterrupted else { return }
        let state = signposter.beginInterval("line.slide")
        slider = min(1, max(0, s))
        moved = true
        let gains = line.db(at: line.t(slider: slider))
        rig.set(gainsDB: gains, compensationDB: LineLoudness.compensation(power: power, gainsDB: gains))
        signposter.endInterval("line.slide", state)
    }

    /// Переключатель «1 · 2 · 3»: другой отрывок через провал, с начала; ползунок на месте.
    public func select(excerpt e: Int) {
        guard !isClosed, case .step = stage, !isInterrupted, (0..<EQConstants.excerptCount).contains(e), e != excerpt
        else { return }
        excerpt = e
        heard.append(e)
        rig.select(e)
    }

    /// Ответы шага можно давать: не прерван и громкость та.
    public var canAnswer: Bool {
        guard !isClosed, case .step = stage else { return false }
        return !isInterrupted && banner == nil
    }

    /// «Здесь лучше всего».
    public func choose() async {
        guard canAnswer, moved, let line else { return }
        await answer(t: line.t(slider: slider))
    }

    /// «Разницы не слышу».
    public func noDifference() async {
        guard canAnswer else { return }
        await answer(t: nil)
    }

    /// Смена громкости на шагах и в проверке: баннер и выключенные ответы, пока громкость не вернут. Шаг громкости —
    /// 1/16; допуск 1/32 гасит шум float, но не пропускает соседний шаг.
    public func volumeChanged(_ volume: Float) {
        guard !isFinished, let referenceVolume else { return }
        switch stage {
        case .step, .validation, .computing:
            volumeBanner = abs(volume - referenceVolume) < 1.0 / 32 ? nil
                : "Громкость изменилась — верни на \(EQFormat.volumeStep(referenceVolume))/16, тогда можно отвечать"
        default:
            break
        }
    }

    /// Выход сменился (AirPods вынуты или другой выход) — подбор прерван, ничего не сохраняется.
    public func routeChanged(_ output: RouteOutput) {
        // Во время прерывания (звонок на AirPods переключает порт A2DP → HFP) выход не сверяем: решает «Продолжить».
        guard output.key != routeKey, !isFinished, !isInterrupted else { return }
        fail("Наушники отключились — подбор прерван, ничего не сохранено")
    }

    /// Прерывание аудиосессии (звонок, Siri): стенды на паузе, ответы ждут «Продолжить». Посреди подготовки или счёта
    /// стенд, который загрузится, не запускается до «Продолжить».
    public func interrupt() {
        guard !isFinished else { return }
        switch stage {
        case .preparing, .volume, .step, .computing, .validation: break
        default: return
        }
        rig.pause()
        abRig.pause()
        isInterrupted = true
    }

    /// «Продолжить»: шаг — сначала (s₀, отрывок 1), проба проверки — сначала, шаг громкости — как был. Пока считается
    /// следующая линия или проба — играет то, что играло до звонка (загруженный стенд), как и без звонка; посреди
    /// подготовки стенд ещё не загружен — запустится сам.
    public func resumeAfterInterruption() async {
        guard !isFinished, isInterrupted else { return }
        guard eq.output.key == routeKey else { failRouteLost(); return }   // наушники вынули посреди звонка
        isInterrupted = false
        if pendingNothingNeeded {
            pendingNothingNeeded = false
            completeNothingNeeded()
            return
        }
        do {
            switch stage {
            case .volume:
                try rig.resume()
            case .step:
                try rig.resume()
                if let line { begin(line) }
            case .computing:
                if rig.isLoaded { try rig.resume() }
                if abRig.isLoaded { try abRig.resume() }
            case .validation(let number, _):
                await loadProbe(number - 1)
            default:
                break
            }
        } catch {
            if Self.isPriorityRefusal(error) {
                // Другая сессия (идущий звонок) ещё главнее: остаёмся на экране прерывания, «Продолжить» — снова.
                isInterrupted = true
            } else {
                fail("Стенд не запустился: \(describe(error))")
            }
        }
    }

    /// Система отказала движку из-за приоритета чужой аудиосессии (`!pri`, `!int`) — это не сбой стенда, а звонок.
    static func isPriorityRefusal(_ error: any Error) -> Bool {
        // Коды `AVAudioSession.ErrorCode` (iOS-only, пакет собирается и на macOS): '!pri' и '!int'.
        let code = (error as NSError).code
        return code == 561_017_449 || code == 560_557_684
    }

    /// Проверка: кнопки «1» и «2».
    public func play(_ side: Int) {
        guard !isClosed, case .validation = stage else { return }
        playing = side
        abRig.select(side)
    }

    /// Проверка: «Лучше 1» (0) или «Лучше 2» (1).
    public func pick(_ side: Int) async {
        guard !isClosed, case .validation(let number, _) = stage, !isInterrupted, banner == nil else { return }
        let probe = plan[number - 1]
        trials.append(ValidationTrial(against: probe.rival.rawValue, excerpt: probe.excerpt, newOnSide: probe.newOnSide,
                                      pickedNew: side == probe.newOnSide))
        if number < plan.count {
            await loadProbe(number)
        } else {
            conclude()
        }
    }

    /// «Поставить новый всё равно» после непройденной проверки — один раз: повтор переписал бы «Было» новым вкусом.
    public func applyAnyway() {
        guard !isClosed, !appliedAnyway, case .done(.failed) = stage, let record, eq.activeProfileID == profileID else { return }
        eq.applyLineResult(record, apply: true)
        appliedAnyway = true
    }

    /// «Вернуть как было» после применённого итога: пройденной проверки или «Поставить новый всё равно».
    public func rollback() {
        guard !isClosed, case .done(let outcome) = stage, eq.activeProfileID == profileID else { return }
        if case .failed = outcome, !appliedAnyway { return }
        eq.rollbackTaste()
    }

    /// «Закрыть», уход экрана или фон: стенды остановлены, сессия выброшена; дальше ни один вызов ничего не делает, а
    /// подготовка, счёт и рендер пробы, вернувшись, стенды не трогают.
    public func cancel() {
        isClosed = true
        stopRigs()
    }

    // MARK: - Для тестов

    var currentLine: LineSession.Line? { line }
    var currentProbe: ValidationProbe? {
        guard case .validation(let number, _) = stage else { return nil }
        return plan[number - 1]
    }

    // MARK: - Шаги

    /// Дальше ничего не делать: итог, отказ или «Закрыть».
    private var isFinished: Bool {
        if isClosed { return true }
        switch stage {
        case .done, .failed: return true
        default: return false
        }
    }

    private func stopRigs() {
        rig.stop()
        abRig.stop()
    }

    /// Профиль и выход те же, что при старте подбора: перед автоматической записью итога.
    private var targetIsIntact: Bool { eq.activeProfileID == profileID && eq.output.key == routeKey }

    private func failRouteLost() { fail("Наушники отключились — подбор прерван, ничего не сохранено") }

    /// Честный отказ: стенды остановлены, звонок забыт (экрану ждать нечего), ничего не сохранено.
    private func fail(_ reason: String) {
        stopRigs()
        isInterrupted = false
        stage = .failed(reason)
    }

    /// ГСЧ шага: зерно из `random` на главном потоке, сам ГСЧ — `Sendable` (линия строится вне главного потока).
    private func seeded() -> LineRandom {
        var rng = random
        let seed = rng.next()
        random = rng
        return LineRandom(state: seed)
    }

    /// Начать шаг линии: ползунок на s₀, отрывок 1, звук — через провал.
    private func begin(_ line: LineSession.Line) {
        self.line = line
        slider = line.start
        moved = false
        excerpt = 0
        heard = [0]
        stepNumber = line.step
        axisTitle = line.axis.map { EQConstants.lineAxes[$0].title }
        stepStarted = .now
        let gains = line.db(at: line.t(slider: slider))
        rig.jump(gainsDB: gains, compensationDB: LineLoudness.compensation(power: power, gainsDB: gains), excerpt: 0)
        stage = .step(line.step)
    }

    /// Ответ шага: модель и следующая линия — вне главного потока; стенд тем временем играет выбранное.
    private func answer(t: Double?) async {
        // Явно, а не молчаливым отказом `LineSession.answer`: сессия не кончилась, ответ — на её текущую линию.
        guard !session.isFinished, let asked = line, session.current == asked else { return }
        let current = session, heard = heard, seconds = (ContinuousClock.now - stepStarted) / .seconds(1)
        let hits = rig.limiterHits
        var rng = seeded()
        stage = .computing
        let state = signposter.beginInterval("line.update")
        typealias Step = Result<(LineSession, LineSession.Line?), any Error>
        let computed = await Task.detached(priority: .userInitiated) { () -> Step in
            var session = current
            do {
                try session.answer(t: t, excerpts: heard, seconds: seconds)
            } catch {
                return .failure(error)
            }
            let next = session.isFinished ? nil : session.nextLine(using: &rng)   // сначала линия: она ставит current
            return .success((session, next))
        }.value
        signposter.endInterval("line.update", state)
        // Закрыт, отказ — или ответ устарел (сессию и линию уже сменили): стенды не трогаем.
        guard !isFinished, session.stepsDone == current.stepsDone, line == asked else { return }
        let next: (session: LineSession, line: LineSession.Line?)
        switch computed {
        case .success(let value):
            next = value
        case .failure(let error):
            log.error("модель не сошлась: \(self.describe(error), privacy: .public)")
            fail("Модель не сошлась — подбор прерван, ничего не сохранено")
            return
        }
        log.info("шаг \(next.session.stepsDone): лимитер \(hits) кадров с создания стенда")
        session = next.session
        if let line = next.line {
            begin(line)                                                     // звонок посреди счёта — стенд на паузе
        } else {
            await finish()
        }
    }

    // MARK: - Проверка и итог

    /// После последнего шага: итог, план проверки; без соперников — сразу в профиль («Добавки не нужны»).
    private func finish() async {
        rig.stop()
        line = nil
        resultDB = session.resultDB
        edgeNotes = LineSession.edgeNotes(resultDB)
        var rng = random
        plan = LineSession.validationPlan(result: session.result, previous: previous, using: &rng)
        random = rng
        trials = []
        guard !plan.isEmpty else {
            // Звонок посреди последнего счёта: порт мог уйти в HFP — не применяем и не падаем, ждём «Продолжить».
            if isInterrupted { pendingNothingNeeded = true; return }
            completeNothingNeeded()
            return
        }
        await loadProbe(0)
    }

    /// «Добавки не нужны»: итог в профиль, если выход и профиль прежние.
    private func completeNothingNeeded() {
        guard targetIsIntact else { failRouteLost(); return }
        let record = session.record(at: Date(), validation: [], applied: true)
        self.record = record
        eq.applyLineResult(record, apply: true)
        stage = .done(.nothingNeeded)
    }

    /// Проба index: x̂ и соперник офлайн (отрывок уже с коррекцией) на −14 ± 0,1 LUFS, стенд A/B с начала.
    private func loadProbe(_ index: Int) async {
        let probe = plan[index]
        let source = excerpts[probe.excerpt]
        let new = session.result.sections(car: false)
        let rival = probe.rival == .neutral ? [] : previous.sections(car: false)
        stage = .computing
        let matched = await Task.detached(priority: .userInitiated) {
            Stimuli.levelMatch(Stimuli.render(source, sections: new), Stimuli.render(source, sections: rival),
                               targetLUFS: EQConstants.lineTargetLUFS)
        }.value
        guard !isFinished else { return }
        playing = 0
        guard !isInterrupted else {
            // Звонок, пока рендерилась проба: посреди звонка стенд не запускается, «Продолжить» загрузит пробу заново.
            abRig.stop()
            stage = .validation(index + 1, of: plan.count)
            return
        }
        do {
            if probe.newOnSide == 0 {
                try abRig.load(a: matched.a, b: matched.b)
            } else {
                try abRig.load(a: matched.b, b: matched.a)
            }
        } catch {
            if Self.isPriorityRefusal(error) {
                isInterrupted = true                                      // как в `resumeAfterInterruption`
                stage = .validation(index + 1, of: plan.count)
            } else {
                fail("Стенд не запустился: \(describe(error))")
            }
            return
        }
        abRig.select(0)
        stage = .validation(index + 1, of: plan.count)
    }

    /// Все пробы отвечены: N из N — в профиль, иначе — только запись.
    private func conclude() {
        abRig.stop()
        guard targetIsIntact else { failRouteLost(); return }
        let score = trials.filter(\.pickedNew).count
        let passed = score == plan.count
        let record = session.record(at: Date(), validation: trials, applied: passed)
        self.record = record
        eq.applyLineResult(record, apply: passed)
        stage = .done(passed ? .passed(of: plan.count)
            : .failed(score: score, of: plan.count,
                      lostToPrevious: trials.contains { $0.against == ValidationProbe.Rival.previous.rawValue && !$0.pickedNew }))
    }
}

/// SplitMix64: ГСЧ шага, `Sendable` — линия строится в `Task.detached`.
struct LineRandom: RandomNumberGenerator, Sendable {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
