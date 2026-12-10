import Foundation

/// Ступень слайдера качества (§4.2 спеки). rawValue хранится в базе и настройках.
public enum QualityStep: String, CaseIterable, Codable, Sendable {
    case economy, compact, transparent, max

    public static let `default`: QualityStep = .transparent

    /// Номинальный битрейт Opus, kbps.
    public var nominalKbps: Int {
        switch self {
        case .economy: 64
        case .compact: 96
        case .transparent: 128
        case .max: 160
        }
    }

    /// Сетка битрейтов для BitrateProbe (фаза 1b), по возрастанию.
    public var probeGrid: [Int] {
        switch self {
        case .economy: [48, 56, 64, 80, 96]
        case .compact: [64, 80, 96, 112, 128]
        case .transparent: [96, 112, 128, 144, 160]
        case .max: [128, 144, 160, 192]
        }
    }

    public var titleRU: String {
        switch self {
        case .economy: "Эконом"
        case .compact: "Компакт"
        case .transparent: "Прозрачно"
        case .max: "Максимум"
        }
    }
}

public enum QualityLadder {
    /// Правило «не пережимать хуже»: перекодируем, только если nominal ≤ 0,8 × source.kbps.
    /// Целочисленная форма, без ошибок округления: nominal × 5 ≤ source.kbps × 4.
    public static let reencodeNumerator = 4
    public static let reencodeDenominator = 5
    public static let reencodeRatio = Double(reencodeNumerator) / Double(reencodeDenominator)

    public static let loudnessTargetLUFS = -14.0
    public static let opusSampleRate = 48_000
    public static let minFreeBytes: Int64 = 1_000_000_000
    public static let stagingCapBytes: Int64 = 2_000_000_000
    public static let stagingTTL: TimeInterval = 72 * 3600
    /// Допуск проверки длительности после упаковки.
    public static let verifyToleranceSeconds = 0.050

    /// Полезная нагрузка без накладных расходов контейнера: kbps × 1000 / 8 × секунды.
    public static func payloadBytes(kbps: Int, seconds: Double) -> Int64 {
        Int64((Double(kbps) * 1_000 / 8 * seconds).rounded())
    }
}

extension QualityStep {
    /// Выбранная ступень («Настройки» → «Качество и память») в UserDefaults: читают очереди загрузок и перепаковка
    /// с любого потока. Ключ тот же, что у `SettingsKey("quality.step")` в приложении: «plastinka.» + имя.
    public static let defaultsKey = "plastinka.quality.step"

    /// Нет значения или мусор — `.default`.
    public static func stored(in defaults: UserDefaults = .standard) -> QualityStep {
        defaults.string(forKey: defaultsKey).flatMap(QualityStep.init(rawValue:)) ?? .default
    }

    public func store(in defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.defaultsKey)
    }

    /// Ступень ниже (Максимум → Прозрачно → Компакт → Эконом); у «Эконома» — nil.
    public var lower: QualityStep? {
        let all = Self.allCases
        guard let index = all.firstIndex(of: self), index > 0 else { return nil }
        return all[index - 1]
    }
}
