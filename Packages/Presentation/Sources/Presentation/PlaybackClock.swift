import Foundation

/// Секунда между тиками плеера (план 13, решение 5): `PlayerEngine.elapsedSeconds` обновляется раз в 0,5 с,
/// а подсветке строки нужно точнее. Пока играет — последняя секунда плюс прошедшее время, но не дальше `maxDrift`
/// (тик опоздал — не убегаем вперёд); на паузе — ровно последняя секунда.
public struct PlaybackClock: Equatable, Sendable {
    /// Больше полутора тиков без новостей — ждём плеер, а не угадываем.
    public static let maxDrift: Double = 0.75

    private var lastSeconds: Double = 0
    private var lastDate: Date = .distantPast
    private var playing = false

    public init() {}

    /// Новость от плеера: секунда, играет ли, когда узнали (и после перемотки — сразу её цель).
    public mutating func tick(_ seconds: Double, isPlaying: Bool, at date: Date) {
        lastSeconds = seconds
        playing = isPlaying
        lastDate = date
    }

    public func seconds(at date: Date) -> Double {
        guard playing else { return lastSeconds }
        return lastSeconds + min(max(0, date.timeIntervalSince(lastDate)), Self.maxDrift)
    }
}
