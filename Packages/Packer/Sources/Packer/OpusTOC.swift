import Foundation

/// Длительность пакета Opus по байту TOC (RFC 6716 §3.1).
public enum OpusTOC {
    /// Сэмплов 48 кГц в пакете.
    public static func samples(in packet: Data) throws -> Int {
        guard let toc = packet.first else { throw PackError.emptyPacket }
        let config = Int(toc >> 3)
        let frameSize: Int
        switch config {
        case 0...11: frameSize = [480, 960, 1920, 2880][config % 4]   // SILK: 10/20/40/60 мс
        case 12...15: frameSize = [480, 960][config % 2]              // Hybrid: 10/20 мс
        default: frameSize = [120, 240, 480, 960][config % 4]         // CELT: 2,5/5/10/20 мс
        }
        let frames: Int
        switch toc & 0x03 {
        case 0: frames = 1
        case 1, 2: frames = 2
        default:
            guard packet.count >= 2 else { throw PackError.malformedContainer("Opus: code 3 without frame count") }
            frames = Int(packet[packet.startIndex + 1] & 0x3F)
        }
        // RFC 6716 §3.2.5: M >= 1, суммарно не более 120 мс (5760 сэмплов).
        guard frames >= 1, frameSize * frames <= 5760 else {
            throw PackError.malformedContainer("Opus: invalid frame count")
        }
        return frameSize * frames
    }
}
