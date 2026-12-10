import CEQ
import Synchronization

/// Кадр ленты измерителей (§3.10 спеки): после громкости трека, до эквалайзера, моно (L+R)/2, каждые 1024 кадра.
public struct MeterFrame: Sendable, Equatable {
    /// Время элемента в секундах по timeRange буфера (узел движка и tap опережают вывод на задержку буфера вывода;
    /// у tap — S10.3); −1 — неизвестно.
    public let itemTime: Double
    public let rmsDB: Float
    public let peakDB: Float
    /// RMS полос, dBFS: бас — LP2 250 Hz; середина — HP2 250 + LP2 4000; верх — HP2 4000.
    public let bassDB: Float
    public let midDB: Float
    public let trebleDB: Float
    /// Пик огибающей баса 30–150 Гц за кадр, dBFS (HP2 30 + LP4 150, атака 3 мс, спад 160 мс; после перерыва ленты
    /// или перемотки — с нуля): бочка и бас без голоса, тарелок и хэтов.
    public let lowDB: Float
    /// Номер tap (элемента очереди), который посчитал кадр.
    public let itemSerial: UInt32

    init(_ frame: eq_meter_frame) {
        itemTime = frame.item_time_s
        rmsDB = frame.rms_db
        peakDB = frame.peak_db
        bassDB = frame.band_db.0
        midDB = frame.band_db.1
        trebleDB = frame.band_db.2
        lowDB = frame.low_db
        itemSerial = frame.item_serial
    }
}

/// Шов для плана 11 («живая обложка»). Чтение без блокировок из любого потока; по умолчанию лента выключена.
/// Счёт владельцев: каждый слушатель («живая обложка», карточка «Моя волна») берёт ленту (`acquire`), пока смотрит,
/// и отпускает (`release`), уходя, — лента идёт, пока держит хоть один; никто не выключает её за другого. Одна лента
/// на движок (`EQEngine.meters`): счёт — здесь, не в C.
public final class EQMeterFeed: @unchecked Sendable {
    // Движок не освобождается, а все вызовы ниже — атомарные чтения и записи C-ядра.
    private let engine: OpaquePointer
    private let count = Mutex(0)

    public init(engine: OpaquePointer) {
        self.engine = engine
    }

    public var isEnabled: Bool { eq_meters_enabled(engine) }

    /// Сколько слушателей держат ленту.
    public var owners: Int { count.withLock { $0 } }

    /// Взять: лента идёт, пока держит хоть один. На каждый `acquire` — ровно один `release`.
    public func acquire() {
        count.withLock { owners in
            owners += 1
            if owners == 1 { eq_meters_enable(engine, true) }
        }
    }

    /// Отпустить; лишний `release` счёт ниже нуля не уводит.
    public func release() {
        count.withLock { owners in
            guard owners > 0 else { return }
            owners -= 1
            if owners == 0 { eq_meters_enable(engine, false) }
        }
    }

    /// Последний целый кадр; nil — кадров ещё не было.
    public func latest() -> MeterFrame? {
        var frame = eq_meter_frame()
        return eq_meters_latest(engine, &frame) ? MeterFrame(frame) : nil
    }

    /// До max последних кадров (не больше 64), новые первыми.
    public func recent(max: Int = 64) -> [MeterFrame] {
        var frames = [eq_meter_frame](repeating: eq_meter_frame(), count: Swift.max(0, Swift.min(max, Int(EQ_METER_RING))))
        let count = frames.withUnsafeMutableBufferPointer { Int(eq_meters_recent(engine, $0.baseAddress, Int32($0.count))) }
        return frames.prefix(count).map(MeterFrame.init)
    }

    /// Кадр, чьё время ближе всего к t (например, `player.currentTime`).
    public func frame(nearItemTime t: Double) -> MeterFrame? {
        recent().filter { $0.itemTime >= 0 }.min { abs($0.itemTime - t) < abs($1.itemTime - t) }
    }
}
