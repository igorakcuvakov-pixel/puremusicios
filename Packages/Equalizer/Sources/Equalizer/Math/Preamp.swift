import CEQ
import Foundation

/// Честный преамп и bypass той же громкости (G5, §4.6).
public enum Preamp {
    /// 20 · 2^(i/48), i = 0…478, плюс 20 000 Hz — 480 точек.
    public static let grid: [Double] = (0..<479).map { 20 * pow(2, Double($0) / 48) } + [20_000]

    /// Номинальные центры 29 третьоктавных полос 25 Hz – 16 kHz.
    public static let bands: [Double] = [25, 31.5, 40, 50, 63, 80, 100, 125, 160, 200, 250, 315, 400, 500, 630, 800,
                                         1000, 1250, 1600, 2000, 2500, 3150, 4000, 5000, 6300, 8000, 10_000, 12_500, 16_000]

    /// Максимальный подъём кривой на сетке плюс центры PK-фильтров.
    public static func maxBoost(_ sections: [Section]) -> Double {
        let points = grid + sections.filter { $0.kind == .peak }.map(\.freqHz)
        return points.map { Section.responseDB(sections, at: $0) }.max() ?? 0
    }

    /// Преамп = −max(0, подъём).
    public static func compute(_ sections: [Section]) -> Double { -max(0, maxBoost(sections)) }

    /// ΔL_eq: K-взвешенный сдвиг громкости кривой на розовом шуме (равная мощность на полосу).
    public static func bypassOffset(_ sections: [Section]) -> Double {
        var weighted = 0.0
        var total = 0.0
        for hz in bands {
            let w = pow(10, eq_kweight_db(hz) / 10)
            weighted += w * pow(10, Section.responseDB(sections, at: hz) / 10)
            total += w
        }
        return 10 * log10(weighted / total)
    }

    /// Усиление bypass («Сравнить»): преамп + ΔL_eq, только ослабление.
    public static func bypassGain(_ sections: [Section]) -> Double {
        min(0, compute(sections) + bypassOffset(sections))
    }
}
