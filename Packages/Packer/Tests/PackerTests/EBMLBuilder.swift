import Foundation

/// Минимальный писатель WebM для синтетических тестов.
enum EBML {
    static func id(_ value: UInt32) -> [UInt8] {
        var out: [UInt8] = []
        var x = value
        repeat {
            out.insert(UInt8(x & 0xFF), at: 0)
            x >>= 8
        } while x > 0
        return out
    }

    /// Размер всегда 8 байт: 0x01 + 7 байт значения.
    static func size(_ n: Int) -> [UInt8] {
        [0x01] + (0..<7).reversed().map { UInt8((n >> (8 * $0)) & 0xFF) }
    }

    static let unknownSize: [UInt8] = [0x01] + Array(repeating: 0xFF, count: 7)

    static func element(_ id: UInt32, _ payload: [UInt8]) -> [UInt8] {
        self.id(id) + size(payload.count) + payload
    }

    static func uint(_ v: UInt64) -> [UInt8] {
        (0..<8).reversed().map { UInt8((v >> (8 * UInt64($0))) & 0xFF) }
    }

    static func sint(_ v: Int64) -> [UInt8] { uint(UInt64(bitPattern: v)) }

    /// Тело блока трека 1: VINT 0x81, таймкод 0, флаги, пакет.
    static func blockPayload(_ packet: [UInt8], flags: UInt8) -> [UInt8] {
        [0x81, 0x00, 0x00, flags] + packet
    }

    static func simpleBlock(_ packet: [UInt8], flags: UInt8 = 0x80) -> [UInt8] {
        element(0xA3, blockPayload(packet, flags: flags))
    }

    static func blockGroup(_ packet: [UInt8], discardPaddingNs: Int64) -> [UInt8] {
        element(0xA0, element(0xA1, blockPayload(packet, flags: 0x00)) + element(0x75A2, sint(discardPaddingNs)))
    }

    static func webm(codec: String = "A_OPUS", head: [UInt8] = opusHeadBytes(),
                     clusterBody: [UInt8], unknownSizeCluster: Bool = false) -> Data {
        let header = element(0x1A45_DFA3, element(0x4282, Array("webm".utf8)))
        let entry = element(0xAE, element(0xD7, uint(1)) + element(0x86, Array(codec.utf8)) + element(0x63A2, head))
        let tracks = element(0x1654_AE6B, entry)
        let cluster = unknownSizeCluster
            ? id(0x1F43_B675) + unknownSize + clusterBody
            : element(0x1F43_B675, clusterBody)
        return Data(header + element(0x1853_8067, tracks + cluster))
    }
}
