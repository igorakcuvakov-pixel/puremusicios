import Foundation

/// BLOB признаков `TrackAnalysis` v1 (спека миксапов §4.2), little-endian:
///
/// | Поле | Тип |
/// |---|---|
/// | magic `PLAN`, версия 1, флаги (бит 0 — есть активность вокала) | 4 + 2 + 2 Б |
/// | доли, такты, кадры энергии, секции | 4 × UInt32 |
/// | фаза сильной доли, размер | 2 × UInt8, 6 Б резерв |
/// | длительность трека, с | Float64 |
/// | доли: время, с | Float64 × N |
/// | сила доли | UInt8 × N |
/// | хрома по долям | UInt8 × 12N |
/// | атаки на такт | UInt8 × 16 × тактов |
/// | энергия: всего + 3 полосы, 50 Гц | UInt8 × 4 × кадров |
/// | начала секций (номер такта) | UInt32 × секций |
/// | активность вокала по долям (если флаг) | UInt8 × N |
///
/// Темп, тональность, уверенности и правки пользователя — в столбцах `track_analysis`, не в BLOB.
/// Отличие от таблицы §4.2: заголовок 40 Б (с длительностью) и блок секций (их считает сам анализ).
extension TrackAnalysis {
    public enum CodecError: Error, Equatable, Sendable {
        case badMagic
        case unsupportedVersion(Int)
        case truncated
    }

    static let magic: [UInt8] = Array("PLAN".utf8)
    static let headerBytes = 40

    /// Размер BLOB для N долей, тактов, кадров энергии и секций.
    public static func encodedSize(beats: Int, bars: Int, energyFrames: Int, sections: Int, vocal: Bool) -> Int {
        headerBytes + beats * 8 + beats + 12 * beats + 16 * bars + 4 * energyFrames + 4 * sections + (vocal ? beats : 0)
    }

    public func encodedFeatures() -> Data {
        var data = Data()
        let bars = barOnsets.count / 16
        let frames = energy.count / 4
        data.reserveCapacity(Self.encodedSize(beats: beats.count, bars: bars, energyFrames: frames,
                                              sections: sectionStartBars.count, vocal: vocalActivity != nil))
        data.append(contentsOf: Self.magic)
        Self.put(UInt16(1), into: &data)
        Self.put(UInt16(vocalActivity == nil ? 0 : 1), into: &data)
        Self.put(UInt32(beats.count), into: &data)
        Self.put(UInt32(bars), into: &data)
        Self.put(UInt32(frames), into: &data)
        Self.put(UInt32(sectionStartBars.count), into: &data)
        data.append(UInt8(clamping: downbeatPhase))
        data.append(UInt8(clamping: meter))
        data.append(contentsOf: [UInt8](repeating: 0, count: 6))
        Self.put(durationSeconds.bitPattern, into: &data)
        for t in beats { Self.put(t.bitPattern, into: &data) }
        data.append(contentsOf: Self.padded(beatStrength, beats.count))
        data.append(contentsOf: Self.padded(beatChroma, 12 * beats.count))
        data.append(contentsOf: barOnsets.prefix(16 * bars))
        data.append(contentsOf: energy.prefix(4 * frames))
        for bar in sectionStartBars { Self.put(UInt32(clamping: max(0, bar)), into: &data) }
        if let vocalActivity { data.append(contentsOf: Self.padded(vocalActivity, beats.count)) }
        return data
    }

    /// Из столбцов `track_analysis` и BLOB признаков.
    public init(analyzer: String, analyzerVersion: Int, tempoBPM: Double?, tempoConfidence: Double?,
                downbeatConfidence: Double?, keyPitchClass: Int?, keyMode: String?, keyConfidence: Double?,
                userTempoFix: String?, userDownbeatShift: Int, features: Data) throws {
        var reader = Reader(bytes: [UInt8](features))
        guard try reader.bytes(4) == Self.magic else { throw CodecError.badMagic }
        let version = Int(try reader.u16())
        guard version == 1 else { throw CodecError.unsupportedVersion(version) }
        let flags = try reader.u16()
        let nBeats = Int(try reader.u32())
        let nBars = Int(try reader.u32())
        let nFrames = Int(try reader.u32())
        let nSections = Int(try reader.u32())
        let phase = Int(try reader.u8())
        let meter = Int(try reader.u8())
        _ = try reader.bytes(6)
        let duration = Double(bitPattern: try reader.u64())
        var beats: [Double] = []
        beats.reserveCapacity(nBeats)
        for _ in 0..<nBeats { beats.append(Double(bitPattern: try reader.u64())) }
        let strength = try reader.bytes(nBeats)
        let chroma = try reader.bytes(12 * nBeats)
        let bars = try reader.bytes(16 * nBars)
        let energy = try reader.bytes(4 * nFrames)
        var sections: [Int] = []
        for _ in 0..<nSections { sections.append(Int(try reader.u32())) }
        let vocal = flags & 1 != 0 ? try reader.bytes(nBeats) : nil
        let key = keyPitchClass.map { MusicalKey(pitchClass: $0, mode: keyMode == "minor" ? .minor : .major) }
        self.init(analyzer: analyzer, analyzerVersion: analyzerVersion, durationSeconds: duration,
                  tempo: tempoBPM.map { Tempo(bpm: $0, confidence: tempoConfidence ?? 0) }, meter: max(1, meter),
                  downbeatPhase: phase, downbeatConfidence: downbeatConfidence ?? 0, key: key,
                  keyConfidence: keyConfidence ?? 0, beats: beats, beatStrength: strength, beatChroma: chroma,
                  barOnsets: bars, energy: energy, sectionStartBars: sections, vocalActivity: vocal,
                  userTempoFix: userTempoFix.flatMap(TempoFix.init(rawValue:)), userDownbeatShift: userDownbeatShift)
    }

    /// Первая сильная доля анализа (столбец `first_downbeat_s`), с.
    public var firstDownbeatSeconds: Double? {
        downbeatPhase < beats.count ? beats[downbeatPhase] : nil
    }

    private static func put<T: FixedWidthInteger>(_ value: T, into data: inout Data) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }

    private static func padded(_ bytes: [UInt8], _ count: Int) -> [UInt8] {
        bytes.count >= count ? Array(bytes.prefix(count)) : bytes + [UInt8](repeating: 0, count: count - bytes.count)
    }

    private struct Reader {
        let bytes: [UInt8]
        var offset = 0

        mutating func bytes(_ n: Int) throws -> [UInt8] {
            guard n >= 0, offset + n <= bytes.count else { throw CodecError.truncated }
            defer { offset += n }
            return Array(bytes[offset..<offset + n])
        }

        mutating func u8() throws -> UInt8 { try bytes(1)[0] }

        mutating func u16() throws -> UInt16 { UInt16(try integer(2)) }

        mutating func u32() throws -> UInt32 { UInt32(try integer(4)) }

        mutating func u64() throws -> UInt64 { try integer(8) }

        private mutating func integer(_ n: Int) throws -> UInt64 {
            let b = try bytes(n)
            var value: UInt64 = 0
            for (i, byte) in b.enumerated() { value |= UInt64(byte) << (8 * UInt64(i)) }
            return value
        }
    }
}
