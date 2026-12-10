import Foundation
import Observation

/// Связка сессии, отрывков и стенда для экрана теста (§3.6). Экран только показывает `stage` и зовёт методы.
@MainActor @Observable
public final class TestRunner {
    public enum Stage: Equatable {
        case intro                          // шаг 0: условия
        case preparing                      // отрывки
        case volume                         // шаг 3: «поставь удобную громкость»
        case trial(number: Int, confirmation: Bool)
        case done(TestSession.Outcome)
        case failed(String)
    }

    public private(set) var stage: Stage = .intro
    /// Что звучит: 0 — «1» (левая кнопка), 1 — «2».
    public private(set) var playing = 0
    /// Баннер поверх пробы: громкость сменилась.
    public private(set) var banner: String?
    public private(set) var isRendering = false
    /// Звонок или другое приложение забрали звук: стенд стоит, ответы не принимаются до «Продолжить».
    public private(set) var isInterrupted = false

    public let axes: TestAxes
    @ObservationIgnored private let eq: EQController
    @ObservationIgnored private let rig: ABRig
    @ObservationIgnored private let tracks: [URL]
    @ObservationIgnored private let correction: [Section]
    @ObservationIgnored private let routeKey: RouteKey
    @ObservationIgnored private var session: TestSession
    @ObservationIgnored private var excerpts: [Excerpt] = []
    @ObservationIgnored private var swapped = false
    @ObservationIgnored private var referenceVolume: Float?
    @ObservationIgnored private var random: any RandomNumberGenerator
    @ObservationIgnored private let describe: (any Error) -> String

    /// tracks — локальные файлы «Моё» (потоков нет: нужен офлайн-рендер).
    /// describe — причина сбоя по-русски для экрана (в приложении — `ErrorText`), по умолчанию — ошибка как есть.
    public init(eq: EQController, tracks: [URL], rig: ABRig = ABRig(),
                random: any RandomNumberGenerator = SystemRandomNumberGenerator(),
                describe: @escaping (any Error) -> String = { String(describing: $0) }) {
        self.eq = eq
        self.describe = describe
        self.rig = rig
        self.tracks = tracks
        self.random = random
        let profile = eq.activeProfile
        axes = profile.kind == .car ? .car : .headphones
        // Машина: без коррекции и тонкомпенсации (§3.6).
        correction = axes == .car ? [] : (profile.correction?.filters ?? []).map(Section.init)
        routeKey = eq.output.key
        var rng = random
        session = TestSession(axes: axes, firstPoint: TestSession.firstPoint(axes: axes, using: &rng))
        self.random = rng
    }

    /// L_T = −14 + преамп коррекции (машина: −14).
    public var targetLUFS: Double { EQConstants.testTargetLUFS + Preamp.compute(correction) }

    /// Шаг 2: три отрывка из «Моё».
    public func prepare() async {
        guard !tracks.isEmpty else {
            stage = .failed("Скачай хотя бы один трек")
            return
        }
        stage = .preparing
        var rng = random
        let chosen = Array(tracks.shuffled(using: &rng).prefix(EQConstants.excerptCount))
        random = rng
        do {
            excerpts = try await Task.detached(priority: .userInitiated) {
                let energies = try chosen.map(Stimuli.secondEnergies)
                return try Stimuli.plan(energies: energies).map { try Stimuli.load(chosen[$0.track], startSecond: $0.start) }
            }.value
            // Шаг 3 звучит нейтралью на L_T: под неё пользователь ставит удобную громкость.
            try await loadPair(a: .neutral, b: .neutral, excerpt: 0)
            stage = .volume
        } catch {
            stage = .failed("Не прочитал отрывки: \(describe(error))")
        }
    }

    /// Шаг 3: громкость удобная — эталон для наушников, затем первая проба.
    public func confirmVolume() async {
        if axes == .headphones, eq.output.kind == .headphones { eq.setReferenceVolumeNow() }
        referenceVolume = eq.volume
        await startCurrent()
    }

    /// Переключить звучащий вариант (кнопки «1» и «2»).
    public func play(_ side: Int) {
        playing = side
        rig.select(swapped ? 1 - side : side)
    }

    /// Ответ на экране: −2…+2, положительный — за «2». Переводится в ответ за B плана.
    public func answer(_ screen: Int) async {
        guard case .trial = stage, !isRendering, !isInterrupted else { return }
        session.answer(swapped ? -screen : screen)
        await startCurrent()
    }

    /// Смена громкости во время пробы: баннер, ответы принимаются (выравнивание цифровое).
    public func volumeChanged(_ volume: Float) {
        guard let referenceVolume, case .trial = stage else { return }
        banner = volume == referenceVolume ? nil : "Громкость изменилась — верни на \(EQFormat.volumeStep(referenceVolume))/16"
    }

    /// Выход сменился — тест прерывается, ничего не сохраняется.
    public func routeChanged(_ output: RouteOutput) {
        guard output.key != routeKey, !isFinished else { return }
        rig.stop()
        isInterrupted = false
        stage = .failed(axes == .car ? "Машина отключилась — тест прерван" : "Наушники отключились — тест прерван")
    }

    /// Фон: пауза; возврат — та же проба с начала.
    public func pause() { rig.pause() }

    public func resumeFromStart() async {
        guard case .trial = stage, !isInterrupted else { return }
        await startCurrent()
    }

    /// Прерывание аудиосессии (звонок без ухода в фон, §6.1): стенд на паузе, ответы ждут «Продолжить».
    public func interrupt() {
        switch stage {
        case .volume, .trial: break
        default: return
        }
        rig.pause()
        isInterrupted = true
    }

    /// «Продолжить» после прерывания: проба — с начала, шаг громкости — та же нейтраль.
    public func resumeAfterInterruption() async {
        guard isInterrupted else { return }
        isInterrupted = false
        switch stage {
        case .trial:
            await startCurrent()
        case .volume:
            do {
                try await loadPair(a: .neutral, b: .neutral, excerpt: 0)
            } catch {
                stage = .failed("Стенд не запустился: \(describe(error))")
            }
        default:
            break
        }
    }

    public func cancel() {
        rig.stop()
    }

    /// Для тестов: текущий план и порядок на экране.
    var currentPlan: TestSession.Plan? { session.phase.plan }
    var isSwapped: Bool { swapped }

    private var isFinished: Bool {
        switch stage {
        case .done, .failed: true
        default: false
        }
    }

    private func startCurrent() async {
        switch session.phase {
        case .finished(let outcome):
            rig.stop()
            if let record = session.record(at: Date()) { eq.applyTestResult(record) }
            stage = .done(outcome)
        case .trial(let plan):
            do {
                try await loadPair(a: plan.a, b: plan.b, excerpt: plan.excerpt)
                guard !isFinished else { return }
                stage = .trial(number: plan.number, confirmation: plan.confirmation)
            } catch {
                stage = .failed("Стенд не запустился: \(describe(error))")
            }
        }
    }

    /// Рендер A и B (коррекция + вкус), выравнивание на L_T, стенд с начала; порядок на экране случайный.
    private func loadPair(a: TastePoint, b: TastePoint, excerpt index: Int) async throws {
        isRendering = true
        defer { isRendering = false }
        let excerpt = excerpts[index % excerpts.count].channels
        let sectionsA = correction + Self.taste(a)
        let sectionsB = correction + Self.taste(b)
        let target = targetLUFS
        let matched = await Task.detached(priority: .userInitiated) {
            Stimuli.levelMatch(Stimuli.render(excerpt, sections: sectionsA),
                               Stimuli.render(excerpt, sections: sectionsB), targetLUFS: target)
        }.value
        guard !isFinished else { return }
        var rng = random
        swapped = Bool.random(using: &rng)
        random = rng
        try rig.load(a: matched.a, b: matched.b)
        playing = 0
        rig.select(swapped ? 1 : 0)
    }

    nonisolated static func taste(_ x: TastePoint) -> [Section] {
        [Section(.lowShelf, EQConstants.bassFreqHz, x.b, q: EQConstants.tasteQ),
         Section(.highShelf, EQConstants.trebleFreqHz, x.t, q: EQConstants.tasteQ)]
    }
}
