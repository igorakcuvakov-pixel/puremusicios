import AVFoundation
import CEQ
import Core
import Foundation
import Observation

/// Тост сверху экрана: 2,5 с, с кнопками — 6 с.
public struct EQToast: Identifiable, Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        case sameDevice(Bool)      // правило 4: «Да» / «Нет»
        case configure             // правило 5: «Настроить»
        case thisIsCar             // правило 5: «Это машина»
    }

    public struct Button: Equatable, Sendable {
        public let title: String
        public let action: Action
    }

    public let id = UUID()
    public let text: String
    public let buttons: [Button]

    public var seconds: Double { buttons.isEmpty ? EQConstants.toastSeconds : EQConstants.toastWithActionsSeconds }
}

/// Состояние эквалайзера для экранов: документ, выход, активный профиль, цепочка, тост, лимитер, «Сравнить».
@MainActor @Observable
public final class EQController {
    /// nil — эквалайзер выключен: элемент без tap (у tap в AVQueuePlayer ≈ 0,4 с тишины на стыке, S10.1 M3).
    public typealias AudioMixFactory = @MainActor (AVAssetTrack, _ gainDB: Double, _ peakDB: Double?, _ itemID: String) throws
        -> AVAudioMix?

    @ObservationIgnored public let engine: EQEngine
    /// Лента измерителей для плана 11 (по умолчанию выключена).
    public var meters: EQMeterFeed { engine.meters }

    public private(set) var document: EQDocument
    public private(set) var output: RouteOutput
    public private(set) var volume: Float
    public private(set) var activeProfileID: String
    public private(set) var chain: Chain
    public private(set) var toast: EQToast?
    public private(set) var limiterLit = false
    public private(set) var isComparing = false
    /// id элементов (трек или поток), у которых tap не создался.
    public private(set) var failedItems: Set<String> = []
    /// Ошибка записи `equalizer.json` для баннера (M13); экран сбрасывает её кнопкой «Понятно».
    public var saveError: (any Error)?
    /// Правили при выключенном эквалайзере: под графиком — «изменения не слышны» и «Включить».
    public private(set) var showsOffNote = false
    /// Режим tap, который обработал звук последним (опрос 10 Гц, наблюдаемый — статус перерисуется сам, M12).
    public private(set) var lastMode: UInt32 = 0
    /// Музыка играет, tap стоит, а опубликованный блок дольше 1 с не применён.
    public private(set) var notConnected = false
    /// Открыть экран эквалайзера (кнопка «Настроить» в тосте, пункт «⋯»).
    public var showsScreen = false
    /// Баннер о повреждённом файле или файле из новой версии; сбрасывается после показа.
    public var banner: String?
    /// Нужность tap сменилась (`wantsTap`: включили или выключили, «Без обработки» ↔ другой профиль): плеер
    /// пересобирает сохранённые треки на AVQueuePlayer с той же секунды (`PlayerEngine.reloadAudioMix`), поток — нет
    /// (I1). Сохранённые треки на своём движке (план 10b) не пересобираются: узел видит новый блок сам.
    @ObservationIgnored public var onTapNeedChange: (@MainActor (Bool) -> Void)?
    /// Играет ли сейчас музыка (плеер) — для проверки «tap подключился» (M12).
    @ObservationIgnored public var isPlaying: @MainActor () -> Bool = { false }

    @ObservationIgnored private let store: EQStore
    @ObservationIgnored private let monitor: RouteMonitor?
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var prompt: (RoutePrompt, RouteOutput)?
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var limiterTask: Task<Void, Never>?
    @ObservationIgnored private var lastLimiterHits: UInt64 = 0
    @ObservationIgnored private var lastLimiterHardHits: UInt64 = 0
    @ObservationIgnored private var limiterOffAt: ContinuousClock.Instant?
    /// id элементов, у которых стоит tap (последняя сборка элемента с этим id).
    @ObservationIgnored private var tappedItems: Set<String> = []
    @ObservationIgnored private var lastWantsTap: Bool?
    @ObservationIgnored private var staleSince: ContinuousClock.Instant?
    /// «Распознать» держит выход (`holdRoute`): смены выхода копятся здесь, профиль не трогается.
    @ObservationIgnored private var routeHeld = false
    @ObservationIgnored private var heldRoute: RouteOutput?

    /// output и volume — для тестов; nil — текущий выход и громкость системы, плюс подписка на их смену.
    public init(paths: StoragePaths, log: @escaping (String) -> Void,
                output: RouteOutput? = nil, volume: Float? = nil, now: @escaping () -> Date = Date.init) {
        self.now = now
        store = EQStore(url: paths.equalizerURL, log: log, now: now)
        engine = EQEngine()
        document = store.document
        banner = store.issue?.banner
        self.output = output ?? RouteMonitor.currentOutput()
        self.volume = volume ?? RouteMonitor.currentVolume()
        activeProfileID = EQProfile.flat.id
        chain = Chain.build(profile: .flat, deltaL: 0)
        monitor = output == nil ? RouteMonitor() : nil
        store.onWriteError = { [weak self] in self?.saveError = $0 }
        resolve(self.output, announce: false)
        monitor?.onRoute = { [weak self] in self?.routeChanged($0) }
        monitor?.onVolume = { [weak self] in self?.volumeChanged($0) }
        monitor?.start()
    }

    /// Приложение: строки журнала — в `DebugLog`.
    public convenience init(paths: StoragePaths) {
        self.init(paths: paths, log: { DebugLog.append($0, paths: paths) })
    }

    // MARK: - Что показывать

    public var activeProfile: EQProfile { document.profile(activeProfileID) ?? .flat }
    public var binding: RouteBinding? { document.binding(output.key) }
    public var isPinned: Bool { document.pin?.key == output.key }
    public var isEnabled: Bool { document.enabled }
    /// Нужен ли tap новым элементам: эквалайзер включён и профиль не «Без обработки» (M11) или включён кроссфид
    /// (он работает и в обходе; у «Без обработки» по умолчанию выключен — см. `crossfeedOn`) или «Громче». Иначе элемент
    /// без tap — склейка AVQueuePlayer без пауз; tap, который уже стоит, получает bypass (бит-в-бит, без лимитера).
    public var wantsTap: Bool { document.enabled && (activeProfile.kind != .flat || crossfeedOn || louderActive) }
    /// Блок — обход (кривой и лимитера нет): эквалайзер выключен или профиль «Без обработки» без «Громче».
    private var bypassed: Bool { (!document.enabled || activeProfile.kind == .flat) && !louderActive }

    /// «Громче» активного профиля (план 25); не трогали — выключено.
    public var louder: Louder { activeProfile.louder ?? .off }
    /// «Громче» звучит: эквалайзер включён, переключатель включён, доля больше нуля. Работает и у «Без обработки»
    /// (тогда блок не обход: кривая ровная, но максимайзер и лимитер на месте).
    public var louderActive: Bool { document.enabled && louder.on && louder.amount > 0 }
    /// Цель подъёма, которую слышно сейчас, дБ.
    public var louderTargetDB: Double { louderActive ? louder.targetDB : 0 }

    /// Кроссфид у активного профиля (план 10b): выбор пользователя для профиля, иначе по виду выхода — наушники да,
    /// машина (CarPlay, «Это машина», профиль «Машина») и динамик нет. Исключение — «Без обработки»: пока пользователь
    /// сам не включил кроссфид, он выключен, профиль бит-в-бит, tap не нужен (`wantsTap` — false) и склейка
    /// AVQueuePlayer без пауз сохраняется. Явный выбор (`crossfeed == true`) работает и там.
    public var crossfeedOn: Bool {
        if let chosen = activeProfile.crossfeed { return chosen }
        if activeProfile.kind == .flat { return false }
        return !outputIsCar && (binding?.kind ?? output.kind).crossfeedByDefault
    }

    public static let offNote = "Эквалайзер выключен — изменения не слышны"
    public static let nextItemNote = "Эквалайзер включится со следующего трека"

    /// «AirPods Pro · Bluetooth».
    public var outputTitle: String {
        let kind = switch output.kind {
        case .headphones: output.portType == "Headphones" ? "Провод" : (output.portType == "USBAudio" ? "USB" : "Bluetooth")
        case .car: "CarPlay"
        case .speaker: "Динамик"
        case .other: "Другой выход"
        }
        return "\(output.portName) · \(kind)"
    }

    /// «Громкость как без эквалайзера · тонкомпенсация +6,2 дБ (громкость 6/16)».
    public var caption: String { EQFormat.caption(loudnessDB: chain.loudnessDB, volume: volume) }

    public var bassRange: ClosedRange<Double> {
        activeProfile.kind == .car ? EQConstants.carBass : EQConstants.headphonesBass
    }

    public var trebleRange: ClosedRange<Double> {
        activeProfile.kind == .car ? EQConstants.carTreble : EQConstants.headphonesTreble
    }

    /// «Без обработки» не редактируется.
    public var isEditable: Bool { activeProfile.kind != .flat }

    /// Выход — машина: CarPlay или Bluetooth, помеченный «Это машина». Громкость телефона там ничего не значит
    /// (громкость крутят на магнитоле), поэтому тонкомпенсация от неё не считается.
    public var outputIsCar: Bool { output.kind == .car || binding?.kind == .car || activeProfile.kind == .car }

    /// Почему тонкомпенсацию нельзя включить; nil — можно.
    public var loudnessBlocker: String? {
        if outputIsCar { return "Громкость машины приложению не видна" }
        switch output.kind {
        case .car: return "Громкость машины приложению не видна"
        case .speaker: return "На динамике не нужна"
        case .other: return "Для этого выхода не применяется"
        case .headphones:
            return binding?.referenceVolume == nil ? "Сначала задай эталон: «Задать сейчас»" : nil
        }
    }

    /// «Эталон: 10/16».
    public var referenceText: String? {
        binding?.referenceVolume.map { "Эталон: \(EQFormat.volumeStep($0))/16" }
    }

    /// Честная строка состояния для текущего трека или потока (M12: режим и «подключился» — из опроса 10 Гц).
    public func statusText(nowPlayingID: String?, isStream: Bool) -> String? {
        guard wantsTap else { return nil }
        if isStream, !EQConstants.streamsUseTap { return "На поток эквалайзер не действует" }
        if let id = nowPlayingID {
            let nodeItems = engine.nodeItems
            if failedItems.contains(id) || nodeItems.hasFailed(id) { return "Не применяется к текущему треку" }
            // Сохранённый трек на своём движке (план 10b): контекст узла — то же, что tap у элемента.
            if !tappedItems.contains(id), !nodeItems.isLive(id) { return Self.nextItemNote }
        }
        switch eq_mode(lastMode) {
        case EQ_MODE_GAIN_ONLY:
            return "\(EQFormat.number(engine.status.last_sample_rate / 1000)) кГц: эквалайзер не применён"
        case EQ_MODE_PASSTHROUGH:
            return "Формат не поддерживается: эквалайзер не применён"
        default:
            return notConnected ? "Эквалайзер к звуку не подключился" : nil
        }
    }

    // MARK: - Плеер

    /// Фабрика для `PlayerEngine(paths:audioMix:streamAudioMix:)`.
    public var audioMixFactory: AudioMixFactory {
        { [unowned self] track, gainDB, peakDB, itemID in
            try self.makeAudioMix(track: track, gainDB: gainDB, peakDB: peakDB, itemID: itemID)
        }
    }

    /// nil — tap не нужен (`wantsTap`): плеер ставит громкость трека сам (`setVolume`).
    /// peakDB — пик файла (nil у потока): запас по пику для авто-громкости.
    public func makeAudioMix(track: AVAssetTrack, gainDB: Double, peakDB: Double? = nil, itemID: String) throws -> AVAudioMix? {
        guard wantsTap else {
            failedItems.remove(itemID)
            tappedItems.remove(itemID)
            return nil
        }
        // KVO громкости молчит, пока сессия неактивна: перечитываем при сборке каждого элемента.
        let current = monitor == nil ? volume : RouteMonitor.currentVolume()
        if current != volume { volumeChanged(current) }
        do {
            let mix = try engine.makeAudioMix(track: track, gainDB: gainDB, peakDB: peakDB)
            failedItems.remove(itemID)
            markTapped(itemID)
            return mix
        } catch {
            failedItems.insert(itemID)
            tappedItems.remove(itemID)
            throw error
        }
    }

    /// У элемента id стоит tap (фабрика; тесты).
    func markTapped(_ id: String) { tappedItems.insert(id) }

    /// Плеер оставил поток без tap (I1: не пересобирается) — эквалайзер подействует со следующего трека.
    public func noteStreamWithoutTap() {
        guard wantsTap else { return }
        show(EQToast(text: Self.nextItemNote, buttons: []))
    }

    // MARK: - События

    public func routeChanged(_ new: RouteOutput) {
        if routeHeld {
            heldRoute = new
            return
        }
        let changed = new != output
        output = new
        volume = monitor == nil ? volume : RouteMonitor.currentVolume()
        resolve(new, announce: changed)
    }

    /// «Распознать»: пока микрофон слушает, аудиосессия в записи и выход может мелькнуть (другой порт, громкая
    /// связь) — профиль, привязки и тосты не трогаются.
    public func holdRoute() {
        routeHeld = true
        heldRoute = nil
    }

    /// Запись кончилась: один пересчёт по выходу, который есть сейчас (если он сменился — как обычная смена выхода).
    public func releaseRoute() {
        guard routeHeld else { return }
        routeHeld = false
        let latest = monitor != nil ? RouteMonitor.currentOutput() : heldRoute
        heldRoute = nil
        if let latest { routeChanged(latest) }
    }

    public func volumeChanged(_ new: Float) {
        guard new != volume else { return }
        volume = new
        recompute(.smooth)
    }

    // MARK: - Действия экрана

    public func setEnabled(_ on: Bool) {
        mutate(immediately: true) {
            $0.enabled = on
            $0.enabledByUser = true
        }
        showsOffNote = false
        recompute(.dip)
    }

    /// Явное действие, которое нужно услышать (коррекция, итог теста), включает эквалайзер — с тостом.
    private func enableForAction() {
        guard !document.enabled else { return }
        mutate(immediately: true) {
            $0.enabled = true
            $0.enabledByUser = true
        }
        showsOffNote = false
        show(EQToast(text: "Эквалайзер включён", buttons: []))
    }

    /// Правка при выключенном эквалайзере не слышна — экран говорит об этом.
    private func noteEditWhileOff() {
        if !document.enabled { showsOffNote = true }
    }

    /// Выбор профиля: onlyUntilDisconnect — закрепление, иначе — новая привязка выхода.
    public func selectProfile(_ id: String, onlyUntilDisconnect: Bool) {
        guard document.profile(id) != nil else { return }
        let output = output
        let date = now()
        mutate(immediately: true) {
            $0 = onlyUntilDisconnect ? RouteResolver.pin(id, for: output, in: $0)
                : RouteResolver.bind(id, for: output, in: $0, now: date)
        }
        activate(id, transition: .dip, announce: false)
        if onlyUntilDisconnect { show(EQToast(text: "Закреплено до отключения", buttons: [])) }
    }

    /// Ползунки вкуса (обе схемы): запись через 0,5 с после последнего изменения. Значения режутся по диапазонам вида
    /// профиля и осей подбора; схема и `previousTaste` не меняются (откат — до последнего подбора).
    public func setTaste(_ taste: Taste) {
        guard isEditable else { return }
        let id = activeProfileID
        let axes = EQConstants.lineAxes
        var next = taste
        next.bassDB = taste.bassDB.clamped(to: bassRange)
        next.trebleDB = taste.trebleDB.clamped(to: trebleRange)
        next.warmthDB = taste.warmthDB.clamped(to: axes[1].range)
        next.presenceDB = taste.presenceDB.clamped(to: axes[2].range)
        next.highDB = taste.highDB.clamped(to: axes[3].range)
        next.airDB = taste.airDB.clamped(to: axes[4].range)
        let value = next
        mutate(immediately: false) { document in
            if let i = document.profiles.firstIndex(where: { $0.id == id }) { document.profiles[i].taste = value }
        }
        noteEditWhileOff()
        recompute(.smooth)
    }

    /// Ползунки «Бас» и «Верх» схемы two.
    public func setTaste(bass: Double, treble: Double) {
        setTaste(Taste(bassDB: bass, trebleDB: treble))
    }

    /// Кроссфид активного профиля (и «Без обработки»: там он идёт в обходе): запись сразу; в аудиопотоке —
    /// рампой 20 мс, без щелчка.
    public func setCrossfeed(_ on: Bool) {
        let id = activeProfileID
        mutate(immediately: true) { document in
            if let i = document.profiles.firstIndex(where: { $0.id == id }) { document.profiles[i].crossfeed = on }
        }
        noteEditWhileOff()
        recompute(.smooth, force: false)
    }

    /// «Громче» активного профиля: запись сразу; в аудиопотоке — рампой. Возвращает true, если это первое включение
    /// вообще: экран показывает разовую заметку о слухе (флаг `louderNoteShown` ставится здесь же).
    @discardableResult
    public func setLouder(_ on: Bool) -> Bool {
        let showNote = on && document.louderNoteShown != true
        editLouder(immediately: true) { $0.on = on }
        if showNote { mutate(immediately: true) { $0.louderNoteShown = true } }
        return showNote
    }

    /// Ползунок «Насколько»: доля 0…1 шагом 5 %; запись через 0,5 с после последнего изменения.
    public func setLouderAmount(_ amount: Double) {
        guard amount.isFinite else { return }
        let step = EQConstants.louderStep
        let snapped = min(max((amount / step).rounded() * step, 0), 1)
        editLouder(immediately: false) { $0.amount = snapped }
    }

    /// Правка «Громче»: смена обхода (профиль «Без обработки») — новым блоком через провал, иначе только атомик цели.
    private func editLouder(immediately: Bool, _ change: (inout Louder) -> Void) {
        let id = activeProfileID
        let wasBypassed = bypassed
        var next = louder
        change(&next)
        mutate(immediately: immediately) { document in
            if let i = document.profiles.firstIndex(where: { $0.id == id }) { document.profiles[i].louder = next }
        }
        noteEditWhileOff()
        recompute(wasBypassed != bypassed ? .dip : .smooth, force: wasBypassed != bypassed)
    }

    public func setLoudness(_ on: Bool) {
        guard isEditable, !on || loudnessBlocker == nil else { return }
        let id = activeProfileID
        mutate(immediately: true) { document in
            if let i = document.profiles.firstIndex(where: { $0.id == id }) { document.profiles[i].loudness = on }
        }
        noteEditWhileOff()
        recompute(.smooth)
    }

    // MARK: - Ручные полосы (план 10, часть 2)

    /// Ручные полосы активного профиля (не трогали — ровные).
    public var manual: ManualEQ { activeProfile.manual ?? .flat }

    /// Ползунок полосы: шаг 0,5 дБ в ±12; запись через 0,5 с после последнего изменения.
    public func setManualGain(_ band: Int, _ gainDB: Double) {
        let step = ManualEQ.gainStep
        let snapped = ((gainDB / step).rounded() * step).finiteClamped(to: ManualEQ.gainRange)
        editManual(band) { $0.gainDB = snapped }
    }

    /// «Расширенно»: частота полосы в ±½ октавы (у полок — угол полки).
    public func setManualHz(_ band: Int, _ hz: Double) {
        guard hz.isFinite, (0..<ManualEQ.bandCount).contains(band) else { return }
        let range = ManualEQ.hzRange(band)
        editManual(band) { $0.freqHz = hz.clamped(to: range) }
    }

    /// «Расширенно»: Q полосы (пик 0,3…8, полка 0,3…1,41).
    public func setManualQ(_ band: Int, _ q: Double) {
        guard q.isFinite, (0..<ManualEQ.bandCount).contains(band) else { return }
        let range = ManualEQ.qRange(band)
        editManual(band) { $0.q = q.clamped(to: range) }
    }

    /// «Сбросить»: ручные полосы ровные, частоты и Q — по умолчанию. Скачок сразу в нескольких полосах — провалом.
    public func resetManual() {
        guard isEditable, activeProfile.manual != nil else { return }
        let id = activeProfileID
        mutate(immediately: true) { document in
            if let i = document.profiles.firstIndex(where: { $0.id == id }) { document.profiles[i].manual = nil }
        }
        noteEditWhileOff()
        recompute(.dip)
    }

    private func editManual(_ band: Int, _ change: (inout ManualBand) -> Void) {
        guard isEditable, (0..<ManualEQ.bandCount).contains(band) else { return }
        let id = activeProfileID
        var manual = self.manual
        if manual.bands.count < ManualEQ.bandCount {
            manual.bands += Array(repeating: ManualBand(), count: ManualEQ.bandCount - manual.bands.count)
        }
        change(&manual.bands[band])
        guard manual != activeProfile.manual else { return }
        mutate(immediately: false) { document in
            if let i = document.profiles.firstIndex(where: { $0.id == id }) { document.profiles[i].manual = manual }
        }
        noteEditWhileOff()
        recompute(.smooth)
    }

    /// «Задать сейчас»: текущая громкость становится эталоном выхода.
    public func setReferenceVolumeNow() {
        let key = output.key
        let reference = monitor == nil ? volume : RouteMonitor.currentVolume()
        volume = reference
        mutate(immediately: true) { document in
            if let i = document.bindings.firstIndex(where: { $0.key == key }) { document.bindings[i].referenceVolume = reference }
        }
        recompute(.smooth)
    }

    /// Коррекция (nil — «Без коррекции»). У встроенного профиля создаётся свой профиль и привязывается к выходу.
    public func setCorrection(_ correction: Correction?) {
        guard isEditable else { return }
        if correction != nil { enableForAction() }
        var id = activeProfileID
        let output = output
        let date = now()
        if activeProfile.builtin, let correction {
            var profile = activeProfile
            profile.id = "p-" + UUID().uuidString.prefix(8).lowercased()
            profile.name = Self.profileName(for: correction, fallback: output.portName)
            profile.builtin = false
            profile.lastTest = nil
            id = profile.id
            mutate(immediately: true) { document in
                document.profiles.append(profile)
                document = RouteResolver.bind(profile.id, for: output, in: document, now: date)
            }
        }
        let target = id
        mutate(immediately: true) { document in
            if let i = document.profiles.firstIndex(where: { $0.id == target }) { document.profiles[i].correction = correction }
        }
        activate(target, transition: .dip, announce: false)
    }

    /// Встроенная коррекция по id ресурса.
    public func applyBuiltinCorrection(_ id: String) throws {
        setCorrection(try AutoEQ.builtin(id))
    }

    /// Вставленный текст или файл. Ошибка разбора — профиль не меняется.
    public func importCorrection(text: String, name: String) throws {
        setCorrection(try AutoEQ.imported(text: text, name: name))
    }

    // MARK: - Свои профили (план 10, часть 3)

    /// Имя, которое предлагает «Новый профиль»: «Мой профиль», занято — «Мой профиль 2».
    public var newProfileName: String { ProfileEditor.uniqueName(ProfileEditor.defaultName, in: document) }

    /// «Новый профиль»: имя без повторов, начало — копия активного или ровный; «Для этого выхода» — выход запоминает
    /// профиль, «Вручную» — включён до отключения, выход помнит прежний. Запись сразу.
    @discardableResult
    public func createProfile(name: String, start: ProfileStart, binding choice: ProfileBinding) -> String {
        let id = ProfileEditor.newID()
        let profile = ProfileEditor.make(id: id, name: ProfileEditor.uniqueName(name, in: document), start: start,
                                         current: activeProfile, output: binding?.kind ?? output.kind)
        let output = output
        let date = now()
        mutate(immediately: true) { document in
            document.profiles.append(profile)
            document = choice == .thisOutput ? RouteResolver.bind(id, for: output, in: document, now: date)
                : RouteResolver.pin(id, for: output, in: document)
        }
        activate(id, transition: .dip, announce: false)
        show(EQToast(text: "Профиль «\(profile.name)» создан", buttons: []))
        return id
    }

    /// «Из пресета»: обычный свой профиль с именем, видом и полосами пресета; включается для этого выхода.
    @discardableResult
    public func createProfile(from preset: EQPreset) -> String {
        createProfile(name: preset.name, start: .preset(preset), binding: .thisOutput)
    }

    /// Переименовать свой профиль (имя без повторов); встроенный и пустое имя — без изменений.
    public func renameProfile(_ id: String, to name: String) {
        let next = ProfileEditor.rename(id, to: name, in: document)
        guard next != document else { return }
        mutate(immediately: true) { $0 = next }
    }

    /// «Дублировать»: копия рядом, становится профилем этого выхода.
    @discardableResult
    public func duplicateProfile(_ id: String) -> String? {
        guard let (next, copyID) = ProfileEditor.duplicate(id, newID: ProfileEditor.newID(), in: document) else { return nil }
        let output = output
        let date = now()
        mutate(immediately: true) { $0 = RouteResolver.bind(copyID, for: output, in: next, now: date) }
        activate(copyID, transition: .dip, announce: false)
        show(EQToast(text: "Профиль «\(document.profile(copyID)?.name ?? "")» создан", buttons: []))
        return copyID
    }

    /// «Сбросить» встроенный профиль к исходным настройкам.
    public func resetProfile(_ id: String) {
        let next = ProfileEditor.reset(id, in: document)
        guard next != document else { return }
        mutate(immediately: true) { $0 = next }
        if id == activeProfileID { recompute(.dip) }
    }

    /// Удалить свой профиль: привязки — на встроенные по виду, тост о перенесённых.
    public func deleteProfile(_ id: String) {
        var moved: [String] = []
        let fallbackName = document.profile(RouteResolver.fallback(for: binding?.kind ?? .headphones))?.name ?? ""
        mutate(immediately: true) { document in
            let result = RouteResolver.deleteProfile(id, in: document)
            document = result.document
            moved = result.moved
        }
        if let first = moved.first {
            show(EQToast(text: "Профиль удалён — \(first) теперь «\(fallbackName)»", buttons: []))
        }
        resolve(output, announce: false)
    }

    /// План 23: документ из резервной копии (заменой или `merging` — решает вызывающий). Пишется сразу, профиль
    /// текущего выхода выбирается заново.
    public func restore(_ restored: EQDocument) {
        var next = restored
        next.schemaVersion = EQDocument.currentSchema
        mutate(immediately: true) { $0 = next }
        resolve(output, announce: false)
    }

    /// «Это машина» в списке устройств (и кнопка тоста правила 5).
    public func markCar(_ key: RouteKey, isCar: Bool) {
        mutate(immediately: true) { $0 = RouteResolver.markCar(key, isCar: isCar, in: $0) }
        if key == output.key { resolve(output, announce: true) }
    }

    public func removeBinding(_ key: RouteKey) {
        mutate(immediately: true) { document in
            document.bindings.removeAll { $0.key == key }
            if document.pin?.key == key { document.pin = nil }
        }
        if key == output.key { resolve(output, announce: false) }
    }

    /// Кнопки тоста.
    public func perform(_ action: EQToast.Action) {
        dismissToast()
        guard let (prompt, promptOutput) = prompt else {
            if action == .configure { showsScreen = true }
            return
        }
        self.prompt = nil
        let date = now()
        switch (action, prompt) {
        case (.sameDevice(let yes), .sameDevice(_, let newKey, let oldKey)):
            mutate(immediately: true) {
                $0 = yes ? RouteResolver.confirmSameDevice(newKey: newKey, oldKey: oldKey, in: $0, now: date)
                    : RouteResolver.rejectSameDevice(promptOutput, in: $0, now: date)
            }
            if promptOutput == output { resolve(output, announce: !yes) }
        case (.thisIsCar, .newDevice(_, let key)):
            markCar(key, isCar: true)
        case (.configure, _):
            showsScreen = true
        default:
            break
        }
    }

    public func dismissToast() {
        toastTask?.cancel()
        toastTask = nil
        toast = nil
    }

    /// «Сравнить» (удерживать): bypass той же громкости.
    public func setComparing(_ on: Bool) {
        guard on != isComparing else { return }
        isComparing = on
        publish(.dip)
    }

    /// Итог теста: вкус профиля, запись теста, привязка выхода к профилю.
    public func applyTestResult(_ record: TestRecord) {
        enableForAction()
        let id = activeProfileID
        let output = output
        let date = now()
        mutate(immediately: true) { document in
            if let i = document.profiles.firstIndex(where: { $0.id == id }) {
                document.profiles[i].taste = record.result
                document.profiles[i].lastTest = record
                document.profiles[i].previousTaste = nil     // откат относится к подбору по линии, не к старому
            }
            if document.pin == nil { document = RouteResolver.bind(id, for: output, in: document, now: date) }
        }
        recompute(.dip)
    }

    /// Итог подбора поиском по линии (спека 2026-12-07, §4.11). apply — вкус в профиль выхода (прежний — в
    /// `previousTaste`), запись подбора с `applied = true`, привязка выхода, смена через провал; иначе — только запись
    /// с `applied = false`, звук не меняется; применённая запись («line5», `applied == true`) при этом остаётся —
    /// иначе подпись под ползунками соврала бы про вкус, который играет на самом деле (отступление от спеки §4.11).
    /// «Поставить новый всё равно» — повторный вызов с apply.
    /// В «Без обработки» (`.flat`) не пишет ничего: у неё нет вкуса, а `Chain.build` её хранимый вкус не пропускает.
    public func applyLineResult(_ record: TestRecord, apply: Bool) {
        guard activeProfile.kind != .flat else { return }
        var record = record
        record.applied = apply
        let id = activeProfileID
        let saved = record
        guard apply else {
            mutate(immediately: true) { document in
                if let i = document.profiles.firstIndex(where: { $0.id == id }),
                   document.profiles[i].lastTest?.applied != true {
                    document.profiles[i].lastTest = saved
                }
            }
            return
        }
        enableForAction()
        let output = output
        let date = now()
        mutate(immediately: true) { document in
            if let i = document.profiles.firstIndex(where: { $0.id == id }), document.profiles[i].lastTest != saved {
                document.profiles[i].previousTaste = document.profiles[i].taste
                document.profiles[i].taste = saved.result
                document.profiles[i].lastTest = saved
            }
            if document.pin == nil { document = RouteResolver.bind(id, for: output, in: document, now: date) }
        }
        recompute(.dip)
    }

    /// «Вернуть как было»: вкус до последнего подбора, `previousTaste` — nil, `lastTest.applied` — false, через провал.
    public func rollbackTaste() {
        guard let previous = activeProfile.previousTaste else { return }
        let id = activeProfileID
        mutate(immediately: true) { document in
            if let i = document.profiles.firstIndex(where: { $0.id == id }) {
                document.profiles[i].taste = previous
                document.profiles[i].previousTaste = nil
                document.profiles[i].lastTest?.applied = false
            }
        }
        recompute(.dip)
    }

    /// Уход в фон: отложенная запись — сейчас.
    public func flush() { store.flush() }

    // MARK: - Лимитер (опрос 10 Hz, пока экран открыт)

    public func startLimiterPolling() {
        guard limiterTask == nil else { return }
        lastLimiterHits = eq_limiter_hits(engine.raw)
        lastLimiterHardHits = eq_limiter_hard_hits(engine.raw)
        limiterTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1 / EQConstants.limiterPollHz))
                self?.pollLimiter()
            }
        }
    }

    public func stopLimiterPolling() {
        limiterTask?.cancel()
        limiterTask = nil
        limiterLit = false
    }

    func pollLimiter(at instant: ContinuousClock.Instant = .now) {
        let status = engine.status
        if status.last_mode != lastMode { lastMode = status.last_mode }
        // M12: играет, tap нужен, а опубликованный блок не применён дольше 1 с — AVFoundation tap не зовёт.
        if wantsTap, isPlaying(), status.applied_version != status.published_version {
            if staleSince == nil { staleSince = instant }
        } else {
            staleSince = nil
        }
        let stale = staleSince.map { instant - $0 >= .seconds(1) } ?? false
        if stale != notConnected { notConnected = stale }
        // С «Громче» лимитер работает почти всегда: индикатор — только когда тяжело (сильнее −3 дБ, `EQ_LIM_HARD_DB`).
        let hits = eq_limiter_hits(engine.raw), hard = eq_limiter_hard_hits(engine.raw)
        let fired = louderActive ? hard != lastLimiterHardHits : hits != lastLimiterHits
        lastLimiterHits = hits
        lastLimiterHardHits = hard
        if fired { limiterOffAt = instant + .seconds(EQConstants.limiterIndicatorSeconds) }
        let lit = limiterOffAt.map { instant < $0 } ?? false
        if lit != limiterLit { limiterLit = lit }
    }

    // MARK: - Внутреннее

    private enum Transition { case smooth, dip }

    private func resolve(_ output: RouteOutput, announce: Bool) {
        let decision = RouteResolver.resolve(output, in: document, now: now())
        if decision.document != document {
            // lastSeen и новые привязки: не повод писать файл на каждой смене выхода сразу, но и не терять.
            mutate(immediately: decision.document.bindings.count != document.bindings.count) { $0 = decision.document }
        }
        switch decision.prompt {
        case .sameDevice(let label, _, _)?:
            prompt = (decision.prompt!, output)
            show(EQToast(text: "Похоже, это «\(label)» — тот же профиль?",
                         buttons: [.init(title: "Да", action: .sameDevice(true)),
                                   .init(title: "Нет", action: .sameDevice(false))]))
            activate(decision.profileID, transition: .dip, announce: false)
        case .newDevice(let label, _)?:
            prompt = (decision.prompt!, output)
            show(EQToast(text: "Новое устройство «\(label)»",
                         buttons: [.init(title: "Настроить", action: .configure),
                                   .init(title: "Это машина", action: .thisIsCar)]))
            activate(decision.profileID, transition: .dip, announce: false)
        case nil:
            activate(decision.profileID, transition: .dip, announce: announce)
        }
    }

    private func activate(_ id: String, transition: Transition, announce: Bool) {
        let changed = id != activeProfileID
        activeProfileID = id
        recompute(changed ? .dip : transition, force: !changed)
        if changed, announce { show(EQToast(text: "Профиль: \(activeProfile.name)", buttons: [])) }
    }

    private func recompute(_ transition: Transition, force: Bool = true) {
        let profile = activeProfile
        var deltaL = 0.0
        if profile.loudness, output.kind == .headphones, !outputIsCar, let reference = binding?.referenceVolume {
            deltaL = LoudnessComp.deltaL(reference: reference, volume: volume)
        }
        let next = Chain.build(profile: profile, deltaL: deltaL)
        if next != chain || force {
            chain = next
            publish(transition)
        }
        publishCrossfeed()                       // выход или профиль сменились, а цепочка та же — кроссфид свой
        engine.setLouder(Float(louderTargetDB))  // и «Громче» тоже
        checkTapNeed()
    }

    /// Кроссфид — часть эквалайзера: выключен эквалайзер — выключен и он. «Сравнить» его не трогает.
    private func publishCrossfeed() {
        engine.setCrossfeed(document.enabled && crossfeedOn ? 1 : 0)
    }

    private func checkTapNeed() {
        let wants = wantsTap
        defer { lastWantsTap = wants }
        guard let last = lastWantsTap, last != wants else { return }
        onTapNeedChange?(wants)
    }

    private func publish(_ transition: Transition) {
        let t: eq_transition = transition == .dip ? EQ_DIP : EQ_SMOOTH
        if bypassed {
            // Выключен или «Без обработки»: tap, который уже стоит, пропускает звук бит-в-бит (I1, M11); включённый
            // кроссфид работает и тут — без лимитера.
            engine.publish(Chain.identitySpecs, gainDB: 0, transition: t, bypass: true)
        } else if isComparing {
            // Эквалайзер звучит с громкостью как без него (авто-громкость): сравнение — просто без кривой.
            engine.publish(Chain.identitySpecs, gainDB: 0, transition: t)
        } else {
            engine.publish(chain.specs, gainDB: 0, transition: t, auto: chain.autoGain)
        }
    }

    private func mutate(immediately: Bool, _ change: (inout EQDocument) -> Void) {
        store.update(immediately: immediately, change)
        document = store.document
    }

    private func show(_ toast: EQToast) {
        toastTask?.cancel()
        self.toast = toast
        let id = toast.id
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(toast.seconds))
            guard !Task.isCancelled, let self, self.toast?.id == id else { return }
            self.toast = nil
            self.prompt = nil
        }
    }

    private static func profileName(for correction: Correction, fallback: String) -> String {
        switch correction.source {
        case .builtin(let id): AutoEQ.modelName(id)
        case .imported(let name, _): name.isEmpty ? fallback : name
        }
    }

    #if DEBUG
    /// Тесты и отладка: профиль с коррекцией Example A, «Бас» bass, «Верх» 0, тонкомпенсация выключена,
    /// закреплён на текущем выходе, эквалайзер включён.
    public func seedExampleA(bass: Double = 0) {
        let filters = [FilterSpec(kind: .lowShelf, freqHz: 105, gainDB: 0.5, q: 0.7),
                       FilterSpec(kind: .peak, freqHz: 427, gainDB: -2.6, q: 0.8),
                       FilterSpec(kind: .peak, freqHz: 2400, gainDB: 3.0, q: 2.0),
                       FilterSpec(kind: .peak, freqHz: 5600, gainDB: -3.4, q: 3.5),
                       FilterSpec(kind: .peak, freqHz: 8200, gainDB: 2.5, q: 2.0),
                       FilterSpec(kind: .highShelf, freqHz: 10_000, gainDB: -1.8, q: 0.7)]
        let profile = EQProfile(id: "p-example-a", name: "Example A", kind: .headphones, builtin: false,
                                correction: Correction(source: .imported(name: "Example A", text: ""), filters: filters,
                                                       declaredPreampDB: -3.3, clampNotes: []))
        let output = output
        mutate(immediately: true) { document in
            document.profiles.removeAll { $0.id == profile.id }
            document.profiles.append(profile)
            document = RouteResolver.pin(profile.id, for: output, in: document)
            document.enabled = true
        }
        resolve(output, announce: false)
        setTaste(bass: bass, treble: 0)
    }
    #endif
}

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self { min(max(self, range.lowerBound), range.upperBound) }
}
