import Foundation

/// Дуга энергии «Плейлиста дня» (план 22): тихо → пик на 60 % → тихо. Места треков с признаками переназначаются по
/// уровню, места без признаков (потоки, треки без анализа) не меняются. Соседи — порядок плана 12
/// (`HarmonicOrder.arrange`, окно 6) внутри полос по `band` мест дуги: подъём и спуск режутся на полосы отдельно, трек
/// не уходит из своей полосы — дуга остаётся дугой, а внутри полосы сводятся тональность, темп и энергия.
public enum EnergyArc {
    /// Где пик: доля длины.
    public static let peak = 0.6
    /// Сколько мест дуги в полосе, внутри которой решает план 12.
    public static let band = 3
    /// Вес громкости в уровне; остальное — темп.
    public static let loudnessWeight = 0.7
    /// Громкость: −30 дБ → 0, −6 дБ → 1.
    public static let quietDB = -30.0
    public static let loudDB = -6.0
    /// Темп: 70 BPM → 0, 170 BPM → 1.
    public static let slowBPM = 70.0
    public static let fastBPM = 170.0

    /// Уровень 0…1: 0,7 · громкость (среднее вступления и концовки) + 0,3 · темп; энергии нет — только темп.
    public static func level(_ traits: TransitionTraits) -> Double {
        let tempo = clamp((traits.bpm - slowBPM) / (fastBPM - slowBPM))
        let known = [traits.introDB, traits.outroDB].compactMap { $0 }
        guard !known.isEmpty else { return tempo }
        let db = known.reduce(0, +) / Double(known.count)
        return loudnessWeight * clamp((db - quietDB) / (loudDB - quietDB)) + (1 - loudnessWeight) * tempo
    }

    /// Цель места slot из count: x = slot/(count − 1); x ≤ 0,6 → x/0,6, иначе (1 − x)/0,4.
    public static func target(slot: Int, of count: Int) -> Double {
        guard count > 1 else { return 0 }
        let x = Double(slot) / Double(count - 1)
        return x <= peak ? x / peak : (1 - x) / (1 - peak)
    }

    /// Переставить items: тот же набор, та же длина; места без признаков — прежние.
    public static func arrange<Element>(_ items: [Element], traits: (Element) -> TransitionTraits?) -> [Element] {
        let known = items.indices.compactMap { i in traits(items[i]).map { (index: i, traits: $0) } }
        let k = known.count
        guard k > 1 else { return items }
        // i-й по тишине — на i-е место по цели (равные цели — раньшее место; равные уровни — прежний порядок).
        let quietFirst = known.indices.sorted { a, b in
            let (la, lb) = (level(known[a].traits), level(known[b].traits))
            return la != lb ? la < lb : a < b
        }
        let slotsByTarget = (0..<k).sorted { a, b in
            let (ta, tb) = (target(slot: a, of: k), target(slot: b, of: k))
            return ta != tb ? ta < tb : a < b
        }
        var arc = [Int](repeating: 0, count: k)                  // место дуги → индекс в known
        for (rank, slot) in slotsByTarget.enumerated() { arc[slot] = quietFirst[rank] }
        // Подъём (x ≤ пик) и спуск — полосами по band; внутри — план 12 от последнего трека прошлой полосы.
        let rising = (0..<k).filter { Double($0) / Double(k - 1) <= peak }.count
        var ordered: [Int] = []
        var previous: TransitionTraits?
        for half in [0..<rising, rising..<k] {
            for start in stride(from: half.lowerBound, to: half.upperBound, by: band) {
                let chunk = Array(arc[start..<min(start + band, half.upperBound)])
                let chained = HarmonicOrder.arrange(chunk, after: previous, traits: { known[$0].traits })
                ordered += chained
                previous = chained.last.map { known[$0].traits }
            }
        }
        var result = items
        for (slot, entry) in ordered.enumerated() { result[known[slot].index] = items[known[entry].index] }
        return result
    }

    private static func clamp(_ value: Double) -> Double { min(1, max(0, value)) }
}
