import Foundation

/// Анализ трека (спека миксапов §3.3, §4.1–4.2): темп, сетка долей и сильных долей, тональность, энергия по полосам,
/// хрома и атаки по долям, границы секций. Один на версию файла; общий для миксапов и планов 11–12.
///
/// Хранится как сводка (столбцы `track_analysis`) + BLOB признаков (`encodedFeatures`). Ручные правки пользователя
/// (`userTempoFix`, `userDownbeatShift`) лежат отдельно и применяются в `grid`: сырые доли анализа не меняются.
public struct TrackAnalysis: Equatable, Sendable {
    /// Свой DSP (`CAnalysis`).
    public static let dspAnalyzer = "dsp-1"
    /// Сетка из проекта миксапа (рендер): темп и доли известны точно.
    public static let projectAnalyzer = "project"
    public static let currentVersion = 1

    /// Ниже — честная подпись «неуверенно» (§3.3, §4.6).
    public static let lowTempoConfidence = 0.35
    public static let lowDownbeatConfidence = 0.15
    public static let lowKeyConfidence = 0.05

    public struct Tempo: Equatable, Sendable {
        public var bpm: Double
        public var confidence: Double

        public init(bpm: Double, confidence: Double) {
            self.bpm = bpm
            self.confidence = confidence
        }
    }

    /// Правка темпа пользователем: анализ ошибся октавой.
    public enum TempoFix: String, Equatable, Sendable {
        /// «Темп ×2»: между долями анализа — ещё по доле.
        case double = "x2"
        /// «Темп ÷2»: каждая вторая доля.
        case half
    }

    public var analyzer: String
    public var analyzerVersion: Int
    public var durationSeconds: Double
    /// nil — темп не найден (тишина, шум, свободный ритм): сетки нет.
    public var tempo: Tempo?
    public var meter: Int
    /// Индекс первой сильной доли в `beats`.
    public var downbeatPhase: Int
    public var downbeatConfidence: Double
    /// nil — тональность не найдена (тишина).
    public var key: MusicalKey?
    /// r1 − r2 лучших профилей.
    public var keyConfidence: Double
    /// Доли анализа, с.
    public var beats: [Double]
    /// Сила атаки на доле, 0…255.
    public var beatStrength: [UInt8]
    /// Хрома по долям: 12 × beats.count, 0…255 (максимум доли = 255).
    public var beatChroma: [UInt8]
    /// Атаки на такт: 16 × тактов, 0…255. Такт m начинается с доли downbeatPhase + meter·m.
    public var barOnsets: [UInt8]
    /// Энергия каждые 20 мс: 4 значения (всего, < 150 Гц, 150–4000, > 4000) в шкале 0 = −60 dBFS … 240 = 0 dBFS.
    public var energy: [UInt8]
    /// Начала секций — номера тактов (сырых, по `downbeatPhase`), первый — 0.
    public var sectionStartBars: [Int]
    /// Активность вокала по долям (после разделения на стемы), 0…255; nil — не известна.
    public var vocalActivity: [UInt8]?
    public var userTempoFix: TempoFix?
    /// Сдвиг сильной доли пользователем, доли (−3…+3).
    public var userDownbeatShift: Int

    public init(analyzer: String = TrackAnalysis.dspAnalyzer, analyzerVersion: Int = TrackAnalysis.currentVersion,
                durationSeconds: Double, tempo: Tempo?, meter: Int = 4, downbeatPhase: Int = 0,
                downbeatConfidence: Double = 0, key: MusicalKey?, keyConfidence: Double = 0, beats: [Double] = [],
                beatStrength: [UInt8] = [], beatChroma: [UInt8] = [], barOnsets: [UInt8] = [], energy: [UInt8] = [],
                sectionStartBars: [Int] = [], vocalActivity: [UInt8]? = nil, userTempoFix: TempoFix? = nil,
                userDownbeatShift: Int = 0) {
        self.analyzer = analyzer
        self.analyzerVersion = analyzerVersion
        self.durationSeconds = durationSeconds
        self.tempo = tempo
        self.meter = meter
        self.downbeatPhase = downbeatPhase
        self.downbeatConfidence = downbeatConfidence
        self.key = key
        self.keyConfidence = keyConfidence
        self.beats = beats
        self.beatStrength = beatStrength
        self.beatChroma = beatChroma
        self.barOnsets = barOnsets
        self.energy = energy
        self.sectionStartBars = sectionStartBars
        self.vocalActivity = vocalActivity
        self.userTempoFix = userTempoFix
        self.userDownbeatShift = userDownbeatShift
    }

    // MARK: - Сетка с правками пользователя

    /// Сетка долей для работы: доли анализа с правками ×2/÷2 и сдвигом сильной доли. nil — сетки нет.
    public var grid: BeatGrid? {
        guard let tempo, beats.count >= 2 else { return nil }
        var bpm = tempo.bpm
        var list = beats
        var phase = downbeatPhase
        switch userTempoFix {
        case .double:
            var doubled: [Double] = []
            doubled.reserveCapacity(list.count * 2)
            for i in list.indices {
                doubled.append(list[i])
                let next = i + 1 < list.count ? list[i + 1] : list[i] + 60 / tempo.bpm
                if next <= durationSeconds { doubled.append((list[i] + next) / 2) }
            }
            list = doubled
            bpm *= 2
            phase *= 2
        case .half:
            let parity = phase % 2
            list = stride(from: parity, to: list.count, by: 2).map { list[$0] }
            bpm /= 2
            phase /= 2
        case nil:
            break
        }
        guard !list.isEmpty else { return nil }
        phase = ((phase + userDownbeatShift) % meter + meter) % meter
        if phase >= list.count { phase = 0 }
        return BeatGrid(bpm: bpm, meter: meter, beats: list, downbeatPhase: phase)
    }

    public var tempoIsUncertain: Bool { (tempo?.confidence ?? 0) < Self.lowTempoConfidence }
    public var downbeatIsUncertain: Bool { downbeatConfidence < Self.lowDownbeatConfidence }
    public var keyIsUncertain: Bool { key == nil || keyConfidence < Self.lowKeyConfidence }

    // MARK: - Энергия

    public enum Band: Int, Sendable {
        case total = 0, low, mid, high
    }

    /// Кадр энергии — 20 мс.
    public static let energyFrameSeconds = 0.02

    public var energyFrameCount: Int { energy.count / 4 }

    /// Энергия кадра, dBFS (−60…0).
    public func energyDB(frame: Int, band: Band = .total) -> Double {
        guard frame >= 0, frame < energyFrameCount else { return -60 }
        return Self.decibels(energy[4 * frame + band.rawValue])
    }

    /// Средняя энергия на отрезке, dBFS (усреднение мощности, не децибел).
    public func meanEnergyDB(from start: Double, to end: Double, band: Band = .total) -> Double {
        let a = max(0, Int((start / Self.energyFrameSeconds).rounded(.down)))
        let b = min(energyFrameCount, Int((end / Self.energyFrameSeconds).rounded(.up)))
        guard b > a else { return -60 }
        var power = 0.0
        for f in a..<b { power += pow(10, energyDB(frame: f, band: band) / 10) }
        return 10 * log10(power / Double(b - a))
    }

    static func decibels(_ value: UInt8) -> Double { Double(min(value, 240)) / 4 - 60 }

    static func energyByte(_ db: Double) -> UInt8 {
        UInt8(max(0, min(240, ((db + 60) * 4).rounded())))
    }

    // MARK: - Секции

    public struct Section: Equatable, Sendable {
        public var index: Int
        public var startSeconds: Double
        public var endSeconds: Double
        /// Такты секции (сырые, по анализу).
        public var startBar: Int
        public var endBar: Int
        public var energyDB: Double
    }

    /// Сильные доли анализа без правок, с.
    var rawDownbeats: [Double] {
        guard !beats.isEmpty, downbeatPhase < beats.count else { return [] }
        return stride(from: downbeatPhase, to: beats.count, by: meter).map { beats[$0] }
    }

    /// Секции по границам `sectionStartBars`. Без сетки — одна секция на весь трек.
    public var sections: [Section] {
        let downbeats = rawDownbeats
        guard !downbeats.isEmpty, !sectionStartBars.isEmpty else {
            return [Section(index: 0, startSeconds: 0, endSeconds: durationSeconds, startBar: 0, endBar: 0,
                            energyDB: meanEnergyDB(from: 0, to: durationSeconds))]
        }
        let starts = sectionStartBars.filter { $0 >= 0 && $0 < downbeats.count }
        var result: [Section] = []
        for (i, bar) in starts.enumerated() {
            let endBar = i + 1 < starts.count ? starts[i + 1] : downbeats.count
            let start = downbeats[bar]
            let end = endBar < downbeats.count ? downbeats[endBar] : durationSeconds
            guard end > start else { continue }
            result.append(Section(index: result.count, startSeconds: start, endSeconds: end, startBar: bar,
                                  endBar: endBar, energyDB: meanEnergyDB(from: start, to: end)))
        }
        return result
    }
}

/// Сетка долей с правками: темп, доли и сильные доли.
public struct BeatGrid: Equatable, Sendable {
    public var bpm: Double
    public var meter: Int
    public var beats: [Double]
    /// Индекс первой сильной доли в `beats`.
    public var downbeatPhase: Int

    public init(bpm: Double, meter: Int, beats: [Double], downbeatPhase: Int) {
        self.bpm = bpm
        self.meter = meter
        self.beats = beats
        self.downbeatPhase = downbeatPhase
    }

    public var downbeats: [Double] {
        guard downbeatPhase < beats.count else { return [] }
        return stride(from: downbeatPhase, to: beats.count, by: meter).map { beats[$0] }
    }

    /// Ближайшая доля к времени `t`, с.
    public func nearestBeat(to t: Double) -> Double? {
        Self.nearest(in: beats, to: t)
    }

    /// Ближайшая сильная доля к времени `t`, с.
    public func nearestDownbeat(to t: Double) -> Double? {
        Self.nearest(in: downbeats, to: t)
    }

    static func nearest(in sorted: [Double], to t: Double) -> Double? {
        guard !sorted.isEmpty else { return nil }
        var lo = 0, hi = sorted.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if sorted[mid] < t { lo = mid + 1 } else { hi = mid }
        }
        if lo > 0, abs(sorted[lo - 1] - t) <= abs(sorted[lo] - t) { return sorted[lo - 1] }
        return sorted[lo]
    }
}
