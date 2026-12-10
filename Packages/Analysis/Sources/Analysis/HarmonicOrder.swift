import Foundation

/// Что порядку переходов нужно от трека (план 12): темп и размер сетки, тональность (nil — неуверенная), энергия
/// вступления и концовки (dBFS после громкости трека; nil — энергии нет). Считается из анализа один раз.
public struct TransitionTraits: Equatable, Sendable {
    /// Вступление — первые 20 с; концовка — за 30…10 с до конца.
    public static let introSeconds = 20.0
    public static let outroLeadSeconds = 30.0
    public static let outroTailSeconds = 10.0

    public var bpm: Double
    public var meter: Int
    public var key: MusicalKey?
    public var introDB: Double?
    public var outroDB: Double?

    public init(bpm: Double, meter: Int, key: MusicalKey?, introDB: Double?, outroDB: Double?) {
        self.bpm = bpm
        self.meter = meter
        self.key = key
        self.introDB = introDB
        self.outroDB = outroDB
    }

    /// Из анализа и громкости трека (только ослабление). nil — сетки нет или темп неуверенный: такой трек порядок
    /// не двигает.
    public init?(_ analysis: TrackAnalysis, gainDB: Double) {
        guard !analysis.tempoIsUncertain, let grid = analysis.grid else { return nil }
        let gain = min(0, gainDB)
        let d = analysis.durationSeconds
        let outroStart = max(0, d - Self.outroLeadSeconds)
        let outroEnd = min(d, max(outroStart + 1, d - Self.outroTailSeconds))
        let hasEnergy = analysis.energyFrameCount > 0
        self.init(bpm: grid.bpm, meter: grid.meter, key: analysis.keyIsUncertain ? nil : analysis.key,
                  introDB: hasEnergy ? analysis.meanEnergyDB(from: 0, to: min(d, Self.introSeconds)) + gain : nil,
                  outroDB: hasEnergy ? analysis.meanEnergyDB(from: outroStart, to: outroEnd) + gain : nil)
    }
}

/// Порядок переходов (план 12): перемешанное и пачки радио переставляются в окне так, чтобы соседи сводились —
/// тональность по Камелоту, темп, энергия. Счёт пары = 0,5·K + 0,3·T + 0,2·E; жадно, на каждое место — лучший из
/// `window` ближайших по прежнему порядку; при равенстве — раньший. Элементы без признаков (потоки, треки без
/// анализа) стоят на своих местах, и после них счёт начинается с чистого листа.
public enum HarmonicOrder {
    public static let defaultWindow = 6
    public static let keyWeight = 0.5
    public static let tempoWeight = 0.3
    public static let energyWeight = 0.2
    /// Счёт темпа падает до нуля к 6 % — пределу подгонки.
    public static let tempoSpan = 0.06
    /// Разница концовки и вступления, при которой счёт энергии — ноль, дБ.
    public static let energySpanDB = 12.0
    /// Неизвестное — середина: не тянет ни вверх, ни вниз.
    public static let unknown = 0.5

    /// Тональность по Камелоту: та же 1; ±1 той же буквы 0,9; тот же номер другой буквы 0,8; ±1 другой буквы 0,5;
    /// ±2 той же буквы 0,4; иначе 0. Неизвестна — 0,5.
    public static func keyScore(_ from: MusicalKey?, _ to: MusicalKey?) -> Double {
        guard let a = from?.camelot, let b = to?.camelot else { return unknown }
        let d = ((b.number - a.number) % 12 + 12) % 12
        let step = min(d, 12 - d)
        if a.minor == b.minor {
            switch step {
            case 0: return 1
            case 1: return 0.9
            case 2: return 0.4
            default: return 0
            }
        }
        switch step {
        case 0: return 0.8
        case 1: return 0.5
        default: return 0
        }
    }

    /// Темп: T = max(0, 1 − |ρ − 1| / 0,06), ρ — отношение темпов в лучшей октаве. Размер другой — 0.
    public static func tempoScore(_ from: TransitionTraits, _ to: TransitionTraits) -> Double {
        guard from.meter == to.meter else { return 0 }
        let m = TransitionPlanner.octave(outgoingBPM: from.bpm, incomingBPM: to.bpm)
        let rho = to.bpm / (m * from.bpm)
        return max(0, 1 - abs(rho - 1) / tempoSpan)
    }

    /// Энергия: E = max(0, 1 − |вступление − концовка| / 12 дБ). Неизвестна — 0,5.
    public static func energyScore(outro: Double?, intro: Double?) -> Double {
        guard let outro, let intro else { return unknown }
        return max(0, 1 - abs(intro - outro) / energySpanDB)
    }

    /// Счёт перехода from → to. Предыдущего нет (начало, после потока) — 0,5 у всех: остаётся прежний порядок.
    public static func score(from: TransitionTraits?, to: TransitionTraits) -> Double {
        guard let from else { return unknown }
        return keyWeight * keyScore(from.key, to.key) + tempoWeight * tempoScore(from, to)
            + energyWeight * energyScore(outro: from.outroDB, intro: to.introDB)
    }

    /// Переставить items после previous: места элементов без признаков не меняются, остальные — жадная цепочка в
    /// окне window. Тот же набор элементов, та же длина.
    public static func arrange<Element>(_ items: [Element], after previous: TransitionTraits?,
                                        window: Int = defaultWindow,
                                        traits: (Element) -> TransitionTraits?) -> [Element] {
        let known = items.map(traits)
        var pool = items.indices.filter { known[$0] != nil }
        var result = items
        var last = previous
        for position in items.indices {
            guard known[position] != nil else {
                last = nil
                continue
            }
            var best = pool[0]
            var bestScore = -Double.infinity
            for candidate in pool.prefix(max(1, window)) {
                let s = score(from: last, to: known[candidate]!)
                if s > bestScore {
                    best = candidate
                    bestScore = s
                }
            }
            result[position] = items[best]
            pool.removeAll { $0 == best }
            last = known[best]
        }
        return result
    }
}
