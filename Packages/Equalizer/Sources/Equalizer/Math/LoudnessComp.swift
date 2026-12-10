/// Тонкомпенсация (G7): полка 1-го порядка 130 Hz, G = 0,52 × ΔL, ΔL = clamp(48 × (v_ref − v), 0, 24).
public enum LoudnessComp {
    public static func deltaL(reference: Float, volume: Float) -> Double {
        min(EQConstants.maxDeltaL, max(0, EQConstants.volumeRangeDB * (Double(reference) - Double(volume))))
    }

    public static func gain(deltaL: Double) -> Double { EQConstants.loudnessSlope * deltaL }

    public static func section(gainDB: Double) -> Section {
        Section(.firstOrderLowShelf, EQConstants.loudnessFreqHz, gainDB, q: 0)
    }
}
