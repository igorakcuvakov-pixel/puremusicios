import Foundation

// Модели §4.1 спеки. FilterKind и FilterSpec — в Math/Section.swift.

public enum CorrectionSource: Codable, Sendable, Equatable {
    case builtin(id: String)                     // "airpods-pro-2" | "airpods-max" | "airpods-4" | "airpods-4-anc"
    case imported(name: String, text: String)    // исходный ParametricEQ.txt целиком
}

public struct Correction: Codable, Sendable, Equatable {
    public var source: CorrectionSource
    public var filters: [FilterSpec]             // после C1–C6, ≤ 10, одинаково для L и R
    public var declaredPreampDB: Double?         // «Preamp:» из файла — только для показа
    public var clampNotes: [String]

    public init(source: CorrectionSource, filters: [FilterSpec], declaredPreampDB: Double?, clampNotes: [String]) {
        self.source = source
        self.filters = filters
        self.declaredPreampDB = declaredPreampDB
        self.clampNotes = clampNotes
    }
}

/// Набор осей вкуса. two — «Бас» LSC 105 + «Верх» HSC 3000 (как до спеки 2026-12-07); five — подбор поиском по линии.
/// Неизвестное значение (например, "seven") — ошибка декодирования, как у любого битого файла.
public enum TasteScheme: String, Codable, Sendable { case two, five }

public struct Taste: Codable, Sendable, Equatable {
    public var bassDB: Double                    // LSC 105 Hz Q 0,70 · слот 0 · обе схемы
    public var trebleDB: Double                  // HSC 3000 Hz Q 0,70 · слот 1 · только two; five пишет 0
    public var warmthDB: Double                  // PK 250 Hz Q 0,90 · слот 23 · нет ключа → 0
    public var presenceDB: Double                // PK 2500 Hz Q 1,20 · слот 24 · нет ключа → 0
    public var highDB: Double                    // PK 6000 Hz Q 1,20 · слот 25 · «Верх» в схеме five
    public var airDB: Double                     // HSC 12 000 Hz Q 0,70 · слот 26 · нет ключа → 0
    public var scheme: TasteScheme               // нет ключа → .two

    public init(bassDB: Double, trebleDB: Double, warmthDB: Double = 0, presenceDB: Double = 0, highDB: Double = 0,
                airDB: Double = 0, scheme: TasteScheme = .two) {
        self.bassDB = bassDB
        self.trebleDB = trebleDB
        self.warmthDB = warmthDB
        self.presenceDB = presenceDB
        self.highDB = highDB
        self.airDB = airDB
        self.scheme = scheme
    }

    /// Итог подбора поиском по линии: dB по осям `EQConstants.lineAxes` (бас, тепло, присутствие, верх, воздух).
    public init(lineDB g: [Double]) {
        self.init(bassDB: g[0], trebleDB: 0, warmthDB: g[1], presenceDB: g[2], highDB: g[3], airDB: g[4], scheme: .five)
    }

    public static let neutral = Taste(bassDB: 0, trebleDB: 0)

    /// Усиления по осям подбора (бас, тепло, присутствие, верх, воздух); верх 3 k схемы two сюда не входит.
    public var lineDB: [Double] { [bassDB, warmthDB, presenceDB, highDB, airDB] }

    private enum CodingKeys: String, CodingKey { case bassDB, trebleDB, warmthDB, presenceDB, highDB, airDB, scheme }

    /// bassDB и trebleDB обязательны, как раньше; новые ключи — decodeIfPresent ?? 0 / ?? .two (как `Louder`).
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(bassDB: try c.decode(Double.self, forKey: .bassDB), trebleDB: try c.decode(Double.self, forKey: .trebleDB),
                  warmthDB: try c.decodeIfPresent(Double.self, forKey: .warmthDB) ?? 0,
                  presenceDB: try c.decodeIfPresent(Double.self, forKey: .presenceDB) ?? 0,
                  highDB: try c.decodeIfPresent(Double.self, forKey: .highDB) ?? 0,
                  airDB: try c.decodeIfPresent(Double.self, forKey: .airDB) ?? 0,
                  scheme: try c.decodeIfPresent(TasteScheme.self, forKey: .scheme) ?? .two)
    }
}

/// «Громче» (план 25): многополосный максимайзер перед лимитером. amount — доля 0…1 → цель 0…`EQConstants.louderMaxDB`.
/// Чтение терпимое: нет ключа, мусор, не число — выключено и `EQConstants.louderDefaultAmount`.
public struct Louder: Codable, Sendable, Equatable {
    public var on: Bool
    public var amount: Double

    public init(on: Bool = false, amount: Double = EQConstants.louderDefaultAmount) {
        self.on = on
        self.amount = amount.isFinite ? min(max(amount, 0), 1) : EQConstants.louderDefaultAmount
    }

    public static let off = Louder()

    /// Цель подъёма, дБ: 0 — выключено.
    public var targetDB: Double { on ? amount * EQConstants.louderMaxDB : 0 }

    private enum CodingKeys: String, CodingKey { case on, amount }

    public init(from decoder: any Decoder) throws {
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        let on = (try? container?.decodeIfPresent(Bool.self, forKey: .on)) ?? nil
        let amount = (try? container?.decodeIfPresent(Double.self, forKey: .amount)) ?? nil
        self.init(on: on ?? false, amount: amount ?? EQConstants.louderDefaultAmount)
    }
}

public enum ProfileKind: String, Codable, Sendable, CaseIterable {
    case flat, headphones, car, speaker
}

public struct EQProfile: Codable, Sendable, Equatable, Identifiable {
    public var id: String                        // "flat" | "headphones" | "car" | "p-<uuid>"
    public var name: String
    public var kind: ProfileKind
    public var builtin: Bool
    public var correction: Correction?
    public var taste: Taste
    public var loudness: Bool
    public var lastTest: TestRecord?
    /// Ручные полосы (план 10, часть 2); nil — не трогали (старый файл, «Сбросить»).
    public var manual: ManualEQ?
    /// Кроссфид (план 10b, задача 6), выбранный руками для профиля; nil — не трогали (старый файл, «Сбросить»):
    /// по виду выхода, `RouteKind.crossfeedByDefault`. Необязательный ключ без миграции — схема та же.
    public var crossfeed: Bool?
    /// «Громче» (план 25) для профиля; nil — не трогали (старый файл, «Сбросить»): выключено. Необязательный ключ без
    /// миграции — схема та же.
    public var louder: Louder?
    /// Вкус до последнего применённого подбора поиском по линии — для «Вернуть как было»; nil — откатывать нечего.
    public var previousTaste: Taste?

    public init(id: String, name: String, kind: ProfileKind, builtin: Bool, correction: Correction? = nil,
                taste: Taste = .neutral, loudness: Bool = false, lastTest: TestRecord? = nil, manual: ManualEQ? = nil,
                crossfeed: Bool? = nil, louder: Louder? = nil, previousTaste: Taste? = nil) {
        self.id = id
        self.name = name
        self.kind = kind
        self.builtin = builtin
        self.correction = correction
        self.taste = taste
        self.loudness = loudness
        self.lastTest = lastTest
        self.manual = manual
        self.crossfeed = crossfeed
        self.louder = louder
        self.previousTaste = previousTaste
    }

    public static let flat = EQProfile(id: "flat", name: "Без обработки", kind: .flat, builtin: true)
    public static let headphones = EQProfile(id: "headphones", name: "Наушники", kind: .headphones, builtin: true)
    public static let car = EQProfile(id: "car", name: "Машина", kind: .car, builtin: true)
}

public struct TestRecord: Codable, Sendable, Equatable {
    public var at: Date
    public var axes: String                      // "headphones2" | "car2" | "line5"
    public var trials: [Trial]
    public var controlsInconsistent: Int
    public var confirmScore: Int?
    public var result: Taste
    /// line5: шаги подбора; у старых записей nil.
    public var lineSteps: [LineStep]?
    /// line5: пробы слепой проверки.
    public var validation: [ValidationTrial]?
    /// line5: поставлен ли вкус в профиль.
    public var applied: Bool?

    public init(at: Date, axes: String, trials: [Trial], controlsInconsistent: Int, confirmScore: Int?, result: Taste,
                lineSteps: [LineStep]? = nil, validation: [ValidationTrial]? = nil, applied: Bool? = nil) {
        self.at = at
        self.axes = axes
        self.trials = trials
        self.controlsInconsistent = controlsInconsistent
        self.confirmScore = confirmScore
        self.result = result
        self.lineSteps = lineSteps
        self.validation = validation
        self.applied = applied
    }
}

/// Шаг подбора поиском по линии (спека 2026-12-07, §4.1). Векторы — dB по осям: бас, тепло, присутствие, верх, воздух.
public struct LineStep: Codable, Sendable, Equatable {
    public var kind: String                      // "axis" | "line"
    public var from: [Double]                    // e0
    public var to: [Double]                      // e1
    public var reversed: Bool                    // ползунок перевёрнут: t = 1 − s
    public var start: Double                     // s₀ ∈ [0,2; 0,8]
    public var chosen: Double?                   // t_c ∈ [0; 1] вдоль from → to; nil — «Разницы не слышу»
    public var excerpts: [Int]                   // какие отрывки звучали по порядку, например [0, 2]
    public var seconds: Double                   // сколько длился шаг
    public var ei: Double?                       // EI линии; nil у шагов по осям (ключ не пишется)

    public init(kind: String, from: [Double], to: [Double], reversed: Bool, start: Double, chosen: Double?,
                excerpts: [Int], seconds: Double, ei: Double?) {
        self.kind = kind
        self.from = from
        self.to = to
        self.reversed = reversed
        self.start = start
        self.chosen = chosen
        self.excerpts = excerpts
        self.seconds = seconds
        self.ei = ei
    }
}

/// Проба слепой проверки (спека 2026-12-07, §4.8).
public struct ValidationTrial: Codable, Sendable, Equatable {
    public var against: String                   // "neutral" | "previous"
    public var excerpt: Int                      // 0…2
    public var newOnSide: Int                    // 0 — «1», 1 — «2»
    public var pickedNew: Bool

    public init(against: String, excerpt: Int, newOnSide: Int, pickedNew: Bool) {
        self.against = against
        self.excerpt = excerpt
        self.newOnSide = newOnSide
        self.pickedNew = pickedNew
    }
}

public struct Trial: Codable, Sendable, Equatable {
    public var a: [Double]
    public var b: [Double]
    public var answer: Int                       // −2…+2, положительный — за B
    public var excerpt: Int
    public var control: Bool

    public init(a: [Double], b: [Double], answer: Int, excerpt: Int, control: Bool) {
        self.a = a
        self.b = b
        self.answer = answer
        self.excerpt = excerpt
        self.control = control
    }
}

public enum RouteKind: String, Codable, Sendable {
    case headphones, car, speaker, other
}

/// Кроссфид по умолчанию (план 10b): в наушниках да; в машине и в динамике нет — там каналы и так смешивает воздух.
extension RouteKind {
    public var crossfeedByDefault: Bool { self == .headphones }
}

public struct RouteKey: Codable, Sendable, Hashable {
    public var portType: String                  // AVAudioSession.Port.rawValue
    public var uid: String

    public init(portType: String, uid: String) {
        self.portType = portType
        self.uid = uid
    }
}

public struct RouteBinding: Codable, Sendable, Equatable {
    public var key: RouteKey
    public var label: String                     // portName при последней встрече
    public var kind: RouteKind
    public var profileID: String
    public var modelHint: String?
    public var referenceVolume: Float?           // v_ref ∈ 0…1; nil — не откалибровано
    public var lastSeen: Date

    public init(key: RouteKey, label: String, kind: RouteKind, profileID: String, modelHint: String? = nil,
                referenceVolume: Float? = nil, lastSeen: Date) {
        self.key = key
        self.label = label
        self.kind = kind
        self.profileID = profileID
        self.modelHint = modelHint
        self.referenceVolume = referenceVolume
        self.lastSeen = lastSeen
    }
}

public struct Pin: Codable, Sendable, Equatable {
    public var key: RouteKey
    public var profileID: String

    public init(key: RouteKey, profileID: String) {
        self.key = key
        self.profileID = profileID
    }
}

public struct EQDocument: Codable, Sendable, Equatable {
    public static let currentSchema = 1

    public var schemaVersion: Int
    public var enabled: Bool
    /// true — `enabled` выбрал пользователь (переключатель, коррекция, итог теста); nil — значение по умолчанию
    /// первого запуска. Необязательное поле без миграции: старый файл читается как nil. Нужно 10b, чтобы
    /// отличить «выключил сам» от «так было по умолчанию».
    public var enabledByUser: Bool?
    public var profiles: [EQProfile]
    public var bindings: [RouteBinding]
    public var pin: Pin?
    /// Заметку о слухе («Громче», план 25) уже показали; nil — нет. Необязательное поле без миграции.
    public var louderNoteShown: Bool?

    public init(schemaVersion: Int = EQDocument.currentSchema, enabled: Bool = EQConstants.enabledOnFirstRun,
                enabledByUser: Bool? = nil, profiles: [EQProfile] = [.flat, .headphones, .car],
                bindings: [RouteBinding] = [], pin: Pin? = nil, louderNoteShown: Bool? = nil) {
        self.schemaVersion = schemaVersion
        self.enabled = enabled
        self.enabledByUser = enabledByUser
        self.profiles = profiles
        self.bindings = bindings
        self.pin = pin
        self.louderNoteShown = louderNoteShown
    }

    /// Первый запуск: встроенные профили; эквалайзер включён (`EQConstants.enabledOnFirstRun`): сохранённые треки играет
    /// свой движок без пауз (план 10b).
    public static let initial = EQDocument()

    public func profile(_ id: String) -> EQProfile? { profiles.first { $0.id == id } }

    public func binding(_ key: RouteKey) -> RouteBinding? { bindings.first { $0.key == key } }
}
