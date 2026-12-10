import Foundation
import Analysis
import Library

/// Раскладка проекта по долям: длины клипов, авто-темп, цепочки встык с перекрытием перехода.
/// Позиции клипов — в долях проекта, поэтому смена темпа проекта оставляет клипы на своих тактах.
public enum MashupTimeline {
    /// Кадров 48 кГц на долю проекта.
    public static func framesPerBeat(bpm: Double) -> Double {
        60 / max(bpm, 1) * MashupConstants.sampleRate
    }

    /// Длина клипа в долях проекта: отрезок источника, сжатый или растянутый скоростью.
    public static func lengthBeats(_ clip: MashupClip, bpm: Double) -> Double {
        max(0, clip.outSeconds - clip.inSeconds) / max(clip.rate, 0.01) * bpm / 60
    }

    public static func endBeat(_ clip: MashupClip, bpm: Double) -> Double {
        clip.atBeat + lengthBeats(clip, bpm: bpm)
    }

    /// Перекрытие входящего клипа цепочки с предыдущим, доли. Срез — 0; иначе длина перехода,
    /// но не больше половины любого из двух клипов.
    public static func overlapBeats(incoming: MashupClip, previous: MashupClip, bpm: Double) -> Double {
        guard incoming.transition != .cut, incoming.transitionBeats > 0 else { return 0 }
        let limit = min(lengthBeats(incoming, bpm: bpm), lengthBeats(previous, bpm: bpm)) / 2
        return max(0, min(incoming.transitionBeats, limit))
    }

    /// Авто-скорость: темп проекта к темпу источника, взятому ×1, ×2 или ÷2 — что ближе к родному.
    /// Дальше ручного предела (±16 %) не растягиваем: клип играет в родном темпе (скорость 1), подпись честная.
    public static func autoRate(sourceBPM: Double?, projectBPM: Double) -> Double {
        guard let source = sourceBPM, source > 0, projectBPM > 0 else { return 1 }
        let best = [source, source * 2, source / 2].map { projectBPM / $0 }
            .min { abs(log($0)) < abs(log($1)) } ?? 1
        return abs(best - 1) <= MashupConstants.manualTempoLimit + 1e-9 ? best : 1
    }

    /// Как клип попал в темп проекта.
    public enum TempoFit: Equatable, Sendable {
        /// Темпа источника нет (тишина, свободный ритм): клип не подгоняется.
        case noGrid
        /// Родной темп совпал с проектом.
        case native
        /// Подогнан в авто-пределах, ±%.
        case matched(percent: Double)
        /// Подогнан сильнее авто-предела (до ±16 %): возможны артефакты.
        case strong(percent: Double)
        /// Не подогнан: до темпа проекта дальше ±16 %.
        case unmatched(sourceBPM: Double)
    }

    public static func tempoFit(_ clip: MashupClip, projectBPM: Double) -> TempoFit {
        guard let source = clip.sourceBPM, source > 0 else { return .noGrid }
        let delta = clip.rate - 1
        if abs(delta) < 0.0005 {
            let octaves = [source, source * 2, source / 2]
            return octaves.contains { abs($0 - projectBPM) / projectBPM < 0.0005 } ? .native : .unmatched(sourceBPM: source)
        }
        let percent = delta * 100
        return abs(delta) <= MashupConstants.autoTempoLimit + 1e-9 ? .matched(percent: percent) : .strong(percent: percent)
    }

    /// Раскладка: авто-скорости по темпу проекта; в цепочке первый клип стоит где стоит, каждый следующий —
    /// с конца предыдущего минус перекрытие перехода. Слои — как стоят. Пустые клипы (out ≤ in) выбрасываются.
    public static func layout(_ project: MashupProject) -> MashupProject {
        var result = project
        for l in result.lanes.indices {
            var clips = result.lanes[l].clips.filter { $0.outSeconds > $0.inSeconds }
            for c in clips.indices where clips[c].rateAuto {
                clips[c].rate = autoRate(sourceBPM: clips[c].sourceBPM, projectBPM: project.bpm)
            }
            if result.lanes[l].kind == .chain {
                for c in clips.indices {
                    if c == 0 {
                        clips[c].atBeat = max(0, clips[c].atBeat)
                    } else {
                        let previous = clips[c - 1]
                        let overlap = overlapBeats(incoming: clips[c], previous: previous, bpm: project.bpm)
                        clips[c].atBeat = endBeat(previous, bpm: project.bpm) - overlap
                    }
                }
            } else {
                for c in clips.indices { clips[c].atBeat = max(0, clips[c].atBeat) }
            }
            result.lanes[l].clips = clips
        }
        return result
    }

    /// Длина проекта в долях: конец самого позднего клипа.
    public static func lengthBeats(of project: MashupProject) -> Double {
        project.lanes.flatMap(\.clips).map { endBeat($0, bpm: project.bpm) }.max() ?? 0
    }

    public static func lengthSeconds(of project: MashupProject) -> Double {
        lengthBeats(of: project) * 60 / max(project.bpm, 1)
    }

    /// Темп нового проекта по первому треку: округление до 0,5 BPM; без сетки — 120.
    public static func initialBPM(_ sourceBPM: Double?) -> Double {
        guard let bpm = sourceBPM, bpm > 0 else { return 120 }
        return (bpm * 2).rounded() / 2
    }
}

/// Прилипание правок к сетке источника.
public enum MashupSnap: String, CaseIterable, Sendable {
    case bar, beat, off

    public var title: String {
        switch self {
        case .bar: "Такт"
        case .beat: "Доля"
        case .off: "Выкл"
        }
    }

    /// Время источника `t`, прилипшее к ближайшей сильной доле / доле сетки. Сетки нет — как есть.
    public func snap(_ t: Double, grid: BeatGrid?) -> Double {
        guard let grid else { return t }
        switch self {
        case .bar: return grid.nearestDownbeat(to: t) ?? t
        case .beat: return grid.nearestBeat(to: t) ?? t
        case .off: return t
        }
    }
}

/// Готовые куски трека для выбора: секции (по границам новизны) и восьмитактовые фразы.
public struct MashupRegion: Equatable, Sendable, Identifiable {
    public var id: String { "\(startSeconds)-\(endSeconds)" }
    public var title: String
    public var startSeconds: Double
    public var endSeconds: Double
    public var energyDB: Double

    public init(title: String, startSeconds: Double, endSeconds: Double, energyDB: Double) {
        self.title = title
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
        self.energyDB = energyDB
    }

    public var durationSeconds: Double { endSeconds - startSeconds }

    /// Секции анализа с номерами тактов («Такты 17–32»). Без сетки — весь трек одним куском.
    public static func sections(of analysis: TrackAnalysis) -> [MashupRegion] {
        let sections = analysis.sections
        guard analysis.grid != nil, sections.count > 0 else {
            return [MashupRegion(title: "Весь трек", startSeconds: 0, endSeconds: analysis.durationSeconds,
                                 energyDB: analysis.meanEnergyDB(from: 0, to: analysis.durationSeconds))]
        }
        return sections.map { s in
            MashupRegion(title: "Такты \(s.startBar + 1)–\(max(s.startBar + 1, s.endBar))", startSeconds: s.startSeconds,
                         endSeconds: s.endSeconds, energyDB: s.energyDB)
        }
    }

    /// Свой кусок трека: с `from` до `to` секунд. Края прилипают к сетке источника, как обрезка («Такт», «Доля»,
    /// «Выкл»); начало и конец трека — как есть. Кусок не короче доли источника (без сетки — полсекунды)
    /// и не выходит за трек.
    public static func custom(of analysis: TrackAnalysis, from: Double, to: Double, snap: MashupSnap) -> MashupRegion {
        let duration = analysis.durationSeconds
        let grid = analysis.grid
        let minimum = min(duration, grid.map { 60 / $0.bpm } ?? 0.5)
        func snapped(_ t: Double) -> Double { t <= 0 || t >= duration ? t : snap.snap(t, grid: grid) }
        let start = min(max(0, snapped(from)), duration - minimum)
        let end = min(duration, max(snapped(to), start + minimum))
        return MashupRegion(title: "Свой кусок", startSeconds: start, endSeconds: end,
                            energyDB: analysis.meanEnergyDB(from: start, to: end))
    }

    /// Фразы по `bars` тактов от первой сильной доли сетки (с правками пользователя).
    public static func phrases(of analysis: TrackAnalysis, bars: Int = 8) -> [MashupRegion] {
        guard let grid = analysis.grid else { return [] }
        let downbeats = grid.downbeats
        var result: [MashupRegion] = []
        var bar = 0
        while bar + bars <= downbeats.count {
            let start = downbeats[bar]
            let end = bar + bars < downbeats.count ? downbeats[bar + bars] : analysis.durationSeconds
            if end > start {
                result.append(MashupRegion(title: "Такты \(bar + 1)–\(bar + bars)", startSeconds: start, endSeconds: end,
                                           energyDB: analysis.meanEnergyDB(from: start, to: end)))
            }
            bar += bars
        }
        return result
    }
}
