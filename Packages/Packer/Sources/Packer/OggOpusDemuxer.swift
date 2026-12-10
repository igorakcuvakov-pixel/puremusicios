import Foundation

/// Ogg-страницы (RFC 3533) → пакеты Opus (RFC 7845). Импорт файлов .opus.
/// Склеенный Ogg (новый BOS после EOS) отклоняется; выходное усиление OpusHead не применяется.
public enum OggOpusDemuxer {
    public static func demux(url: URL) throws -> OpusStream {
        try demux(data: Data(contentsOf: url, options: .mappedIfSafe))
    }

    public static func demux(data: Data) throws -> OpusStream {
        let b = [UInt8](data)
        var pos = 0
        var serial: UInt32?
        var partial: [UInt8] = []
        var packets: [[UInt8]] = []
        var lastGranule: Int64 = -1
        var nextSequence: UInt32?
        var lastPageIsEOS = false
        while pos < b.count {
            guard pos + 27 <= b.count, b[pos..<pos + 4].elementsEqual("OggS".utf8) else {
                throw PackError.malformedContainer("Ogg: no page sync at \(pos)")
            }
            let granule = Int64(bitPattern: le(b, pos + 6, 8))
            let pageSerial = UInt32(le(b, pos + 14, 4))
            let segments = Int(b[pos + 26])
            let lacingStart = pos + 27
            guard lacingStart + segments <= b.count else { throw PackError.malformedContainer("Ogg: truncated lacing") }
            let lacing = b[lacingStart..<lacingStart + segments]
            var cursor = lacingStart + segments
            let pageEnd = cursor + lacing.reduce(0) { $0 + Int($1) }
            guard pageEnd <= b.count else { throw PackError.malformedContainer("Ogg: truncated page") }
            // Склеенный (chained) Ogg: после конца нашего потока начинается следующий. Звенья после первого
            // молча потерялись бы — отказываем честно. Сгруппированный Ogg (чужой BOS до нашего EOS) — как раньше.
            if let serial, pageSerial != serial, b[pos + 5] & 0x02 != 0, lastPageIsEOS {
                throw PackError.unsupportedCodec("chained Ogg")
            }
            if serial == nil { serial = pageSerial }
            if pageSerial == serial {
                let pageSequence = UInt32(le(b, pos + 18, 4))
                if let expected = nextSequence, pageSequence != expected {
                    throw PackError.malformedContainer("Ogg: page sequence gap (\(expected) → \(pageSequence))")
                }
                nextSequence = pageSequence &+ 1
                let continued = b[pos + 5] & 0x01 != 0
                guard continued == !partial.isEmpty else {
                    throw PackError.malformedContainer("Ogg: continued-packet flag disagrees with data")
                }
                lastPageIsEOS = b[pos + 5] & 0x04 != 0
                for value in lacing {
                    partial.append(contentsOf: b[cursor..<cursor + Int(value)])
                    cursor += Int(value)
                    if value < 255 {
                        packets.append(partial)
                        partial.removeAll(keepingCapacity: true)
                    }
                }
                // −1: на странице не закончился ни один пакет.
                if granule != -1 { lastGranule = granule }
            }
            pos = pageEnd
        }
        guard partial.isEmpty else { throw PackError.malformedContainer("Ogg: truncated, dangling packet") }
        guard lastPageIsEOS else { throw PackError.malformedContainer("Ogg: truncated, no end-of-stream page") }
        guard let first = packets.first else { throw PackError.malformedContainer("Ogg: no packets") }
        let head = try OpusHead(parsing: Data(first))
        guard packets.count >= 3, packets[1].starts(with: "OpusTags".utf8) else {
            throw PackError.malformedContainer("Ogg: missing OpusTags or audio")
        }
        guard lastGranule >= 0 else { throw PackError.malformedContainer("Ogg: no granule position") }
        let audio = packets.dropFirst(2).map { Data($0) }
        let samples = try audio.map(OpusTOC.samples(in:))
        let remainder = max(0, samples.reduce(0, +) - Int(lastGranule))
        return OpusStream(head: head, packets: audio, samplesPerPacket: samples, remainderSamples: remainder)
    }

    private static func le(_ b: [UInt8], _ at: Int, _ count: Int) -> UInt64 {
        var value: UInt64 = 0
        for i in 0..<count { value |= UInt64(b[at + i]) << (8 * UInt64(i)) }
        return value
    }
}
