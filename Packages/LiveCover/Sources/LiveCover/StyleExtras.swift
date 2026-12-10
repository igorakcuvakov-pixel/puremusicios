import Foundation
import Settings

/// «Авто»: спокойная музыка — «Дыхание», плотный ритм — «Бит». Плотность — сколько заметных ударов (сила ≥ 0,45)
/// в секунду за последние 6 с: живые всплески, а без живого звука — доли сетки. Решение держится не меньше 4 с,
/// переход между стилями — 1,5 с. Сила долей анализа — относительно самой сильной доли трека, поэтому порог по
/// силе отсеивает тихие доли баллады, но не бочку танцевального трека.
public struct AutoStyle: Sendable {
    public static let window = 6.0
    public static let hold = 4.0
    public static let fade = 1.5
    public static let minimumStrength: Float = 0.45
    /// Ударов в секунду: от — «Бит», ниже `calmBelow` — назад к «Дыханию».
    public static let denseFrom = 1.2
    public static let calmBelow = 0.7

    /// 0 — «Дыхание», 1 — «Бит», между — переход.
    public private(set) var mix = 0.0
    public private(set) var wantsBeat = false
    private var hits: [Double] = []
    private var decidedAt: Double?

    public init() {}

    public mutating func feed(now: Double, dt: Double, accents: [Accent]) {
        for accent in accents where accent.strength >= Self.minimumStrength { hits.append(now) }
        hits.removeAll { now - $0 > Self.window }
        let density = Double(hits.count) / Self.window
        if decidedAt.map({ now - $0 >= Self.hold }) ?? true {
            if !wantsBeat, density >= Self.denseFrom {
                wantsBeat = true
                decidedAt = now
            } else if wantsBeat, density < Self.calmBelow {
                wantsBeat = false
                decidedAt = now
            }
        }
        let step = max(dt, 0) / Self.fade
        mix = wantsBeat ? min(1, mix + step) : max(0, mix - step)
    }
}

/// Отдача Taptic Engine на долях: самая сильная доля кадра, не чаще 4 раз в секунду, без вставленных «×2» долей
/// (сила 0,3). Возвращает силу удара 0…1 или nil.
public struct HapticGate: Sendable {
    public static let minInterval = 0.25
    public static let minimumStrength: Float = 0.35
    private var lastAt: Double?

    public init() {}

    public mutating func pulse(for accents: [Accent], at now: Double, mode: LiveCoverSettings.Haptics) -> Double? {
        guard mode != .off,
              let accent = accents.filter({ $0.strength >= Self.minimumStrength }).max(by: { $0.strength < $1.strength })
        else { return nil }
        if let lastAt, now >= lastAt, now - lastAt < Self.minInterval { return nil }
        lastAt = now
        let strength = Double(accent.strength) + (accent.isDownbeat ? 0.1 : 0)
        let value = switch mode {
        case .off: 0.0
        case .light: 0.3 + 0.4 * strength
        case .strong: 0.6 + 0.4 * strength
        }
        return min(value, 1)
    }
}

/// «Винил»: диск крутится 33⅓ оборота в минуту ровно по позиции воспроизведения. Позиция плеера приходит тиками —
/// диск идёт своим ходом и мягко подтягивается к ней (без рывков в такт тикам); скачок больше `seekJump` — это
/// перемотка: диск сразу встаёт на новое место, а скретч-качание стартует с прежнего угла. Перерыв в кадрах больше
/// `maxFrameGap` (пауза, экран скрыт) — диск встаёт на позицию без скретча: он стоял вместе с музыкой.
public struct VinylDisc: Sendable {
    public static let degreesPerSecond = 200.0
    public static let seekJump = 0.4
    public static let scratchLife = 0.6
    public static let maxFrameGap = 0.1
    /// Позиция диска, с трека.
    public private(set) var position: Double?
    /// Последний показанный угол, 0..<360 (без тряски) — на паузе обложка стоит под ним.
    public private(set) var angle: Double?
    private var scratch: (at: Double, offset: Double)?
    private var lastNow: Double?

    public init() {}

    /// Кадр экрана: playhead — звучащая секунда трека, now — часы экрана (с). Возвращает угол, градусы.
    public mutating func turn(playhead: Double, now: Double) -> Double {
        let gap = lastNow.map { now - $0 }
        lastNow = now
        if var position {
            let resumed = gap.map { $0 < 0 || $0 > Self.maxFrameGap } ?? true
            let dt = resumed ? 0 : gap ?? 0
            position += dt
            let error = playhead - position
            if abs(error) > Self.seekJump {
                let target = Self.wrapped(playhead * Self.degreesPerSecond)
                var offset = Self.halfTurn((angle ?? target) - target)
                if abs(offset) < 20 { offset = error > 0 ? -25 : 25 }
                scratch = (now, offset)
                position = playhead
            } else if resumed {
                position = playhead
            } else if dt > 0 {
                position += error * (1 - exp(-dt / 0.3))
            }
            self.position = position
        } else {
            position = playhead
        }
        var shown = Self.wrapped((position ?? playhead) * Self.degreesPerSecond)
        if let scratch {
            let age = now - scratch.at
            if age >= 0, age < Self.scratchLife {
                shown += scratch.offset * exp(-age / 0.15) * cos(2 * .pi * 3 * age)
            } else {
                self.scratch = nil
            }
        }
        shown = Self.wrapped(shown)
        angle = shown
        return shown
    }

    static func wrapped(_ degrees: Double) -> Double {
        let value = degrees.truncatingRemainder(dividingBy: 360)
        return value < 0 ? value + 360 : value
    }

    /// −180…180.
    static func halfTurn(_ degrees: Double) -> Double {
        let value = wrapped(degrees)
        return value > 180 ? value - 360 : value
    }
}
