import Core

/// Что делать с сырым файлом (§4.3 спеки).
public enum PackPlan: Equatable, Sendable {
    /// WebM/Ogg с Opus → CAF, без перекодирования.
    case remux
    /// m4a/AAC, mp3, caf: копия как есть.
    case passthrough
    /// PCM → Opus/CAF с номинальным битрейтом ступени.
    case encode(nominalKbps: Int)
}

public enum PackDecision {
    /// Правила по порядку: lossless → encode; nominal ≤ 0,8 × kbps → encode; Opus в webm/ogg → remux; иначе passthrough.
    public static func decide(source: SourceInfo, step: QualityStep) -> PackPlan {
        if source.lossless {
            return .encode(nominalKbps: step.nominalKbps)
        }
        if step.nominalKbps * QualityLadder.reencodeDenominator <= source.kbps * QualityLadder.reencodeNumerator {
            return .encode(nominalKbps: step.nominalKbps)
        }
        if source.codec == .opus, source.container == .webm || source.container == .ogg {
            return .remux
        }
        return .passthrough
    }
}

extension PackPlan {
    /// Значение для file_version.mode.
    public var mode: PackMode {
        switch self {
        case .remux: .remux
        case .passthrough: .passthrough
        case .encode: .encode
        }
    }

    /// Битрейт для file_version.kbps и подписи «Opus 137» (Example A): у encode — номинал ступени,
    /// иначе — битрейт источника. Измеренный PackedFile.kbps (remux «137» даёт 140) в базу не пишется.
    public func storedKbps(source: SourceInfo) -> Int {
        if case .encode(let nominal) = self { return nominal }
        return source.kbps
    }
}
