import Analysis
import Foundation

/// Кадр живых уровней (измеритель движка или лента эквалайзера), dBFS. `time` — часы источника (с), растут.
/// Полосы — RMS (бас < 250 Гц, середина, верх > 4 кГц) для «Спектра»; `lowDB` — пик огибающей баса 30–150 Гц за кадр:
/// под него двигается всё остальное (`BassFollower`).
public struct LiveLevels: Sendable, Equatable {
    public var time: Double
    public var rmsDB: Float
    public var bassDB: Float
    public var midDB: Float
    public var trebleDB: Float
    public var lowDB: Float

    /// lowDB nil — бас полосы (анализ трека знает только RMS полос).
    public init(time: Double, rmsDB: Float, bassDB: Float, midDB: Float, trebleDB: Float, lowDB: Float? = nil) {
        self.time = time
        self.rmsDB = rmsDB
        self.bassDB = bassDB
        self.midDB = midDB
        self.trebleDB = trebleDB
        self.lowDB = lowDB ?? bassDB
    }
}

/// Что трек знает о себе заранее (анализ, план 17): доли с сильными и силой атаки, огибающая энергии 20 мс.
/// Доли — по сетке с правками пользователя (`TrackAnalysis.grid`); неуверенный темп — без долей (лучше без толчков,
/// чем толчки мимо доли), энергия остаётся.
public struct BeatTimeline: Sendable, Equatable {
    public var beats: [Double]
    public var isDownbeat: [Bool]
    /// Сила доли 0…1; доля, вставленная правкой «×2», — 0,3.
    public var strength: [Float]
    /// 4 байта на кадр 20 мс: всего, бас, середина, верх; 0 = −60 dBFS … 240 = 0 dBFS (как в `TrackAnalysis`).
    var energy: [UInt8]

    public init(beats: [Double], isDownbeat: [Bool], strength: [Float], energy: [UInt8] = []) {
        self.beats = beats
        self.isDownbeat = isDownbeat
        self.strength = strength
        self.energy = energy
    }

    /// nil — ни долей, ни энергии: опереться не на что.
    public init?(_ analysis: TrackAnalysis) {
        var beats: [Double] = []
        var downbeats: [Bool] = []
        var strength: [Float] = []
        if !analysis.tempoIsUncertain, let grid = analysis.grid {
            beats = grid.beats
            let meter = max(1, grid.meter)
            for (index, time) in beats.enumerated() {
                downbeats.append(((index - grid.downbeatPhase) % meter + meter) % meter == 0)
                strength.append(Self.strength(at: time, raw: analysis.beats, values: analysis.beatStrength))
            }
        }
        guard !beats.isEmpty || analysis.energyFrameCount > 0 else { return nil }
        self.init(beats: beats, isDownbeat: downbeats, strength: strength,
                  energy: analysis.energyFrameCount > 0 ? analysis.energy : [])
    }

    public var hasBeats: Bool { !beats.isEmpty }
    public var hasEnergy: Bool { energy.count >= 4 }

    /// Энергия всего звука в момент t, dBFS (−60…0); nil — вне трека или энергии нет.
    public func energyDB(at t: Double) -> Float? {
        guard let frame = energyFrame(at: t) else { return nil }
        return Self.dB(energy[4 * frame])
    }

    /// Энергия полос в момент t, dBFS: бас (< 250 Гц), середина, верх; nil — вне трека или энергии нет.
    public func bandsDB(at t: Double) -> (bass: Float, mid: Float, treble: Float)? {
        guard let frame = energyFrame(at: t) else { return nil }
        return (Self.dB(energy[4 * frame + 1]), Self.dB(energy[4 * frame + 2]), Self.dB(energy[4 * frame + 3]))
    }

    private func energyFrame(at t: Double) -> Int? {
        guard t >= 0, hasEnergy else { return nil }
        let frame = Int(t / TrackAnalysis.energyFrameSeconds)
        return frame < energy.count / 4 ? frame : nil
    }

    private static func dB(_ byte: UInt8) -> Float {
        Float(min(byte, 240)) / 4 - 60
    }

    /// Сила ближайшей доли анализа, если она в 60 мс; иначе доля вставлена правкой — слабая.
    static func strength(at time: Double, raw: [Double], values: [UInt8]) -> Float {
        guard !raw.isEmpty else { return 0.5 }
        var lo = 0, hi = raw.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if raw[mid] < time { lo = mid + 1 } else { hi = mid }
        }
        if lo > 0, abs(raw[lo - 1] - time) < abs(raw[lo] - time) { lo -= 1 }
        guard abs(raw[lo] - time) <= 0.06 else { return 0.3 }
        return lo < values.count ? Float(values[lo]) / 255 : 0.5
    }
}
