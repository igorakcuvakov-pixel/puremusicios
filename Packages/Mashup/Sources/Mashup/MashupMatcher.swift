import Analysis
import Foundation
import Separation
import Library

/// Кандидат «Что дальше» для цепочки: трек, кусок с границы секции, подгонка темпа и тона, оценка и причина.
public struct MashupSuggestion: Equatable, Sendable, Identifiable {
    public var id: String { "\(fileVersionID)@\(region.startSeconds)" }
    public var trackID: String
    public var fileVersionID: String
    public var title: String
    public var artist: String?
    /// 0…100.
    public var score: Int
    public var region: MashupRegion
    public var sourceBPM: Double?
    /// Скорость под темп проекта (авто).
    public var rate: Double
    /// Сдвиг тона до совместимой тональности, полутоны (|s| ≤ 3).
    public var pitchSemitones: Int
    /// Почему: «тональность 8A→8A, 124→126 BPM, с такта 17».
    public var reason: String
    /// Темп дальше ±8 % — в отдельной секции «Вне авто-пределов».
    public var outsideLimits: Bool
}

/// Совет перехода между соседями цепочки (спека §3.7, «Советчик переходов», упрощённо для v1).
public struct TransitionAdvice: Equatable, Sendable {
    public var kind: MashupClip.Transition
    public var beats: Double
    public var reason: String
}

/// Подсказки «что дальше» и переходы (спека §3.7): тон по Камелоту (со сдвигом до ±3), темп ±8 % (×2/÷2),
/// непрерывность энергии на стыке, начало куска на границе секции. Оценка
/// `round(100·(0,40·S_тон + 0,30·S_темп + 0,15·S_энергия + 0,15·S_граница))`.
public enum MashupMatcher {
    /// Что известно о предыдущем клипе цепочки.
    public struct Context: Sendable {
        public var projectBPM: Double
        /// Тональность конца цепочки после сдвига клипа; nil — не известна.
        public var key: MusicalKey?
        /// Энергия последних 4 тактов предыдущего клипа, dBFS; nil — нет клипа.
        public var tailEnergyDB: Double?
        /// Кончается ли предыдущий клип на границе секции своего источника.
        public var endsOnSection: Bool
        public var excludeTrackID: String?

        public init(projectBPM: Double, key: MusicalKey?, tailEnergyDB: Double?, endsOnSection: Bool,
                    excludeTrackID: String? = nil) {
            self.projectBPM = projectBPM
            self.key = key
            self.tailEnergyDB = tailEnergyDB
            self.endsOnSection = endsOnSection
            self.excludeTrackID = excludeTrackID
        }

        /// Контекст по последнему клипу цепочки и анализу его источника.
        public static func after(_ clip: MashupClip?, analysis: TrackAnalysis?, projectBPM: Double) -> Context {
            guard let clip else {
                return Context(projectBPM: projectBPM, key: nil, tailEnergyDB: nil, endsOnSection: true)
            }
            let key = analysis.flatMap { $0.keyIsUncertain ? nil : $0.key?.shifted(by: clip.pitchSemitones) }
            var tail: Double?
            var onSection = false
            if let analysis {
                let barSeconds = 4 * 60 / (analysis.grid?.bpm ?? projectBPM)
                tail = analysis.meanEnergyDB(from: max(clip.inSeconds, clip.outSeconds - 4 * barSeconds),
                                             to: clip.outSeconds)
                let beat = 60 / (analysis.grid?.bpm ?? projectBPM)
                onSection = analysis.sections.contains { abs($0.endSeconds - clip.outSeconds) < beat }
            }
            return Context(projectBPM: projectBPM, key: key, tailEnergyDB: tail, endsOnSection: onSection,
                           excludeTrackID: clip.sourceTrackID)
        }
    }

    /// Быстрый отбор по сводкам (без BLOB): тон и темп. Возвращает лучших `limit`.
    public static func shortlist(_ summaries: [AnalysisSummary], context: Context, limit: Int = 20) -> [AnalysisSummary] {
        let scored = summaries.filter { $0.trackID != context.excludeTrackID }.map { summary -> (AnalysisSummary, Double) in
            let bpm = effectiveBPM(summary)
            let rate = MashupTimeline.autoRate(sourceBPM: bpm, projectBPM: context.projectBPM)
            let key = summaryKey(summary)
            return (summary, 0.4 * keyScore(key, context.key).score + 0.3 * tempoScore(rate: rate, sourceBPM: bpm,
                                                                                        projectBPM: context.projectBPM))
        }
        return scored.sorted { $0.1 > $1.1 }.prefix(limit).map(\.0)
    }

    /// Полная оценка кандидата по его анализу: лучший кусок с начала секции.
    public static func suggestion(for summary: AnalysisSummary, analysis: TrackAnalysis,
                                  context: Context) -> MashupSuggestion? {
        let bpm = analysis.grid?.bpm
        let rate = MashupTimeline.autoRate(sourceBPM: bpm, projectBPM: context.projectBPM)
        let key = analysis.keyIsUncertain ? nil : analysis.key
        let keyPart = keyScore(key, context.key)
        let tempo = tempoScore(rate: rate, sourceBPM: bpm, projectBPM: context.projectBPM)
        let regions = MashupRegion.sections(of: analysis)
        guard !regions.isEmpty else { return nil }
        var best: (MashupRegion, Double)?
        let barSeconds = 4 * 60 / (bpm ?? context.projectBPM)
        for region in regions where region.durationSeconds >= min(8 * barSeconds, analysis.durationSeconds / 2) {
            let head = analysis.meanEnergyDB(from: region.startSeconds,
                                             to: min(region.endSeconds, region.startSeconds + 4 * barSeconds))
            let energy = context.tailEnergyDB.map { max(0, min(1, 1 - abs(head - $0) / 12)) } ?? 0.5
            let boundary = 0.5 + (context.endsOnSection ? 0.5 : 0)
            let total = MashupConstants.weightKey * keyPart.score + MashupConstants.weightTempo * tempo
                + MashupConstants.weightEnergy * energy + MashupConstants.weightBoundary * boundary
            if best == nil || total > best!.1 { best = (region, total) }
        }
        guard let (region, total) = best ?? regions.first.map({ ($0, 0.0) }) else { return nil }
        let outside = bpm.map { abs(octaveRatio($0, context.projectBPM) - 1) > MashupConstants.autoTempoLimit + 1e-9 }
            ?? false
        var parts: [String] = []
        if let from = context.key, let to = key {
            let shifted = to.shifted(by: keyPart.shift)
            parts.append("тональность \(from.camelot.code)→\(shifted.camelot.code)"
                         + (keyPart.shift == 0 ? "" : " (тон \(keyPart.shift > 0 ? "+" : "")\(keyPart.shift))"))
        } else if let to = key {
            parts.append("тональность \(to.camelot.code)")
        } else {
            parts.append("тональность не определена")
        }
        if let bpm {
            parts.append("\(format(bpm))→\(format(context.projectBPM)) BPM")
        } else {
            parts.append("темп не найден")
        }
        if let section = analysis.sections.first(where: { abs($0.startSeconds - region.startSeconds) < 0.01 }) {
            parts.append("с такта \(section.startBar + 1)")
        }
        return MashupSuggestion(trackID: summary.trackID, fileVersionID: summary.fileVersionID, title: summary.title,
                                artist: summary.artistName, score: Int((100 * total).rounded()), region: region,
                                sourceBPM: bpm, rate: rate, pitchSemitones: keyPart.shift,
                                reason: parts.joined(separator: ", "), outsideLimits: outside)
    }

    /// Совет перехода (§3.7, в порядке приоритета): темпы далеко — срез; у обоих плотный бас — обмен баса 4 такта;
    /// уходит вокал (клип из стемов с вокалом), а у входящего вокала нет — эхо 2 такта; вход начинается тихо
    /// и растёт — фильтр 4 такта; иначе кроссфейд 4 такта с равной мощностью.
    public static func adviseTransition(previous: MashupClip, previousAnalysis: TrackAnalysis?, incoming: MashupClip,
                                        incomingAnalysis: TrackAnalysis?, projectBPM: Double) -> TransitionAdvice {
        let fits = [previous, incoming].map { MashupTimeline.tempoFit($0, projectBPM: projectBPM) }
        if fits.contains(where: { if case .unmatched = $0 { true } else { false } }) {
            return TransitionAdvice(kind: .cut, beats: 0, reason: "срез на сильной доле: темпы далеко друг от друга")
        }
        let bar = 4 * 60 / projectBPM
        if let p = previousAnalysis, let a = incomingAnalysis {
            let lowOut = p.meanEnergyDB(from: max(previous.inSeconds, previous.outSeconds - 4 * bar), to: previous.outSeconds,
                                        band: .low)
                - p.meanEnergyDB(from: max(previous.inSeconds, previous.outSeconds - 4 * bar), to: previous.outSeconds)
            let lowIn = a.meanEnergyDB(from: incoming.inSeconds, to: incoming.inSeconds + 4 * bar, band: .low)
                - a.meanEnergyDB(from: incoming.inSeconds, to: incoming.inSeconds + 4 * bar)
            if lowOut > -6, lowIn > -6 {
                return TransitionAdvice(kind: .bassSwap, beats: 16,
                                        reason: "обмен баса 4 такта: у обоих плотный бас — басы не гудят вместе, "
                                            + "бас передаётся на средней сильной доле")
            }
        }
        if hasVocals(previous), hasNoVocals(incoming) {
            return TransitionAdvice(kind: .echo, beats: MashupConstants.echoTailBeats,
                                    reason: "эхо 2 такта: уходит вокал — фраза тает повторами, вход сразу в полный уровень")
        }
        if let a = incomingAnalysis {
            let head = a.meanEnergyDB(from: incoming.inSeconds, to: incoming.inSeconds + 4 * bar * incoming.rate)
            let body = a.meanEnergyDB(from: incoming.inSeconds + 4 * bar * incoming.rate,
                                      to: min(incoming.outSeconds, incoming.inSeconds + 12 * bar * incoming.rate))
            if body - head > 4 {
                return TransitionAdvice(kind: .filter, beats: 16,
                                        reason: "фильтр 4 такта: вход начинается тихо и растёт")
            }
        }
        return TransitionAdvice(kind: .crossfade, beats: 16, reason: "кроссфейд 4 такта с равной мощностью")
    }

    /// Вокал в клипе известен только по стемам: клип из стемов с «Вокалом» — есть, из стемов без него — нет;
    /// весь трек — неизвестно (совет «эхо» только по честному признаку).
    static func hasVocals(_ clip: MashupClip) -> Bool {
        clip.stems?.contains(Stem.vocals.rawValue) ?? false
    }

    static func hasNoVocals(_ clip: MashupClip) -> Bool {
        clip.stems.map { !$0.isEmpty && !$0.contains(Stem.vocals.rawValue) } ?? false
    }

    // MARK: - Части оценки

    static func effectiveBPM(_ summary: AnalysisSummary) -> Double? {
        guard let bpm = summary.tempoBPM, bpm > 0 else { return nil }
        switch summary.userTempoFix {
        case "x2": return bpm * 2
        case "half": return bpm / 2
        default: return bpm
        }
    }

    static func summaryKey(_ summary: AnalysisSummary) -> MusicalKey? {
        guard let pc = summary.keyPitchClass, let mode = summary.keyMode,
              (summary.keyConfidence ?? 0) >= TrackAnalysis.lowKeyConfidence else { return nil }
        return MusicalKey(pitchClass: pc, mode: mode == "minor" ? .minor : .major)
    }

    /// Тон: совместимо как есть — 1 (тот же номер) или 0,85; со сдвигом до ±3 — 0,7 − 0,05·|s|; иначе 0,1.
    /// Тональность неизвестна у кого-то из двух — 0,5 без сдвига.
    static func keyScore(_ candidate: MusicalKey?, _ target: MusicalKey?) -> (score: Double, shift: Int) {
        guard let candidate, let target else { return (0.5, 0) }
        if candidate.camelot == target.camelot { return (1, 0) }
        if candidate.isCompatible(with: target) { return (0.85, 0) }
        let exact = candidate.exactMatchShift(to: target)
        if abs(exact) <= MashupConstants.autoPitchLimit { return (0.75 - 0.05 * Double(abs(exact)), exact) }
        let s = candidate.smallestCompatibleShift(to: target)
        if abs(s) <= MashupConstants.autoPitchLimit { return (0.7 - 0.05 * Double(abs(s)), s) }
        return (0.1, 0)
    }

    /// Темп: `clamp((8 − 100·|Δ|)/5, 0, 1)`; без сетки — 0,3.
    static func tempoScore(rate: Double, sourceBPM: Double?, projectBPM: Double) -> Double {
        guard let sourceBPM else { return 0.3 }
        let delta = abs(octaveRatio(sourceBPM, projectBPM) - 1)
        return max(0, min(1, (8 - 100 * delta) / 5))
    }

    /// Темп проекта к темпу источника, взятому ×1, ×2 или ÷2 — ближе к 1.
    static func octaveRatio(_ source: Double, _ project: Double) -> Double {
        [source, source * 2, source / 2].map { project / $0 }.min { abs(log($0)) < abs(log($1)) } ?? 1
    }

    static func format(_ bpm: Double) -> String {
        let rounded = (bpm * 2).rounded() / 2
        return rounded == rounded.rounded() ? String(Int(rounded)) : String(format: "%.1f", rounded).replacingOccurrences(of: ".", with: ",")
    }
}
