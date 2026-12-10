import AVFoundation
import CEQ

public enum EQError: Error, Equatable, CustomStringConvertible {
    case tapCreate(OSStatus)

    public var description: String {
        switch self {
        case .tapCreate(let status): "tap create \(EQFormat.number(Double(status), digits: 0))"
        }
    }
}

/// Авто-громкость блока (EQ_PARAMS_AUTO_GAIN): громкость как без эквалайзера, считает tap по самому треку.
public struct AutoGain: Sendable, Equatable {
    /// Наибольший подъём кривой, дБ (≥ 0) — граница худшего выброса пика.
    public var maxBoostDB: Double
    /// Усиление до замера: оценка громкости кривой на розовом шуме, дБ.
    public var priorDB: Double

    public init(maxBoostDB: Double, priorDB: Double) {
        self.maxBoostDB = maxBoostDB
        self.priorDB = priorDB
    }
}

/// Узел движка сохранённых треков (план 10b): C-обработчик и контекст `eq_stream` на элемент — тот же поток, что
/// внутри tap (громкость трека, авто-громкость с запасом по пику, лента измерителей, каскад, кроссфид, лимитер).
/// Equalizer не знает про Player: приложение собирает из этого `EngineProcessor`.
public struct EQNode: @unchecked Sendable {
    public typealias Process = @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<UnsafeMutablePointer<Float>?>?,
                                               Int32, Int32, Int64, UInt32) -> Void
    /// `eq_node_process`: зовётся в аудиопотоке с контекстом элемента.
    public static let process: Process = eq_node_process

    /// `eq_engine *`: живёт всё время приложения (`EQEngine.raw` не освобождается).
    let engine: OpaquePointer
    let items: NodeItems

    /// Не RT (очередь движка): поток с громкостью трека (≤ 0) и запасом по пику (peakDB — пик файла, nil — неизвестен)
    /// под частоту и каналы элемента. nil — формат не для каскада (больше двух каналов): узел ставит громкость сам.
    public func makeContext(itemID: String, gainDB: Double, peakDB: Double?, sampleRate: Double, channels: Int)
        -> UnsafeMutableRawPointer? {
        guard let stream = eq_stream_create(engine, Float(min(0, gainDB))) else { return nil }
        eq_stream_set_headroom(stream, EQEngine.headroomDB(peakDB: peakDB, gainDB: gainDB))
        let mode = eq_stream_prepare(stream, sampleRate, Int32(channels), true)
        guard mode == EQ_MODE_FULL || mode == EQ_MODE_GAIN_ONLY else {
            eq_stream_destroy(stream)
            items.failed(itemID)
            return nil
        }
        let ctx = UnsafeMutableRawPointer(stream)
        items.made(ctx, itemID)
        return ctx
    }

    /// Не RT: рендер этот контекст уже не видит.
    public func freeContext(_ ctx: UnsafeMutableRawPointer) {
        items.freed(ctx)
        eq_stream_destroy(OpaquePointer(ctx))
    }
}

/// Элементы, у которых в узле движка стоит контекст (или не встал): строка состояния эквалайзера по ним честна так же,
/// как по tap. Пишет очередь движка, читает главный поток.
final class NodeItems: @unchecked Sendable {
    private let lock = NSLock()
    private var live: [UnsafeMutableRawPointer: String] = [:]
    private var failures: Set<String> = []

    func made(_ ctx: UnsafeMutableRawPointer, _ id: String) {
        lock.withLock {
            live[ctx] = id
            failures.remove(id)
        }
    }

    func failed(_ id: String) { _ = lock.withLock { failures.insert(id) } }

    func freed(_ ctx: UnsafeMutableRawPointer) { _ = lock.withLock { live.removeValue(forKey: ctx) } }

    /// У элемента id есть живой контекст узла.
    func isLive(_ id: String) -> Bool { lock.withLock { live.values.contains(id) } }

    /// Контекст для id не встал (формат не для каскада).
    func hasFailed(_ id: String) -> Bool { lock.withLock { failures.contains(id) } }
}

/// Единственный писатель кольца параметров (@MainActor) и фабрика `AVAudioMix` с tap.
@MainActor
public final class EQEngine {
    /// `eq_engine *`: создаётся один раз и не освобождается (tap держат указатель до finalize).
    public let raw: OpaquePointer
    public let meters: EQMeterFeed

    private struct Pending {
        var specs: [eq_section_spec]
        var gainDB: Double
        var transition: eq_transition
        var bypass: Bool
        var auto: AutoGain?
    }

    private var pending: Pending?
    private var lastPublish: ContinuousClock.Instant?
    private var flushTask: Task<Void, Never>?
    private let minInterval = Duration.seconds(1 / EQConstants.maxPublishesPerSecond)
    /// Часы слияния публикаций (шов для тестов, M18).
    private let now: () -> ContinuousClock.Instant

    public init(policy: eq_state_policy = EQConstants.statePolicy, now: @escaping () -> ContinuousClock.Instant = { .now }) {
        self.now = now
        raw = eq_engine_create()
        eq_engine_set_state_policy(raw, policy)
        meters = EQMeterFeed(engine: raw)
    }

    /// Опубликовать блок. Публикации сливаются до ≤ 60 в секунду; если среди слитых был провал, идёт провал.
    /// bypass — эквалайзер не нужен: после провала tap пропускает звук бит-в-бит (без лимитера).
    /// auto — усиление считает tap (gainDB тогда не действует).
    public func publish(_ specs: [eq_section_spec], gainDB: Double, transition: eq_transition, bypass: Bool = false,
                        auto: AutoGain? = nil) {
        precondition(specs.count == Int(EQ_SPEC_COUNT), "нужно \(EQ_SPEC_COUNT) секций")
        let dip = transition == EQ_DIP || pending?.transition == EQ_DIP
        pending = Pending(specs: specs, gainDB: min(0, gainDB), transition: dip ? EQ_DIP : EQ_SMOOTH, bypass: bypass,
                          auto: bypass ? nil : auto)
        let instant = self.now()
        if let last = lastPublish, instant - last < minInterval {
            if flushTask == nil {
                let deadline = last + minInterval
                flushTask = Task { [weak self] in
                    try? await Task.sleep(until: deadline, clock: .continuous)
                    self?.flush()
                }
            }
            return
        }
        flush()
    }

    /// Записать отложенный блок сейчас.
    public func flush() {
        flushTask?.cancel()
        flushTask = nil
        guard let block = pending else { return }
        pending = nil
        lastPublish = self.now()
        let flags: UInt32 = block.bypass ? UInt32(EQ_PARAMS_BYPASS) : 0
        _ = block.specs.withUnsafeBufferPointer { specs in
            if let auto = block.auto {
                eq_publish_auto(raw, specs.baseAddress, Float(auto.maxBoostDB), Float(auto.priorDB), block.transition)
            } else {
                eq_publish(raw, specs.baseAddress, Float(block.gainDB), block.transition, flags)
            }
        }
    }

    public var status: eq_status { eq_engine_status(raw) }

    /// Обработка элемента для движка сохранённых треков (план 10b).
    public var node: EQNode { EQNode(engine: raw, items: nodeItems) }
    /// Элементы с контекстом узла (строка состояния контроллера).
    nonisolated let nodeItems = NodeItems()

    /// Запас по пику после громкости трека до −1 dBFS; пик неизвестен (поток) — NAN.
    public nonisolated static func headroomDB(peakDB: Double?, gainDB: Double) -> Float {
        guard let peakDB, peakDB.isFinite, gainDB.isFinite else { return .nan }
        return Float(-1 - (peakDB + min(0, gainDB)))
    }

    /// Задержка звука цепочкой, секунды: упреждение «Громче» (5 мс, есть и без него — задержка постоянна) и лимитер
    /// истинного пика (упреждение 3 мс + детектор 4×). Звучит в полном режиме; в обходе (выключен, «Без обработки» без
    /// «Громче») задержки нет. Переходы её учитывают сами (провал держит дно, пока линии не сольются).
    public nonisolated static func processingLatency(sampleRate: Double) -> Double {
        sampleRate > 0 ? Double(eq_processing_latency_frames(sampleRate)) / sampleRate : 0
    }

    /// `AVAudioMix` с tap этого движка (PreEffects). gainDB — громкость трека, ≤ 0; peakDB — пик файла (nil — неизвестен).
    public func makeAudioMix(track: AVAssetTrack, gainDB: Double, peakDB: Double? = nil) throws -> AVAudioMix {
        var ref: Unmanaged<MTAudioProcessingTap>?
        let status = eq_tap_create(raw, Float(min(0, gainDB)), Self.headroomDB(peakDB: peakDB, gainDB: gainDB), &ref)
        guard status == noErr, let ref else { throw EQError.tapCreate(status) }
        let parameters = AVMutableAudioMixInputParameters(track: track)
        parameters.audioTapProcessor = ref.takeRetainedValue()      // ровно один раз (§3.8)
        let mix = AVMutableAudioMix()
        mix.inputParameters = [parameters]
        return mix
    }

    /// Кроссфид: доля 0…1, к ней аудиопоток идёт рампой 20 мс (план 10b). Работает и в обходе — там без лимитера.
    public func setCrossfeed(_ amount: Float) { eq_set_crossfeed(raw, amount) }
    public var crossfeedAmount: Float { eq_crossfeed(raw) }

    /// «Громче» (план 25): цель подъёма 0…+8 дБ, к ней аудиопоток идёт рампой 16 дБ/с; 0 — стадии нет. Звучит только
    /// не в обходе (обход снимает контроллер).
    public func setLouder(_ targetDB: Float) { eq_set_louder(raw, targetDB) }
    public var louderTargetDB: Float { eq_louder(raw) }
}
