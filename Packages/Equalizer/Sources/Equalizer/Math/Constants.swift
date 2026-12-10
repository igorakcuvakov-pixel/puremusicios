import CEQ

/// Константы §4.6 спеки и решения спайка S10 (`docs/superpowers/results/s10-eq-tap.md`).
public enum EQConstants {
    // Вкус (§3.2)
    public static let bassFreqHz = 105.0
    public static let trebleFreqHz = 3000.0
    public static let tasteQ = 0.70
    public static let headphonesBass: ClosedRange<Double> = -6...10
    public static let headphonesTreble: ClosedRange<Double> = -6...6
    public static let carBass: ClosedRange<Double> = -6...12
    public static let carTreble: ClosedRange<Double> = -6...4
    public static let sliderStep = 0.5

    // Тонкомпенсация: LS1 130 Hz, G = 0,52 × ΔL, ΔL = clamp(48 × (v_ref − v), 0, 24)
    public static let loudnessFreqHz = 130.0
    public static let loudnessSlope = 0.52
    public static let volumeRangeDB = 48.0
    public static let maxDeltaL = 24.0

    // AutoEQ (§4.3)
    public static let maxCorrectionFilters = 10
    public static let freqRange: ClosedRange<Double> = 20...20_000
    public static let qRange: ClosedRange<Double> = 0.2...8
    public static let singleFilterLimitDB = 8.0
    public static let pairPartnerMinDB = 4.0
    public static let pairMaxOctaves = 1.5
    public static let correctionBoostLimitDB = 10.0

    // «Громче» (план 25): доля 0…1 → цель 0…+8 дБ, шаг 5 %; по умолчанию 50 %
    public static let louderMaxDB = Double(EQ_LOUDER_MAX_DB)
    public static let louderDefaultAmount = 0.5
    public static let louderStep = 0.05

    // Лимитер: индикатор горит 1 с, опрос 10 Hz
    public static let limiterIndicatorSeconds = 1.0
    public static let limiterPollHz = 10.0

    // Публикация, тост, запись
    public static let maxPublishesPerSecond = 60.0
    public static let toastSeconds = 2.5
    public static let toastWithActionsSeconds = 6.0
    public static let saveDelaySeconds = 0.5

    // Тест подбора
    public static let testTrials = 12
    public static let excerptCount = 3
    public static let excerptSeconds = 10
    public static let excerptMinStartSeconds = 15
    public static let excerptTailSeconds = 10
    public static let testTargetLUFS = -14.0
    public static let levelToleranceLU = 0.1
    public static let testPeakCeilingDBFS = -1.0

    // Подбор поиском по линии (спека 2026-12-07, §4.5)
    public static let lineAxes: [LineAxis] = [
        .init(id: "bass", title: "Бас", kind: .lowShelf, freqHz: 105, q: 0.70, range: -4...6),
        .init(id: "warmth", title: "Тепло", kind: .peak, freqHz: 250, q: 0.90, range: -2.5...2.5),
        .init(id: "presence", title: "Присутствие", kind: .peak, freqHz: 2_500, q: 1.20, range: -2.5...2.5),
        .init(id: "high", title: "Верх", kind: .peak, freqHz: 6_000, q: 1.20, range: -3...3),
        .init(id: "air", title: "Воздух", kind: .highShelf, freqHz: 12_000, q: 0.70, range: -3...3),
    ]
    public static let lineAxisOrder = [0, 3, 2, 1, 4]       // шаги по осям: бас, верх, присутствие, тепло, воздух
    public static let lineMinSteps = 12, lineMaxSteps = 15
    public static let lineSigmaF = 0.2, lineLengthScale = 0.5, lineNoise = 0.1
    public static let linePriorWeight = 0.02, lineTieCut = 0.5, lineJitter = 1e-8
    public static let lineEnlarge = 1.25, lineMinLength = 0.25, lineSkipT = 0.05
    public static let lineStopEI = 0.015, lineStopMoveDB = 0.5, lineStopWindow = 3
    public static let lineHalton = 1_024, lineHaltonSkip = 20, lineLocal = 64, lineLocalSpread = 0.2
    /// Индекс Холтона первой точки у x⁺ (решение 3 плана 31): 2001…2064.
    public static let lineLocalStart = 2_001
    public static let lineEIStarts = 5, lineEIIterations = 25, lineEIStep = 0.05, lineEIMinStep = 0.005
    public static let lineStartRange: ClosedRange<Double> = 0.2...0.8
    public static let lineTargetLUFS = -14.0
    public static let lineRampMS = 40.0, lineDipMS = 30.0
    public static let lineEdgeNoteDB = 0.25            // «у края диапазона»
    public static let validationDistinctDB = 0.5       // соперник различим, если кривые расходятся больше

    // Решения S10 (задача 2): P1 → EQ_STATE_PER_TAP, P2 → EQ_STATE_SHARED; tap на потоке, если S10.2 прошёл.
    public static let statePolicy: eq_state_policy = EQ_STATE_SHARED
    public static let streamsUseTap = true

    /// Первый запуск (файла `equalizer.json` нет или пользователь эквалайзер не трогал — `enabledByUser` нет):
    /// эквалайзер включён (§4.1 спеки). Сохранённые треки играет свой движок без пауз (план 10b); у потоков tap — там
    /// стык не нужен. Выбор пользователя не трогается.
    public static let enabledOnFirstRun = true
}

/// Ось вкуса подбора поиском по линии (спека 2026-12-07, §4.2).
public struct LineAxis: Sendable, Equatable {
    public let id: String
    public let title: String
    public let kind: Section.Kind
    public let freqHz: Double
    public let q: Double
    public let range: ClosedRange<Double>

    /// Секция оси; 0 dB — `Section.identity` (старые профили публикуют те же байты).
    public func section(_ gainDB: Double) -> Section {
        gainDB == 0 ? .identity : Section(kind, freqHz, gainDB, q: q)
    }
}
