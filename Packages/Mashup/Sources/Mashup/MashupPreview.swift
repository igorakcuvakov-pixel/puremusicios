import AudioToolbox
import AVFoundation
import Foundation
import Library
import Observation

/// Превью миксапа на своём `AVAudioEngine` (не `LocalEngine` библиотеки, спека §3.5, G7): по плееру на дорожку
/// (`AVAudioPlayerNode`, буферы 4096 кадров, 4 в очереди — 341 мс) → сумма (`AVAudioMixerNode`, мастер) →
/// системный пиковый лимитер → выход. Каждую дорожку сводит свой `MixSession` (клипы, фейды, переходы) на очереди
/// подачи, не в RT-потоке; своих колбэков рендера у графа нет.
///
/// Правки во время звучания (`update`):
/// - громкость, mute и solo дорожки, мастер — громкость её плеера и суммы: слышно в следующем цикле рендера;
/// - гейн клипа, фейды, вид перехода — в следующие буферы (≤ 341 мс), без остановки;
/// - структура (клип добавлен, убран, сдвинут, обрезан; темп, тон, стемы, длина перехода) — клипы готовятся
///   в фоне, старое звучит; готово — дорожки перезапускаются с того же такта (плейхед на месте).
/// Перед звуком `willStart` ставит библиотеку на паузу: два движка вместе не играют.
@MainActor @Observable
public final class MashupPreview {
    public enum State: Equatable, Sendable {
        case idle
        /// Готовятся клипы (растяжение, тон): готово из всего.
        case preparing(done: Int, total: Int)
        case playing
        case failed(String)
    }

    public private(set) var state: State = .idle
    /// Позиция плейхеда, кадры проекта (48 кГц) по темпу звучащего плана.
    public private(set) var positionFrames = 0
    /// Правка готовится (клипы в фоне), звучит прежний вариант.
    public private(set) var isApplyingEdit = false

    public var positionSeconds: Double { Double(positionFrames) / MashupConstants.sampleRate }
    /// Позиция в долях проекта по темпу звучащего плана: после смены темпа плейхед остаётся на своём такте.
    public var positionBeats: Double { Double(positionFrames) / MashupTimeline.framesPerBeat(bpm: positionBPM) }
    public var isPlaying: Bool { state == .playing }
    public var isBusy: Bool {
        switch state {
        case .preparing, .playing: true
        case .idle, .failed: false
        }
    }

    /// Вызывается перед стартом звука (пауза плеера библиотеки).
    @ObservationIgnored public var willStart: (@MainActor () -> Void)?

    @ObservationIgnored private let workspace: MashupWorkspace
    @ObservationIgnored private var graph: LiveMixGraph?
    @ObservationIgnored private var feeders: [String: PreviewFeeder] = [:]
    /// Подложка стиля (треск lo-fi) — свой плеер в «пост», идёт всё время звучания (без треска — тишина).
    @ObservationIgnored private var bedFeeder: PreviewFeeder?
    @ObservationIgnored private var live: LivePlan?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var editTask: Task<Void, Never>?
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var startFrame = 0
    @ObservationIgnored private var positionBPM = 120.0
    /// Громкости дорожек и мастер последней правки — их получает и перезапущенный граф.
    @ObservationIgnored private var volumes: [String: Float] = [:]
    @ObservationIgnored private var master: Float = 1
    @ObservationIgnored private var generation = 0
    /// Запуск дорожек: колбэки прежних подающих не трогают новые.
    @ObservationIgnored private var laneRun = 0
    @ObservationIgnored private var endedLanes: Set<String> = []
    /// Стиль мастера (план 24): Swift-звенья дорожек и AU varispeed/реверб графа.
    @ObservationIgnored private var style: StyleParams?
    @ObservationIgnored private var styles: MashupStyles = .none

    public init(workspace: MashupWorkspace) {
        self.workspace = workspace
    }

    /// Играть разложенный проект с `seconds`. Идущее превью останавливается.
    public func play(_ project: MashupProject, styles: MashupStyles = .none, fromSeconds seconds: Double) {
        play(project, styles: styles, fromBeats: seconds * project.bpm / 60)
    }

    /// Играть с доли проекта `beats`. Идущее превью останавливается и готовится заново; перемотка идущего — `seek`.
    public func play(_ project: MashupProject, styles: MashupStyles = .none, fromBeats beats: Double) {
        stop()
        generation += 1
        let generation = self.generation
        let laid = MashupTimeline.layout(project)
        self.styles = styles
        style = styles.project?.params
        positionBPM = laid.bpm
        let from = max(0, Int((beats * MashupTimeline.framesPerBeat(bpm: laid.bpm)).rounded()))
        positionFrames = from
        volumes = MixPlan.laneVolumes(laid)
        master = Float(pow(10, laid.masterGainDB / 20))
        state = .preparing(done: 0, total: 0)
        let progress: @Sendable (Int, Int) -> Void = { [weak self] done, total in
            let target = self
            Task { @MainActor in target?.prepared(done, of: total, generation) }
        }
        task = Task { [weak self, workspace] in
            do {
                let live = try await workspace.livePlan(laid, styles: styles, progress: progress)
                try Task.checkCancellation()
                guard let self, self.generation == generation else { return }
                // с доли последней перемотки во время подготовки (`seek`), не с той, что была при нажатии ▶
                try self.startLanes(live, from: min(self.positionFrames, max(0, live.plan.totalFrames - 1)))
            } catch is CancellationError {
            } catch MashupError.cancelled {
            } catch {
                guard let self, self.generation == generation else { return }
                self.fail(error.localizedDescription)
            }
        }
    }

    /// Перемотка на долю `beats` идущего превью. Подготовка ещё идёт — она не начинается заново, звук начнётся
    /// с новой доли; звучит — дорожки перезапускаются с новой доли из уже готового плана (клипы не готовятся
    /// снова, «Готовлю клипы…» не появляется). Превью не идёт — ничего: курсор держит экран.
    public func seek(toBeats beats: Double) {
        switch state {
        case .idle, .failed:
            return
        case .preparing:
            positionFrames = max(0, Int((beats * MashupTimeline.framesPerBeat(bpm: positionBPM)).rounded()))
        case .playing:
            guard let live else { return }
            let from = max(0, Int((beats * MashupTimeline.framesPerBeat(bpm: live.plan.bpm)).rounded()))
            do {
                try startLanes(live, from: min(from, max(0, live.plan.totalFrames - 1)))
            } catch {
                fail(error.localizedDescription)
            }
        }
    }

    /// Правка проекта во время превью: громкости — сразу, параметры клипов — в следующие буферы, структура —
    /// подготовка в фоне и перезапуск дорожек с того же такта. Превью не идёт — ничего.
    public func update(_ project: MashupProject, styles: MashupStyles = .none) {
        switch state {
        case .idle, .failed:
            return
        case .preparing:
            // Клипы ещё готовятся: начать заново с той же доли уже с правкой (готовое берётся из кэша).
            play(project, styles: styles, fromBeats: positionBeats)
        case .playing:
            let laid = MashupTimeline.layout(project)
            volumes = MixPlan.laneVolumes(laid)
            master = Float(pow(10, laid.masterGainDB / 20))
            graph?.setVolumes(volumes, master: master)
            self.styles = styles
            applyMasterStyle(styles.project?.params)
            if editTask == nil, let next = live?.reusing(laid, styles: styles), applyInPlace(next) { return }
            restructure(laid, styles: styles)
        }
    }

    /// Стиль мастера на ходу: AU — сразу, Swift-звенья дорожек — в следующие буферы.
    private func applyMasterStyle(_ params: StyleParams?) {
        guard params != style else { return }
        style = params
        graph?.rack.apply(params)
        for feeder in feeders.values { feeder.updateStyle(params) }
        bedFeeder?.updateStyle(params)
    }

    /// Остановить звук и подготовку.
    public func stop() {
        generation += 1
        task?.cancel()
        task = nil
        editTask?.cancel()
        editTask = nil
        isApplyingEdit = false
        ticker?.cancel()
        ticker = nil
        stopLanes()
        graph?.stop()
        graph = nil
        live = nil
        if state != .idle, !isFailed { state = .idle }
    }

    /// Сбросить ошибку.
    public func clearError() {
        if isFailed { state = .idle }
    }

    private var isFailed: Bool {
        if case .failed = state { return true }
        return false
    }

    // MARK: - Дорожки

    /// Те же клипы, новые гейны/фейды/переходы: каждая дорожка получает свой план, следующий буфер — с правкой.
    private func applyInPlace(_ next: LivePlan) -> Bool {
        guard let live, Set(next.plan.laneIDs) == Set(feeders.keys),
              live.plan.hasSameShape(as: next.plan) else { return false }
        for (id, feeder) in feeders where !feeder.update(next.plan.lane(id)) { return false }
        self.live = next
        return true
    }

    /// Структурная правка: клипы готовятся в фоне, старое играет; готово — дорожки с той же доли.
    private func restructure(_ laid: MashupProject, styles: MashupStyles) {
        editTask?.cancel()
        isApplyingEdit = true
        let generation = self.generation
        editTask = Task { [weak self, workspace] in
            do {
                let next = try await workspace.livePlan(laid, styles: styles)
                try Task.checkCancellation()
                guard let self, self.generation == generation, self.state == .playing else { return }
                self.tick()
                let from = Int((self.positionBeats * MashupTimeline.framesPerBeat(bpm: next.plan.bpm)).rounded())
                self.editTask = nil
                self.isApplyingEdit = false
                guard from < next.plan.totalFrames else {
                    self.stop()   // после правки проект кончился раньше плейхеда
                    return
                }
                try self.startLanes(next, from: max(0, from))
            } catch is CancellationError {
            } catch MashupError.cancelled {
            } catch {
                guard let self, self.generation == generation else { return }
                self.fail(error.localizedDescription)
            }
        }
    }

    /// Запустить (или перезапустить) все дорожки плана с кадра `from`, общим якорем.
    private func startLanes(_ live: LivePlan, from: Int) throws {
        if graph == nil {
            willStart?()
            #if os(iOS)
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
            #endif
        }
        // Каждый запуск дорожек — свежий граф: дорожки подключаются до старта движка. На работающем движке новый
        // вход суммы включается не сразу (за цепочкой стиля — через несколько циклов), и дорожка теряла бы начало.
        stopLanes()
        self.graph?.stop()
        let graph = LiveMixGraph()
        self.graph = graph
        laneRun += 1
        let run = laneRun
        let generation = self.generation
        endedLanes = []
        let lanes = live.plan.laneIDs
        let style = self.style
        graph.rack.apply(style)
        let players = try graph.addLanes(lanes)
        try graph.start()
        for (id, player) in zip(lanes, players) {
            let processor = style.map { StyleProcessor(params: $0, grid: live.plan.styleGrid) }
            let feeder = PreviewFeeder(session: MixSession(plan: live.plan.lane(id), startFrame: from, limited: false,
                                                           processor: processor),
                                       player: player,
                                       onEnd: { [weak self] in
                                           Task { @MainActor in self?.laneEnded(id, run: run, generation: generation) }
                                       },
                                       onError: { [weak self] message in
                                           Task { @MainActor in
                                               guard let self, self.generation == generation else { return }
                                               self.fail(message)
                                           }
                                       })
            feeder.prime(MashupConstants.previewQueuedBuffers)
            feeders[id] = feeder
        }
        // подложка — во времени выхода: кадр контента / скорость
        let bedStart = Int((Double(from) / max(style?.speed ?? 1, 0.01)).rounded())
        let bed = PreviewFeeder(session: BedSource(params: style, startFrame: bedStart), player: graph.bed,
                                onEnd: {}, onError: { _ in })
        bed.prime(MashupConstants.previewQueuedBuffers)
        bedFeeder = bed
        graph.setVolumes(volumes, master: master)
        graph.play(players + [graph.bed])
        self.live = live
        startFrame = from
        positionFrames = from
        positionBPM = live.plan.bpm
        state = .playing
        if ticker == nil {
            ticker = Task { [weak self] in
                while !Task.isCancelled {
                    self?.tick()
                    try? await Task.sleep(for: .milliseconds(33))
                }
            }
        }
    }

    private func stopLanes() {
        for feeder in feeders.values { feeder.stop() }
        feeders = [:]
        bedFeeder?.stop()
        bedFeeder = nil
        graph?.removeLanes()
    }

    private func laneEnded(_ id: String, run: Int, generation: Int) {
        guard self.generation == generation, laneRun == run else { return }
        endedLanes.insert(id)
        guard endedLanes.count >= feeders.count else { return }
        let tail = style?.tailSeconds ?? 0
        guard tail > 0 else { return stop() }
        // хвост реверба дозвучивает, потом стоп (если за это время не перезапустили)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(tail))
            guard let self, self.generation == generation, self.laneRun == run else { return }
            self.stop()
        }
    }

    private func prepared(_ done: Int, of total: Int, _ generation: Int) {
        guard self.generation == generation, case .preparing = state else { return }
        state = .preparing(done: done, total: total)
    }

    private func tick() {
        guard let frames = graph?.playedFrames() else { return }
        positionFrames = startFrame + max(0, frames)
    }

    private func fail(_ message: String) {
        stop()
        state = .failed(message)
    }
}

/// Граф живого превью: плееры дорожек → сумма (громкость = мастер) → стиль мастера (varispeed → реверб, план 24;
/// без стиля — bypass) → пост (+ плеер подложки стиля) → пиковый лимитер (`AUPeakLimiter`) → выход.
/// Громкость дорожки — `AVAudioPlayerNode.volume`, её применяет микшер в следующем цикле рендера. Своих
/// RT-колбэков нет: в аудиопотоке только узлы системы.
final class LiveMixGraph {
    let engine: AVAudioEngine
    let sum = AVAudioMixerNode()
    let rack = StyleRack()
    let post = AVAudioMixerNode()
    /// Плеер подложки стиля (треск lo-fi): после varispeed и реверба.
    let bed = AVAudioPlayerNode()
    let limiter: AVAudioUnitEffect
    private(set) var lanes: [(id: String, player: AVAudioPlayerNode)] = []

    static let limiterDescription = AudioComponentDescription(componentType: kAudioUnitType_Effect,
                                                              componentSubType: kAudioUnitSubType_PeakLimiter,
                                                              componentManufacturer: kAudioUnitManufacturer_Apple,
                                                              componentFlags: 0, componentFlagsMask: 0)

    init(engine: AVAudioEngine = AVAudioEngine()) {
        self.engine = engine
        limiter = AVAudioUnitEffect(audioComponentDescription: Self.limiterDescription)
        engine.attach(sum)
        engine.attach(rack.varispeed)
        engine.attach(rack.reverb)
        engine.attach(post)
        engine.attach(bed)
        engine.attach(limiter)
        engine.connect(sum, to: rack.varispeed, format: ClipRenderer.format)
        engine.connect(rack.varispeed, to: rack.reverb, format: ClipRenderer.format)
        engine.connect(rack.reverb, to: post, format: ClipRenderer.format)
        engine.connect(bed, to: post, format: ClipRenderer.format)
        engine.connect(post, to: limiter, format: ClipRenderer.format)
        engine.connect(limiter, to: engine.mainMixerNode, format: ClipRenderer.format)
        rack.apply(nil)   // после подключения: AU уже в движке
    }

    func start() throws {
        engine.prepare()
        try engine.start()
    }

    func stop() {
        removeLanes()
        bed.stop()
        engine.stop()
    }

    /// Новые плееры дорожек, подключённые к сумме. Подключаются при остановленном движке: на работающем новый вход
    /// суммы включается не сразу (за цепочкой стиля — через несколько циклов рендера), и дорожка опоздала бы
    /// к общему старту. Работал — запускается снова.
    func addLanes(_ ids: [String]) throws -> [AVAudioPlayerNode] {
        let running = engine.isRunning
        if running { engine.pause() }
        var players: [AVAudioPlayerNode] = []
        for id in ids {
            let player = AVAudioPlayerNode()
            engine.attach(player)
            engine.connect(player, to: sum, format: ClipRenderer.format)
            lanes.append((id, player))
            players.append(player)
        }
        if running { try engine.start() }
        return players
    }

    /// Один плеер дорожки (`addLanes`).
    func addLane(_ id: String) throws -> AVAudioPlayerNode {
        try addLanes([id])[0]
    }

    /// Остановить и отключить все плееры дорожек (очереди буферов сбрасываются).
    func removeLanes() {
        for lane in lanes {
            lane.player.stop()
            engine.disconnectNodeOutput(lane.player)
            engine.detach(lane.player)
        }
        lanes = []
    }

    /// Громкости дорожек (нет в словаре — 1) и мастер.
    func setVolumes(_ volumes: [String: Float], master: Float) {
        for lane in lanes { lane.player.volume = volumes[lane.id] ?? 1 }
        sum.outputVolume = master
    }

    /// Все плееры — с одного якоря (50 мс вперёд): дорожки не расходятся ни на кадр.
    func play(_ players: [AVAudioPlayerNode]) {
        if engine.isInManualRenderingMode {
            for player in players { player.play() }
            return
        }
        let anchor = AVAudioTime(hostTime: mach_absolute_time() + AVAudioTime.hostTime(forSeconds: 0.05))
        for player in players { player.play(at: anchor) }
    }

    /// Сколько кадров отыграно с якоря (по первому плееру); nil — ещё не играет.
    func playedFrames() -> Int? {
        guard let player = lanes.first?.player, let time = player.lastRenderTime, time.isSampleTimeValid,
              let playerTime = player.playerTime(forNodeTime: time) else { return nil }
        return Int(playerTime.sampleTime)
    }
}

/// Что подаёт `PreviewFeeder`: сведение дорожки (`MixSession`) или подложка стиля (`BedSource`).
protocol PreviewSource: AnyObject {
    /// Следующие кадры в `buffer`; 0 — конец.
    func render(into buffer: AVAudioPCMBuffer) throws -> Int
    /// Новый план той же формы; false — форма другая.
    func update(_ plan: MixPlan) -> Bool
    func updateStyle(_ params: StyleParams?)
}

extension MixSession: PreviewSource {}

/// Подложка стиля для живого превью: треск lo-fi по кадру выхода, без конца (стоп — вместе с дорожками).
final class BedSource: PreviewSource {
    private let bed: CrackleBed
    private var frame: Int

    init(params: StyleParams?, startFrame: Int) {
        bed = CrackleBed(params?.crackle)
        frame = startFrame
    }

    func render(into buffer: AVAudioPCMBuffer) throws -> Int {
        let n = Int(buffer.frameCapacity)
        guard n > 0, let data = buffer.floatChannelData, buffer.format.channelCount == 2 else { return 0 }
        data[0].update(repeating: 0, count: n)
        data[1].update(repeating: 0, count: n)
        bed.add(data[0], data[1], count: n, at: frame)
        buffer.frameLength = AVAudioFrameCount(n)
        frame += n
        return n
    }

    func update(_ plan: MixPlan) -> Bool { true }

    func updateStyle(_ params: StyleParams?) { bed.set(params?.crackle) }
}

/// Подаёт сведение дорожки (или подложку) в её плеер со своей очереди: каждый отыгранный буфер заказывает следующий.
/// Правки параметров (`update`) применяются на той же очереди — следующий буфер уже с ними.
final class PreviewFeeder: @unchecked Sendable {
    private let queue = DispatchQueue(label: "plastinka.mashup.preview", qos: .userInitiated)
    private let session: any PreviewSource
    private let player: AVAudioPlayerNode
    private let onEnd: @Sendable () -> Void
    private let onError: @Sendable (String) -> Void
    private var stopped = false
    private var outstanding = 0
    private var ended = false

    init(session: any PreviewSource, player: AVAudioPlayerNode, onEnd: @escaping @Sendable () -> Void,
         onError: @escaping @Sendable (String) -> Void) {
        self.session = session
        self.player = player
        self.onEnd = onEnd
        self.onError = onError
    }

    /// Первые буферы — до `play()`, чтобы старт был без провала.
    func prime(_ count: Int) {
        queue.sync {
            for _ in 0..<count { scheduleNext() }
        }
    }

    /// Новый план той же формы (гейн, фейды, переходы); false — форма другая.
    func update(_ plan: MixPlan) -> Bool {
        queue.sync { session.update(plan) }
    }

    /// Стиль мастера: следующий буфер — уже с ним.
    func updateStyle(_ params: StyleParams?) {
        queue.sync { session.updateStyle(params) }
    }

    func stop() {
        queue.sync { stopped = true }
    }

    /// На очереди.
    private func scheduleNext() {
        guard !stopped, !ended else { return }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: ClipRenderer.format,
                                            frameCapacity: AVAudioFrameCount(MashupConstants.previewBufferFrames))
        else { return }
        do {
            guard try session.render(into: buffer) > 0 else {
                ended = true
                if outstanding == 0 { onEnd() }
                return
            }
        } catch {
            stopped = true
            onError(error.localizedDescription)
            return
        }
        outstanding += 1
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            guard let self else { return }
            self.queue.async {
                self.outstanding -= 1
                if self.stopped { return }
                if self.ended {
                    if self.outstanding == 0 { self.onEnd() }
                } else {
                    self.scheduleNext()
                }
            }
        }
    }
}
