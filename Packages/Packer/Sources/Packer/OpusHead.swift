import Foundation

/// Заголовок потока Opus (RFC 7845 §5.1). В WebM это CodecPrivate, в Ogg — первый пакет.
public struct OpusHead: Equatable, Sendable {
    public let channels: Int
    /// Сколько сэмплов 48 кГц выбросить в начале (задержка кодера).
    public let preSkip: Int
    public let inputSampleRate: Int
    public let outputGainQ8: Int16
    public let mappingFamily: Int
    /// Исходные байты, без изменений: могут понадобиться как magic cookie в CAF.
    public let raw: Data

    public init(parsing data: Data) throws {
        let b = [UInt8](data)
        guard b.count >= 19, b[0..<8].elementsEqual("OpusHead".utf8), b[8] & 0xF0 == 0 else {
            throw PackError.badOpusHead
        }
        let channels = Int(b[9])
        guard channels == 1 || channels == 2 else { throw PackError.unsupportedChannels(channels) }
        let family = Int(b[18])
        guard family == 0 else { throw PackError.malformedContainer("OpusHead: mapping family \(family)") }
        self.channels = channels
        preSkip = Int(UInt16(b[10]) | UInt16(b[11]) << 8)
        inputSampleRate = Int(UInt32(b[12]) | UInt32(b[13]) << 8 | UInt32(b[14]) << 16 | UInt32(b[15]) << 24)
        outputGainQ8 = Int16(bitPattern: UInt16(b[16]) | UInt16(b[17]) << 8)
        mappingFamily = family
        raw = Data(b)
    }
}
