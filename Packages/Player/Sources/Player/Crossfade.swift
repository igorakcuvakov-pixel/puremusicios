import Foundation

/// Переход к элементу движка (план 12): с какой секунды уходящего начинается наложение, с какой секунды входящего он
/// звучит, длина наложения и скорость хвоста уходящего (1 — без растяжения). Считает приложение
/// (`TransitionPlanner`); движок исполняет его или, если не может, честно играет обычный стык без паузы.
public struct Crossfade: Sendable, Equatable {
    public var exitSeconds: Double
    public var entrySeconds: Double
    public var overlapSeconds: Double
    public var outgoingRate: Double

    public init(exitSeconds: Double, entrySeconds: Double, overlapSeconds: Double, outgoingRate: Double) {
        self.exitSeconds = exitSeconds
        self.entrySeconds = entrySeconds
        self.overlapSeconds = overlapSeconds
        self.outgoingRate = outgoingRate
    }
}

/// Кадры перехода при частоте движка.
struct BlendLayout: Equatable, Sendable {
    /// Кадр уходящего, с которого начинается наложение: им кончается его сегмент.
    let exitFrame: Int64
    /// Кадр входящего, с которого он звучит (`item_offset` его сегмента).
    let entryFrame: Int64
    /// Длина наложения L, кадры входящего.
    let overlapFrames: Int64
    /// Кадров уходящего в хвосте: C = round(L · скорость).
    let tailFrames: Int64
}

/// Математика смешивания (план 12): кадры, равномощные кривые, громкость уходящего относительно входящего, запас
/// по пику. Смесь = h · (gIn · вход + gOut · r · хвост); узел потом ставит громкость входящего.
enum BlendMath {
    /// Худшая сумма пиков на выходе — не выше −0,1 dBFS.
    static let ceiling = 0.989

    static func layout(_ fade: Crossfade, sampleRate: Double) -> BlendLayout {
        let overlap = Int64((fade.overlapSeconds * sampleRate).rounded())
        return BlendLayout(exitFrame: Int64((fade.exitSeconds * sampleRate).rounded()),
                           entryFrame: Int64((fade.entrySeconds * sampleRate).rounded()),
                           overlapFrames: overlap,
                           tailFrames: Int64((Double(overlap) * fade.outgoingRate).rounded()))
    }

    /// Кривые на кадре j наложения длины L: вход sin, уход cos от t = (j + ½)/L — сумма мощностей ровно 1.
    static func gains(at j: Int64, length: Int64) -> (incoming: Double, outgoing: Double) {
        let t = (Double(j) + 0.5) / Double(length)
        return (sin(Double.pi / 2 * t), cos(Double.pi / 2 * t))
    }

    /// r: узел ставит громкость входящего на всю смесь — r возвращает уходящему его собственную. Громкость трека —
    /// только ослабление (как у узла: `min(0, gainDB)`).
    static func relativeGain(outgoingDB: Double, incomingDB: Double) -> Double {
        pow(10, (min(0, outgoingDB) - min(0, incomingDB)) / 20)
    }

    /// Пик трека после его громкости, линейно. Пик не измерен (поток) — 0 dBFS.
    static func linearPeak(peakDB: Double?, gainDB: Double) -> Double {
        pow(10, ((peakDB ?? 0) + min(0, gainDB)) / 20)
    }

    /// h на кадре: худшая сумма пиков под кривыми не выше потолка; в начале наложения ≈ 1 — ступеньки нет.
    static func guardGain(incoming gIn: Double, outgoing gOut: Double, inPeak: Double, outPeak: Double) -> Double {
        min(1, ceiling / max(1e-9, gIn * inPeak + gOut * outPeak))
    }

    /// Смешать хвост в канал входящего на месте: count кадров с кадра наложения from.
    static func mix(_ incoming: UnsafeMutablePointer<Float>, tail: UnsafePointer<Float>, count: Int, from: Int64,
                    length: Int64, relative: Double, inPeak: Double, outPeak: Double) {
        for k in 0..<count {
            let (gIn, gOut) = gains(at: from + Int64(k), length: length)
            let h = guardGain(incoming: gIn, outgoing: gOut, inPeak: inPeak, outPeak: outPeak)
            incoming[k] = Float(h * (gIn * Double(incoming[k]) + gOut * relative * Double(tail[k])))
        }
    }
}
