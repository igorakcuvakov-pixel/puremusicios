import Foundation

/// Полоса ручного эквалайзера. nil у частоты и Q — значения по умолчанию (в файле — только усиление).
public struct ManualBand: Codable, Sendable, Equatable {
    public var gainDB: Double
    /// «Расширенно»: частота пика или угол полки, Гц.
    public var freqHz: Double?
    /// «Расширенно»: добротность.
    public var q: Double?

    public init(gainDB: Double = 0, freqHz: Double? = nil, q: Double? = nil) {
        self.gainDB = gainDB
        self.freqHz = freqHz
        self.q = q
    }
}

/// Ручной графический эквалайзер (план 10, часть 2): 10 полос по октавам ISO 266, ±12 дБ шагом 0,5.
/// Крайние полосы — полки (31 — низкая, 16к — высокая), внутренние — пики Q 1,41 (ширина ≈ октава).
/// Угол полки по умолчанию — на ½ октавы внутрь от подписанной частоты: у угла RBJ-полка даёт половину усиления,
/// а так на «31» и «16к» звучит 79 % и 92 % ползунка, и общий подъём всех полос ровнее на краях.
/// Значения из файла режутся здесь же (`sections`): в звук уходят только конечные числа в диапазонах.
public struct ManualEQ: Codable, Sendable, Equatable {
    /// Полосы 0…9; в файле их может быть меньше — недостающие ровные (`band(_:)`).
    public var bands: [ManualBand]

    public init(bands: [ManualBand]) {
        self.bands = bands
    }

    public static let bandCount = 10
    public static let nominalHz: [Double] = [31.5, 63, 125, 250, 500, 1000, 2000, 4000, 8000, 16_000]
    public static let labels = ["31", "63", "125", "250", "500", "1к", "2к", "4к", "8к", "16к"]
    public static let gainRange: ClosedRange<Double> = -12...12
    public static let gainStep = 0.5
    public static let flat = ManualEQ(bands: Array(repeating: ManualBand(), count: bandCount))

    private static let halfOctave = 2.0.squareRoot()
    private static let peakQ = 1.41
    private static let shelfQ = 0.71

    public static func kind(_ band: Int) -> Section.Kind {
        switch band {
        case 0: .lowShelf
        case bandCount - 1: .highShelf
        default: .peak
        }
    }

    public static func defaultHz(_ band: Int) -> Double {
        switch kind(band) {
        case .lowShelf: nominalHz[band] * halfOctave
        case .highShelf: nominalHz[band] / halfOctave
        default: nominalHz[band]
        }
    }

    /// ±½ октавы от значения по умолчанию: у полок — от подписанной частоты до соседней октавы.
    public static func hzRange(_ band: Int) -> ClosedRange<Double> {
        let nominal = nominalHz[band]
        return switch kind(band) {
        case .lowShelf: nominal...(nominal * 2)
        case .highShelf: (nominal / 2)...nominal
        default: (nominal / halfOctave)...(nominal * halfOctave)
        }
    }

    public static func defaultQ(_ band: Int) -> Double { kind(band) == .peak ? peakQ : shelfQ }

    /// Пик — 0,3…8. Полка — 0,3…1,41: выше RBJ-полка даёт горб у угла, а не крутизну.
    public static func qRange(_ band: Int) -> ClosedRange<Double> { kind(band) == .peak ? 0.3...8 : 0.3...peakQ }

    /// Полоса по номеру; за пределами массива — ровная.
    public func band(_ i: Int) -> ManualBand { bands.indices.contains(i) ? bands[i] : ManualBand() }

    /// Усиление полосы в диапазоне; NaN — 0.
    public func resolvedGain(_ i: Int) -> Double { band(i).gainDB.finiteClamped(to: Self.gainRange) }

    /// Частота в ±½ октавы; нечисловая — по умолчанию.
    public func resolvedHz(_ i: Int) -> Double {
        guard let hz = band(i).freqHz, hz.isFinite else { return Self.defaultHz(i) }
        return hz.finiteClamped(to: Self.hzRange(i))
    }

    /// Q в диапазоне вида полосы; нечисловая — по умолчанию.
    public func resolvedQ(_ i: Int) -> Double {
        guard let q = band(i).q, q.isFinite else { return Self.defaultQ(i) }
        return q.finiteClamped(to: Self.qRange(i))
    }

    /// 10 секций каскада; полоса с нулём — тождество (ровный ручной слой не меняет звук ни на бит).
    public var sections: [Section] {
        (0..<Self.bandCount).map { i in
            let gain = resolvedGain(i)
            return gain == 0 ? .identity : Section(Self.kind(i), resolvedHz(i), gain, q: resolvedQ(i))
        }
    }

    public var isFlat: Bool { (0..<Self.bandCount).allSatisfy { resolvedGain($0) == 0 } }

    /// Частота или Q у какой-нибудь полосы не по умолчанию.
    public var isAdvanced: Bool { bands.contains { $0.freqHz != nil || $0.q != nil } }
}
