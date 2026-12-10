import CPlayer
import Darwin
import Foundation

/// Кадр измерителя движка (план 11): 1024 сэмпла того, что ушло на выход, моно (L+R)/2. Уровни — dBFS, тишина ≈ −200.
public struct LevelFrame: Sendable, Equatable {
    /// Номер кадра, растёт на 1.
    public let index: UInt64
    public let rmsDB: Float
    public let peakDB: Float
    /// RMS полос: бас — LP2 250 Гц; середина — HP2 250 + LP2 4000; верх — HP2 4000.
    public let bassDB: Float
    public let midDB: Float
    public let trebleDB: Float
    /// Пик огибающей баса 30–150 Гц за кадр, dBFS (HP2 30 + LP4 150, атака 3 мс, спад 160 мс): бочка и бас без голоса,
    /// тарелок и хэтов — под него двигаются «живая обложка» и карточка «Моя волна».
    public let lowDB: Float
    /// Когда кадр доиграл в узле, в секундах часов `CACurrentMediaTime` (host time mach); 0 — неизвестно.
    /// До динамика ещё задержка вывода (`AVAudioSession.outputLatency` + буфер ввода-вывода).
    public let hostSeconds: Double

    init(_ frame: pl_meter_frame) {
        index = frame.index
        rmsDB = frame.rms_db
        peakDB = frame.peak_db
        bassDB = frame.band_db.0
        midDB = frame.band_db.1
        trebleDB = frame.band_db.2
        lowDB = frame.low_db
        hostSeconds = frame.host_time == 0
            ? 0 : Double(frame.host_time) / LevelMeter.ticksPerSecond + Double(frame.host_offset_s)
    }
}

/// Измеритель уровней узла своего движка (план 11, «живая обложка»). Пишет рендер (`pl_render`, без блокировок),
/// читает кто угодно. По умолчанию выключен. Счёт владельцев: каждый слушатель («живая обложка», карточка «Моя волна»)
/// берёт его (`acquire`), пока смотрит, и отпускает (`release`), уходя, — пишет, пока держит хоть один; никто не
/// выключает его за другого, и никто не смотрит — он не стоит ничего.
/// Кадры идут, только пока звук идёт через свой движок (при «Новом движке» — сохранённые треки и потоки YouTube с Opus,
/// план 19): поток на AVQueuePlayer (без Opus, «Новый движок» выключен), буферизация и пауза кадров не дают — читатель
/// видит, что новых нет.
public struct LevelMeter: @unchecked Sendable {
    // Указатель живёт столько же, сколько узел движка (или `Storage` в тестах); все вызовы — атомики C.
    private let raw: OpaquePointer
    private let storage: Storage?

    /// Измеритель узла `pl_state`.
    init(state: OpaquePointer) {
        raw = pl_state_meter(state)!
        storage = nil
    }

    private init(owned: OpaquePointer) {
        raw = owned
        storage = Storage(owned)
    }

    /// Отдельный измеритель для тестов (свой `pl_meter`, освобождается вместе с последней копией).
    static func makeForTests() -> LevelMeter {
        LevelMeter(owned: pl_meter_create()!)
    }

    public var isEnabled: Bool { pl_meter_enabled(raw) }

    /// Сколько слушателей держат измеритель.
    public var owners: Int { Int(pl_meter_owners(raw)) }

    /// Взять: кадры пишутся, пока держит хоть один. На каждый `acquire` — ровно один `release`.
    public func acquire() {
        pl_meter_acquire(raw)
    }

    /// Отпустить; лишний `release` счёт ниже нуля не уводит.
    public func release() {
        pl_meter_release(raw)
    }

    /// Только тесты: включить (один владелец) или выключить (ноль) мимо счёта.
    func setEnabled(_ on: Bool) {
        pl_meter_enable(raw, on)
    }

    /// Сколько кадров записано с создания узла.
    public var count: UInt64 { pl_meter_count(raw) }

    /// Кадры новее index (nil — все, что есть), старые первыми; не больше `PL_METER_RING` (256 ≈ 5,5 с) — дальше кольцо уже перезаписано.
    public func frames(after index: UInt64?) -> [LevelFrame] {
        let count = pl_meter_count(raw)
        guard count > 0 else { return [] }
        let oldest = count > UInt64(PL_METER_RING) ? count - UInt64(PL_METER_RING) : 0
        let first = max(oldest, index.map { $0 &+ 1 } ?? 0)
        guard first < count else { return [] }
        var result: [LevelFrame] = []
        result.reserveCapacity(Int(count - first))
        var frame = pl_meter_frame()
        for i in first..<count where pl_meter_read(raw, i, &frame) {
            result.append(LevelFrame(frame))
        }
        return result
    }

    /// Последний целый кадр; nil — кадров ещё не было.
    public func latest() -> LevelFrame? {
        let count = pl_meter_count(raw)
        var frame = pl_meter_frame()
        guard count > 0, pl_meter_read(raw, count - 1, &frame) else { return nil }
        return LevelFrame(frame)
    }

    /// Для тестов: скормить каналы так, как это делает рендер.
    func feed(_ channels: [[Float]], sampleRate: Double, hostTime: UInt64) {
        let frames = channels.first?.count ?? 0
        let buffers = channels.map { samples in
            let buffer = UnsafeMutablePointer<Float>.allocate(capacity: max(1, samples.count))
            buffer.initialize(from: samples, count: samples.count)
            return buffer
        }
        defer { buffers.forEach { $0.deallocate() } }
        let list: [UnsafeMutablePointer<Float>?] = buffers
        list.withUnsafeBufferPointer { pointers in
            pl_meter_feed(raw, pointers.baseAddress, Int32(pointers.count), Int32(frames), sampleRate, hostTime)
        }
    }

    /// Тики mach в секунду (на iPhone — 24 МГц, на Mac с Apple Silicon — тоже).
    static let ticksPerSecond: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return 1_000_000_000 * Double(info.denom) / Double(info.numer)
    }()

    private final class Storage: @unchecked Sendable {
        let raw: OpaquePointer
        init(_ raw: OpaquePointer) { self.raw = raw }
        deinit { pl_meter_destroy(raw) }
    }
}

extension PlayerEngine {
    /// Измеритель своего движка; nil — движка нет (`SavedTrackPlayback.queuePlayer`).
    public var levelMeter: LevelMeter? {
        local.map { LevelMeter(state: $0.render.raw) }
    }
}
