import Foundation

/// Бас живого звука (бочка и бас, ≈ 30–150 Гц) → движение 0…1 (`level`) и толчок удара 0…1 (`kick`). Под него ходят
/// «живая обложка» и карточка «Моя волна»; общая громкость движение не задаёт: громкий голос или тарелки без баса —
/// спокойно.
/// Вход — кадры измерителя: `LiveLevels.lowDB` — пик огибающей баса за кадр (полоса HP2 30 + LP4 150 Гц, атака 3 мс
/// и спад 160 мс — уже в C), `rmsDB` — весь звук (только как пол нормировки).
/// - Нормировка у каждого трека своя: потолок — недавний пик баса, спадает 1 dB/с, не ниже −40 dBFS и не ниже
///   громкости всего звука − 6 dB. Тихий и громкий мастер двигаются одинаково; утечку полосы под громким голосом
///   потолок до полного размаха не раздувает.
/// - Движение — огибающая в долях потолка (линейно по амплитуде), всё, что на 20 dB ниже потолка, — ноль; между кадрами
///   — тот же спад 160 мс по часам экрана, без ступенек.
/// - Удар — рост баса за кадр-два над скользящим порогом (не меньше 6 dB; рост на 12 dB — удар всегда) у сильного баса
///   (не ниже −10 dB потолка); рост меряется от пола «потолок − 30 dB»; два удара ближе 0,12 с — один. Толчок `kick` — только от ударов с правом на вспышку (не чаще 3 в секунду),
///   спадает за 0,15 с.
public struct BassFollower: Sendable {
    /// Спад огибающей между кадрами, с (как у C-огибающей).
    public static let release = 0.16
    /// Спад потолка нормировки, dB/с.
    public static let ceilingFall: Float = 1
    public static let lowestCeiling: Float = -40
    /// Потолок не ниже громкости всего звука на столько dB.
    public static let loudnessMargin: Float = 6
    /// Громкость всего звука (пол потолка): растёт за 0,05 с — вступивший голос сразу держит пол, спадает за 1,5 с.
    public static let loudnessRise = 0.05
    public static let loudnessFall = 1.5
    /// Ниже потолка на 20 dB — ноль.
    public static let floor = 0.1
    public static let kickDecay = 0.15
    public static let minimumRise: Float = 6
    /// Рост на столько — удар при любой истории (порог после всплеска из тишины не задирается выше).
    public static let certainRise: Float = 12
    /// Рост меряется не ниже потолка − 30 dB: тишина и утечка полосы — один «пол», а не −100 dB.
    public static let riseSpan: Float = 30
    /// Удар — только у баса не ниже потолка − 10 dB.
    public static let kickGate: Float = -10
    public static let refractory = 0.12
    /// Пропуск кадров дольше — другой источник, пауза или перемотка: история ударов с нуля.
    public static let gap = 0.5

    /// Движение 0…1.
    public private(set) var level = 0.0
    /// Толчок удара 0…1.
    public private(set) var kick = 0.0
    /// Потолок нормировки, dBFS.
    public private(set) var ceiling = BassFollower.lowestCeiling

    private var envelope = 0.0
    private var loudness: Double?
    private var lastNow: Double?
    private var lastTime: Double?
    private var previous: (Float, Float)?
    private var riseMean: Float = 0
    private var riseDeviation: Float = 0
    private var lastKick: Double?
    private var limiter = FlashLimiter()

    public init() {}

    /// Шаг экрана: now — часы экрана; frames — кадры, прозвучавшие с прошлого шага, старые первыми. Удары этого шага.
    public mutating func feed(_ frames: [LiveLevels], now: Double) -> [Accent] {
        let dt = lastNow.map { min(max(now - $0, 0), 0.1) } ?? 0
        lastNow = now
        envelope *= exp(-dt / Self.release)
        kick *= exp(-dt / Self.kickDecay)
        var accents: [Accent] = []
        let newest = frames.last?.time
        for frame in frames {
            if let accent = hear(frame) { accents.append(accent) }
            // Кадры шага старше последнего на свой возраст: их огибающая уже спала.
            let age = max(0, (newest ?? frame.time) - frame.time)
            envelope = max(envelope, Self.amplitude(frame.lowDB) * exp(-age / Self.release))
        }
        level = normalized(envelope)
        return accents
    }

    /// Огибающая в долях потолка: ниже `floor` — ноль, потолок — 1.
    private func normalized(_ amplitude: Double) -> Double {
        let share = amplitude / Self.amplitude(ceiling)
        return min(max((share - Self.floor) / (1 - Self.floor), 0), 1)
    }

    private mutating func hear(_ frame: LiveLevels) -> Accent? {
        var dt = 0.0
        if let last = lastTime {
            if frame.time < last || frame.time - last > Self.gap {
                previous = nil
                riseMean = 0
                riseDeviation = 0
                lastKick = nil
            } else {
                dt = frame.time - last
            }
        }
        lastTime = frame.time
        let power = pow(10, Double(frame.rmsDB) / 10)
        if let loud = loudness {
            let tau = power > loud ? Self.loudnessRise : Self.loudnessFall
            loudness = loud + (power - loud) * (1 - exp(-dt / tau))
        } else {
            loudness = power
        }
        let loudDB = Float(10 * log10((loudness ?? 0) + 1e-20))
        ceiling = max(ceiling - Self.ceilingFall * Float(dt), Self.lowestCeiling, loudDB - Self.loudnessMargin,
                      frame.lowDB)

        defer { previous = (previous?.1 ?? frame.lowDB, frame.lowDB) }
        guard let (older, last) = previous else { return nil }
        let floor = ceiling - Self.riseSpan
        let rise = max(0, max(frame.lowDB, floor) - max(min(older, last), floor))
        let threshold = min(Self.certainRise, max(Self.minimumRise, riseMean + 3 * riseDeviation))
        riseMean += 0.1 * (rise - riseMean)
        riseDeviation += 0.1 * (abs(rise - riseMean) - riseDeviation)
        guard rise > threshold, frame.lowDB > ceiling + Self.kickGate else { return nil }
        if let lastKick, frame.time - lastKick < Self.refractory { return nil }
        lastKick = frame.time
        let share = Self.amplitude(frame.lowDB) / Self.amplitude(ceiling)
        let strength = Float(min(1, (0.4 + Double(rise) / 20) * (0.6 + 0.4 * share)))
        let flashes = limiter.allow(at: frame.time)
        if flashes { kick = max(kick, Double(strength)) }
        return Accent(time: frame.time, strength: strength, isDownbeat: false, flashes: flashes)
    }

    static func amplitude(_ dB: Float) -> Double {
        pow(10, Double(dB) / 20)
    }
}
