import Foundation

/// Переход между соседними треками (план 12) — что решил планировщик. Секунды — по файлам, как позиция движка.
public struct TransitionPlan: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// Сильные доли совпадают: хвост уходящего со скоростью `outgoingRate` ложится на такты входящего.
        case beatMatched
        /// Темп не свести в пределах подгонки или размер другой: равномощный кроссфейд от сильной доли, без растяжения.
        case plainCrossfade
    }

    public var kind: Kind
    /// Сильная доля уходящего, с которой начинается наложение, с.
    public var exitSeconds: Double
    /// Её номер в `grid.downbeats` уходящего.
    public var exitBar: Int
    /// Первая сильная доля входящего, с: с неё он звучит.
    public var entrySeconds: Double
    /// Номер такта входа в `grid.downbeats` входящего (0 — первая сильная доля).
    public var entryBar: Int
    /// Тактов входящего в наложении (8, 4 или 2); у простого кроссфейда — 0.
    public var fadeBars: Int
    /// Длина наложения, с (по входящему).
    public var overlapSeconds: Double
    /// Скорость хвоста уходящего: секунд его звука за секунду наложения (1 — без растяжения).
    public var outgoingRate: Double

    /// Подгонка темпа хвоста, % (+3,23 — хвост ускорен на 3,23 %).
    public var nudgePercent: Double { (outgoingRate - 1) * 100 }
}

/// Планировщик перехода (план 12): чистая функция двух анализов, без звука и базы. Ворота — у обоих сетка с уверенным
/// темпом и сильной долей; иначе nil, и движок играет обычный стык без паузы.
public enum TransitionPlanner {
    /// Подгонка темпа хвоста уходящего — не больше ±6 %.
    public static let defaultNudgeCap = 0.06
    /// |ρ − 1| не больше 0,1 % — хвост без растяжения (дрейф ≤ 15 мс за 15 с).
    public static let unstretchedTolerance = 0.001
    /// Тактов входящего в наложении: первый вариант, для которого нашёлся уход и наложение ≤ 20 с.
    public static let fadeBarOptions = [8, 4, 2]
    public static let maxFadeSeconds = 20.0
    /// Первая сильная доля входящего не позже: дальше — вступление без сетки, сводить не с чем.
    public static let maxEntrySeconds = 4.0
    /// Уход — среди последних 32 тактов уходящего…
    public static let outroWindowBars = 32
    /// …и не раньше чем за 60 с до его конца.
    public static let maxExitLeadSeconds = 60.0
    /// Фраза — 8 тактов от начала своей секции.
    public static let phraseBars = 8
    /// Наложение на тишине не делается: средняя энергия уходящего на нём не ниже.
    public static let minOverlapEnergyDB = -35.0
    /// Средняя активность вокала (0…255) вокруг доли выше — там поют.
    public static let vocalThreshold = 128
    /// Честный кроссфейд, когда темп не свести.
    public static let plainFadeSeconds = 2.0

    /// Переход от outgoing к incoming. nudgeCap — предел подгонки темпа (0,06 — ±6 %; 0 — сводить только треки с
    /// темпом в пределах 0,1 %). nil — нет сетки, она неуверенная, вступление входящего длиннее 4 с или у концовки
    /// уходящего нет громкой сильной доли: обычный стык.
    public static func plan(from outgoing: TrackAnalysis, to incoming: TrackAnalysis,
                            nudgeCap: Double = defaultNudgeCap) -> TransitionPlan? {
        guard let a = usableGrid(outgoing), let b = usableGrid(incoming) else { return nil }
        let outDown = a.downbeats
        let inDown = b.downbeats
        let entry = inDown[0]
        guard entry <= maxEntrySeconds else { return nil }
        let cap = max(nudgeCap, unstretchedTolerance)
        if a.meter == b.meter {
            let m = octave(outgoingBPM: a.bpm, incomingBPM: b.bpm)
            for fadeBars in fadeBarOptions where fadeBars < inDown.count {
                let overlap = inDown[fadeBars] - entry
                guard overlap > 0, overlap <= maxFadeSeconds, let bars = outgoingBars(fadeBars, octave: m),
                      let exit = chooseExit(outgoing, downbeats: outDown, bars: bars) else { continue }
                // Длины — по сетке, не по BPM: ρ = такты уходящего / такты входящего, в секундах.
                let rate = (outDown[exit + bars] - outDown[exit]) / overlap
                guard abs(rate - 1) <= cap else { break }       // короче наложение темп не сблизит
                return TransitionPlan(kind: .beatMatched, exitSeconds: outDown[exit], exitBar: exit,
                                      entrySeconds: entry, entryBar: 0, fadeBars: fadeBars, overlapSeconds: overlap,
                                      outgoingRate: abs(rate - 1) <= unstretchedTolerance ? 1 : rate)
            }
        }
        let barSeconds = Double(a.meter) * 60 / a.bpm
        let bars = max(1, Int((plainFadeSeconds / barSeconds).rounded(.up)))
        guard let exit = chooseExit(outgoing, downbeats: outDown, bars: bars) else { return nil }
        return TransitionPlan(kind: .plainCrossfade, exitSeconds: outDown[exit], exitBar: exit, entrySeconds: entry,
                              entryBar: 0, fadeBars: 0, overlapSeconds: plainFadeSeconds, outgoingRate: 1)
    }

    /// Во сколько раз темп входящего ближе всего к темпу уходящего: 1, 2 (вдвое быстрее) или ½. При равенстве — 1.
    public static func octave(outgoingBPM: Double, incomingBPM: Double) -> Double {
        var best = 1.0
        var bestError = abs(log(incomingBPM / outgoingBPM))
        for m in [2.0, 0.5] {
            let error = abs(log(incomingBPM / (m * outgoingBPM)))
            if error < bestError {
                best = m
                bestError = error
            }
        }
        return best
    }

    /// Тактов уходящего на fadeBars тактов входящего: m = 2 — вдвое меньше (только чётные), m = ½ — вдвое больше.
    static func outgoingBars(_ fadeBars: Int, octave m: Double) -> Int? {
        if m == 2 { return fadeBars % 2 == 0 ? fadeBars / 2 : nil }
        if m == 0.5 { return fadeBars * 2 }
        return fadeBars
    }

    /// Сетка, на которую можно опереться: темп и сильная доля уверенные, сильных долей не меньше двух.
    static func usableGrid(_ analysis: TrackAnalysis) -> BeatGrid? {
        guard !analysis.tempoIsUncertain, !analysis.downbeatIsUncertain, let grid = analysis.grid, grid.bpm > 0,
              grid.downbeats.count >= 2 else { return nil }
        return grid
    }

    /// Такт ухода. Окно: такт ≥ последний − 32 и доля ≥ длительность − 60 с; «влезает»: такт + bars ≤ последний;
    /// средняя энергия наложения ≥ −35 dBFS. Ярусы: самое позднее начало секции → самая поздняя граница фразы без
    /// вокала → самая поздняя сильная доля без вокала. nil — ни одна не прошла.
    static func chooseExit(_ analysis: TrackAnalysis, downbeats down: [Double], bars: Int) -> Int? {
        let last = down.count - 1
        let lower = max(0, last - outroWindowBars)
        let upper = last - bars
        guard upper >= lower else { return nil }
        let earliest = analysis.durationSeconds - maxExitLeadSeconds
        let window = (lower...upper).filter { down[$0] >= earliest }.reversed()
        let loud = { (b: Int) in analysis.meanEnergyDB(from: down[b], to: down[b + bars]) >= minOverlapEnergyDB }
        let quiet = { (b: Int) in !singing(analysis, at: down[b]) }
        let starts = sectionStarts(analysis, downbeats: down)
        if let b = window.first(where: { starts.contains($0) && loud($0) }) { return b }
        let phrase = { (b: Int) -> Bool in
            let start = starts.last { $0 <= b } ?? 0
            return (b - start) % phraseBars == 0
        }
        if let b = window.first(where: { phrase($0) && loud($0) && quiet($0) }) { return b }
        return window.first { loud($0) && quiet($0) }
    }

    /// Начала секций — номера сильных долей сетки: секунды секции → ближайшая сильная доля (правки сетки учтены).
    static func sectionStarts(_ analysis: TrackAnalysis, downbeats down: [Double]) -> [Int] {
        Array(Set(analysis.sections.map { TrackAnalysis.nearestIndex(in: down, to: $0.startSeconds) })).sorted()
    }

    /// Поют ли вокруг момента t: средняя активность вокала на долях анализа [i − размер, i + размер) выше порога.
    /// Вокал не известен — не поют.
    static func singing(_ analysis: TrackAnalysis, at t: Double) -> Bool {
        guard let vocal = analysis.vocalActivity, !vocal.isEmpty, !analysis.beats.isEmpty else { return false }
        let i = TrackAnalysis.nearestIndex(in: analysis.beats, to: t)
        let lo = max(0, i - analysis.meter)
        let hi = min(vocal.count, i + analysis.meter)
        guard hi > lo else { return false }
        let sum = vocal[lo..<hi].reduce(0) { $0 + Int($1) }
        return sum > vocalThreshold * (hi - lo)
    }
}
