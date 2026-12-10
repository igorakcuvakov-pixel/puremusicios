import Foundation

/// График (G10): слои на логарифмической оси.
public enum Curve {
    /// 20 · 2^(i/12), i = 0…119, плюс 20 000 Hz — 121 точка.
    public static let frequencies: [Double] = (0..<120).map { 20 * pow(2, Double($0) / 12) } + [20_000]

    public struct Point: Sendable, Equatable, Identifiable {
        public let hz: Double
        public let correction: Double
        public let taste: Double
        /// Ручные полосы (0, если не трогали).
        public let manual: Double
        public let total: Double
        public var id: Double { hz }
    }

    /// «Коррекция», «Вкус», «Ручная» и «Итог» (итог включает тонкомпенсацию).
    public static func layers(correction: [Section], taste: [Section], loudness: [Section],
                              manual: [Section] = []) -> [Point] {
        frequencies.map { hz in
            let c = Section.responseDB(correction, at: hz)
            let t = Section.responseDB(taste, at: hz)
            let l = Section.responseDB(loudness, at: hz)
            let m = Section.responseDB(manual, at: hz)
            return Point(hz: hz, correction: c, taste: t, manual: m, total: c + t + l + m)
        }
    }
}
