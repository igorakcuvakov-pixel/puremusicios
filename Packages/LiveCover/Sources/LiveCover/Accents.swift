import Foundation

/// Удар, под который двигается обложка: доля сетки или удар баса живого звука (`BassFollower`).
public struct Accent: Sendable, Equatable {
    /// Секунда трека (сетка) или часов источника (живой звук).
    public var time: Double
    /// 0…1.
    public var strength: Float
    /// Первая доля такта (только у сетки).
    public var isDownbeat: Bool
    /// Можно вспыхнуть (резкая смена яркости ореола): не чаще 3 раз в секунду — WCAG 2.3.1.
    public var flashes: Bool

    public init(time: Double, strength: Float, isDownbeat: Bool, flashes: Bool) {
        self.time = time
        self.strength = strength
        self.isDownbeat = isDownbeat
        self.flashes = flashes
    }

    /// Достоин тряски: сильная доля сетки или очень сильный всплеск.
    public var isStrong: Bool { isDownbeat || strength >= 0.8 }
}

/// Вспышки не чаще трёх в секунду (WCAG 2.3.1): между двумя — не меньше 0,34 с.
public struct FlashLimiter: Sendable {
    public static let minInterval = 0.34
    private var last: Double?

    public init() {}

    public mutating func allow(at t: Double) -> Bool {
        if let last, t >= last, t - last < Self.minInterval { return false }
        last = t
        return true
    }
}

/// Доли сетки по ходу трека: каждый вызов отдаёт доли в окне (прошлое t, t]. Первый вызов, перемотка назад и скачок
/// вперёд дальше `maxStep` только запоминают место — без залпа пропущенных долей.
public struct AccentScheduler: Sendable {
    public let timeline: BeatTimeline
    /// Больше — это перемотка или пропуск кадров, а не ход.
    public static let maxStep = 0.5
    private var position: Double?
    private var next = 0
    private var limiter = FlashLimiter()

    public init(timeline: BeatTimeline) {
        self.timeline = timeline
    }

    public mutating func advance(to t: Double) -> [Accent] {
        defer { position = t }
        let beats = timeline.beats
        guard let previous = position, t >= previous, t - previous <= Self.maxStep else {
            next = Self.firstIndex(in: beats, after: t)
            return []
        }
        var accents: [Accent] = []
        while next < beats.count, beats[next] <= t {
            let time = beats[next]
            if time > previous {
                accents.append(Accent(time: time, strength: timeline.strength[next],
                                      isDownbeat: timeline.isDownbeat[next], flashes: limiter.allow(at: time)))
            }
            next += 1
        }
        return accents
    }

    static func firstIndex(in sorted: [Double], after t: Double) -> Int {
        var lo = 0, hi = sorted.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if sorted[mid] <= t { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }
}

/// dB → 0…1 с автоподстройкой: верх — недавний максимум (спадает 2 dB/с, не ниже −50), шкала — 24 dB под ним.
/// Тихий трек двигает так же, как громкий. Атака быстрая, спад медленный. Середина и верх «Спектра»; бас и всё
/// движение — `BassFollower`.
public struct LevelFollower: Sendable {
    public static let range: Float = 24
    public static let lowestCeiling: Float = -50
    public var attack: Double
    public var release: Double
    private var ceiling: Float = -20
    private var value = 0.0
    private var lastTime: Double?

    public init(attack: Double = 0.03, release: Double = 0.25) {
        self.attack = attack
        self.release = release
    }

    public mutating func feed(dB: Float, at t: Double) -> Double {
        let dt = lastTime.map { min(max(t - $0, 0), 0.1) } ?? 0
        lastTime = t
        ceiling = max(dB, max(ceiling - 2 * Float(dt), Self.lowestCeiling))
        let target = Double(min(max((dB - (ceiling - Self.range)) / Self.range, 0), 1))
        let tau = target > value ? attack : release
        if dt > 0 { value += (target - value) * (1 - exp(-dt / tau)) }
        return value
    }
}
