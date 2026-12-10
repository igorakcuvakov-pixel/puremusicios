import Foundation

/// Отпечаток звука в формате Shazam: пики спектра по четырём полосам частот. Двоичная форма — заголовок 48 байт
/// (магические числа, CRC-32, размер, частота), блок 0x40000000 с размером и по блоку на полосу; всё little-endian.
/// Формат описан открытыми реализациями (SongRec — Rust, shazamio — Python); здесь написан заново по описанию.
public struct ShazamSignature: Equatable, Sendable {
    /// Полоса частот пика. rawValue — младшие биты тега блока полосы (`0x60030040 + rawValue`).
    public enum Band: Int, CaseIterable, Comparable, Sendable {
        case hz250to520 = 0
        case hz520to1450 = 1
        case hz1450to3500 = 2
        case hz3500to5500 = 3

        /// Полоса для частоты в герцах (целая часть); вне 250…5500 — nil (такие пики не пишутся).
        public static func of(hz: Int) -> Band? {
            switch hz {
            case 250...519: .hz250to520
            case 520...1449: .hz520to1450
            case 1450...3499: .hz1450to3500
            case 3500...5500: .hz3500to5500
            default: nil
            }
        }

        public static func < (a: Band, b: Band) -> Bool { a.rawValue < b.rawValue }
    }

    /// Пик: номер прохода БПФ (шаг 128 сэмплов = 8 мс), магнитуда (логарифм в шкале Shazam) и бин частоты × 64
    /// с поправкой параболой между соседними бинами.
    public struct Peak: Equatable, Sendable {
        public var pass: UInt32
        public var magnitude: UInt16
        public var bin: UInt16

        public init(pass: UInt32, magnitude: UInt16, bin: UInt16) {
            self.pass = pass
            self.magnitude = magnitude
            self.bin = bin
        }

        /// Частота пика в герцах при 16 кГц: бин × (8000 / 1024 / 64).
        public var hz: Double { Double(bin) * ShazamSignature.hzPerBinUnit }
    }

    public enum DecodeError: Error, Equatable {
        case tooShort
        case badMagic
        case badSize
        case badChecksum
        case badSampleRate
        case badBand(UInt32)
        case truncated
    }

    public static let sampleRate = 16_000
    /// Бин БПФ 2048 при 16 кГц — 7,8125 Гц; бин в отпечатке хранится × 64.
    public static let hzPerBinUnit = Double(sampleRate) / 2 / 1024 / 64
    public static let dataURIPrefix = "data:audio/vnd.shazam.sig;base64,"
    static let magic1: UInt32 = 0xCAFE_2580
    static let magic2: UInt32 = 0x9411_9C00
    static let headerSize = 48
    /// Код частоты 16 кГц (3) в старших битах: 8000 → 1, 11025 → 2, 16000 → 3, 32000 → 4, 44100 → 5, 48000 → 6.
    static let sampleRateID: UInt32 = 3 << 27
    /// Постоянное поле заголовка: (15 << 19) + 0x40000.
    static let fixedValue: UInt32 = (15 << 19) + 0x40000
    static let contentsTag: UInt32 = 0x4000_0000
    static let bandTag: UInt32 = 0x6003_0040

    /// Сколько сэмплов 16 кГц легло в отпечаток.
    public var sampleCount: Int
    /// Пики по полосам; внутри полосы — по возрастанию прохода.
    public var peaks: [Band: [Peak]]

    public init(sampleCount: Int, peaks: [Band: [Peak]] = [:]) {
        self.sampleCount = sampleCount
        self.peaks = peaks
    }

    /// Длительность звука в миллисекундах (поле `samplems` запроса).
    public var durationMs: Int { sampleCount * 1000 / Self.sampleRate }

    public var peakCount: Int { peaks.values.reduce(0) { $0 + $1.count } }

    // MARK: - Двоичная форма

    /// Двоичный отпечаток: заголовок, блок содержимого, полосы по возрастанию; CRC-32 — по всему после первых 8 байт.
    public func encoded() -> Data {
        var out = ByteWriter()
        out.u32(Self.magic1)
        out.u32(0)                                      // CRC-32 — в конце
        out.u32(0)                                      // размер без заголовка — в конце
        out.u32(Self.magic2)
        out.u32(0); out.u32(0); out.u32(0)
        out.u32(Self.sampleRateID)
        out.u32(0); out.u32(0)
        out.u32(UInt32(sampleCount + Int(Double(Self.sampleRate) * 0.24)))
        out.u32(Self.fixedValue)
        out.u32(Self.contentsTag)
        out.u32(0)                                      // размер без заголовка — ещё раз, в конце
        for band in Band.allCases {
            guard let list = peaks[band], !list.isEmpty else { continue }
            var body = ByteWriter()
            var pass: UInt32 = 0
            for peak in list {
                precondition(peak.pass >= pass, "пики полосы не по порядку")
                if peak.pass - pass >= 255 {
                    body.u8(0xFF)
                    body.u32(peak.pass)
                    pass = peak.pass
                }
                body.u8(UInt8(peak.pass - pass))
                body.u16(peak.magnitude)
                body.u16(peak.bin)
                pass = peak.pass
            }
            out.u32(Self.bandTag + UInt32(band.rawValue))
            out.u32(UInt32(body.bytes.count))
            out.bytes += body.bytes
            out.bytes += [UInt8](repeating: 0, count: (4 - body.bytes.count % 4) % 4)
        }
        let size = UInt32(out.bytes.count - Self.headerSize)
        out.put(size, at: 8)
        out.put(size, at: Self.headerSize + 4)
        out.put(CRC32.checksum(out.bytes[8...]), at: 4)
        return Data(out.bytes)
    }

    /// `data:audio/vnd.shazam.sig;base64,…` — поле `signature.uri` запроса.
    public func dataURI() -> String {
        Self.dataURIPrefix + encoded().base64EncodedString()
    }

    /// Обратно из двоичной формы (проверки и тесты): магические числа, размер, CRC-32, частота, полосы.
    public static func decode(_ data: Data) throws -> ShazamSignature {
        let bytes = [UInt8](data)
        guard bytes.count >= headerSize + 8 else { throw DecodeError.tooShort }
        var reader = ByteReader(bytes: bytes)
        guard try reader.u32() == magic1 else { throw DecodeError.badMagic }
        let crc = try reader.u32()
        let size = try reader.u32()
        guard try reader.u32() == magic2 else { throw DecodeError.badMagic }
        guard Int(size) == bytes.count - headerSize else { throw DecodeError.badSize }
        guard crc == CRC32.checksum(bytes[8...]) else { throw DecodeError.badChecksum }
        reader.offset = 28
        guard try reader.u32() == sampleRateID else { throw DecodeError.badSampleRate }
        reader.offset = 40
        let samplesPlus = try reader.u32()
        reader.offset = headerSize
        guard try reader.u32() == contentsTag, try reader.u32() == size else { throw DecodeError.badSize }
        var peaks: [Band: [Peak]] = [:]
        while reader.offset < bytes.count {
            let tag = try reader.u32()
            let length = Int(try reader.u32())
            guard tag >= bandTag, let band = Band(rawValue: Int(tag - bandTag)) else { throw DecodeError.badBand(tag) }
            let end = reader.offset + length
            guard end <= bytes.count else { throw DecodeError.truncated }
            var list: [Peak] = []
            var pass: UInt32 = 0
            while reader.offset < end {
                let step = try reader.u8()
                if step == 0xFF {                       // скачок ≥ 255 проходов: дальше — абсолютный номер
                    pass = try reader.u32()
                    continue
                }
                pass += UInt32(step)
                list.append(Peak(pass: pass, magnitude: try reader.u16(), bin: try reader.u16()))
            }
            peaks[band] = list
            reader.offset = end + (4 - length % 4) % 4
        }
        let count = Int(samplesPlus) - Int(Double(sampleRate) * 0.24)
        return ShazamSignature(sampleCount: max(0, count), peaks: peaks)
    }

    /// Из `data:` URI (тесты и проверка).
    public static func decode(uri: String) throws -> ShazamSignature {
        guard uri.hasPrefix(dataURIPrefix),
              let data = Data(base64Encoded: String(uri.dropFirst(dataURIPrefix.count))) else {
            throw DecodeError.badMagic
        }
        return try decode(data)
    }
}

/// Little-endian запись.
struct ByteWriter {
    var bytes: [UInt8] = []

    mutating func u8(_ v: UInt8) { bytes.append(v) }

    mutating func u16(_ v: UInt16) {
        bytes.append(UInt8(v & 0xFF))
        bytes.append(UInt8(v >> 8))
    }

    mutating func u32(_ v: UInt32) {
        for shift in stride(from: 0, to: 32, by: 8) { bytes.append(UInt8((v >> UInt32(shift)) & 0xFF)) }
    }

    mutating func put(_ v: UInt32, at offset: Int) {
        for i in 0..<4 { bytes[offset + i] = UInt8((v >> UInt32(8 * i)) & 0xFF) }
    }
}

/// Little-endian чтение с проверкой границ.
struct ByteReader {
    let bytes: [UInt8]
    var offset = 0

    mutating func u8() throws -> UInt8 {
        guard offset < bytes.count else { throw ShazamSignature.DecodeError.truncated }
        defer { offset += 1 }
        return bytes[offset]
    }

    mutating func u16() throws -> UInt16 {
        UInt16(try u8()) | UInt16(try u8()) << 8
    }

    mutating func u32() throws -> UInt32 {
        var v: UInt32 = 0
        for i in 0..<4 { v |= UInt32(try u8()) << UInt32(8 * i) }
        return v
    }
}
