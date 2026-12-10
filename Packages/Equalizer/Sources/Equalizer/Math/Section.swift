import CEQ

/// Тип фильтра AutoEQ (§4.1 спеки).
public enum FilterKind: String, Codable, Sendable, CaseIterable {
    case peak = "PK", lowShelf = "LSC", highShelf = "HSC"
}

/// Фильтр коррекции в документе: одинаково для L и R.
public struct FilterSpec: Codable, Sendable, Equatable {
    public var kind: FilterKind
    public var freqHz: Double
    public var gainDB: Double
    public var q: Double

    public init(kind: FilterKind, freqHz: Double, gainDB: Double, q: Double) {
        self.kind = kind
        self.freqHz = freqHz
        self.gainDB = gainDB
        self.q = q
    }
}

/// Секция каскада — то, что уходит в C (`eq_section_spec`).
public struct Section: Sendable, Equatable {
    public enum Kind: UInt8, Sendable {
        case identity = 0, peak = 1, lowShelf = 2, highShelf = 3, firstOrderLowShelf = 4
    }

    public var kind: Kind
    public var freqHz: Double
    public var gainDB: Double
    public var q: Double

    public init(_ kind: Kind, _ freqHz: Double, _ gainDB: Double, q: Double = 0.7) {
        self.kind = kind
        self.freqHz = freqHz
        self.gainDB = gainDB
        self.q = q
    }

    public init(_ filter: FilterSpec) {
        let kind: Kind = switch filter.kind {
        case .peak: .peak
        case .lowShelf: .lowShelf
        case .highShelf: .highShelf
        }
        self.init(kind, filter.freqHz, filter.gainDB, q: filter.q)
    }

    public static let identity = Section(.identity, 0, 0, q: 0)

    public var spec: eq_section_spec {
        eq_section_spec(kind: kind.rawValue, freq_hz: Float(freqHz), gain_db: Float(gainDB), q: Float(q))
    }

    /// [b0, b1, b2, a1, a2] под частоту дискретизации (`eq_design`).
    public func coefficients(sampleRate: Double = 48_000) -> [Double] {
        var out = [Double](repeating: 0, count: 5)
        out.withUnsafeMutableBufferPointer { eq_design(spec, sampleRate, $0.baseAddress) }
        return out
    }

    /// Суммарная АЧХ секций, дБ (`eq_response_db`).
    public static func responseDB(_ sections: [Section], at hz: Double, sampleRate: Double = 48_000) -> Double {
        let specs = sections.map(\.spec)
        return specs.withUnsafeBufferPointer { eq_response_db($0.baseAddress, Int32($0.count), sampleRate, hz) }
    }

    /// `EQ_MAX_SECTIONS` секций на канал, оба канала одинаково: `specs[c * EQ_MAX_SECTIONS + s]`, недостающие — тождество.
    public static func channelSpecs(_ sections: [Section]) -> [eq_section_spec] {
        let count = Int(EQ_MAX_SECTIONS)
        precondition(sections.count <= count, "больше \(count) секций")
        let padded = sections + Array(repeating: Section.identity, count: count - sections.count)
        let one = padded.map(\.spec)
        return Array((0..<Int(EQ_MAX_CHANNELS)).map { _ in one }.joined())
    }
}

/// Фиксированные слоты каскада (§3.2): вкус, тонкомпенсация, коррекция, ручные полосы, оси подбора по линии, резерв.
public enum SectionSlot {
    public static let bass = 0
    public static let treble = 1
    public static let loudness = 2
    public static let correction = 3..<13
    public static let manual = 13..<23
    /// Оси схемы five (спека 2026-12-07, §4.3): тепло, присутствие, верх 6 k, воздух.
    public static let warmth = 23
    public static let presence = 24
    public static let high = 25
    public static let air = 26
    public static let count = Int(EQ_MAX_SECTIONS)
}
