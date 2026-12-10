import Foundation

/// WebM (Matroska) → Opus-пакеты первой дорожки A_OPUS. Без перекодирования.
public enum WebMOpusDemuxer {
    enum ID {
        static let ebml: UInt32 = 0x1A45_DFA3
        static let segment: UInt32 = 0x1853_8067
        static let tracks: UInt32 = 0x1654_AE6B
        static let trackEntry: UInt32 = 0xAE
        static let trackNumber: UInt32 = 0xD7
        static let codecID: UInt32 = 0x86
        static let codecPrivate: UInt32 = 0x63A2
        static let cluster: UInt32 = 0x1F43_B675
        static let simpleBlock: UInt32 = 0xA3
        static let blockGroup: UInt32 = 0xA0
        static let block: UInt32 = 0xA1
        static let discardPadding: UInt32 = 0x75A2
        /// Элементы уровня 1. Ими заканчивается Cluster неизвестного размера.
        static let level1: Set<UInt32> = [
            0x114D_9B74, 0x1549_A966, tracks, cluster, 0x1C53_BB6B, 0x1254_C367, 0x1043_A770, 0x1941_A469,
        ]
    }

    struct State {
        var opusTrack: UInt64?
        var codecPrivate: [UInt8]?
        var packets: [Data] = []
        var remainderSamples = 0
    }

    /// Файл — кусками по 1 МБ через `WebMHeader` и `WebMBlockReader` (план 05 в плане 19): в памяти только пакеты,
    /// без копии всего файла в [UInt8]. Кластера нет вовсе — разбор целиком (честные ошибки прежнего пути).
    public static func demux(url: URL) throws -> OpusStream {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let chunk = 1_024 * 1_024
        var head: [UInt8] = []
        var parsed: WebMHeader?
        while parsed == nil {
            guard let more = try handle.read(upToCount: chunk), !more.isEmpty else {
                return try demux(data: Data(head))          // весь файл уже в head: кластеров нет
            }
            head += more
            parsed = try WebMHeader.parse(head)
        }
        guard let header = parsed else { throw PackError.noOpusTrack }
        head = []
        var reader = WebMBlockReader(header: header, at: header.firstCluster)
        var packets: [Data] = []
        var remainder = 0
        while !reader.isAtEnd {
            try handle.seek(toOffset: UInt64(reader.position))
            let bytes = [UInt8](try handle.read(upToCount: chunk) ?? Data())
            let before = reader.position
            for p in try reader.read(bytes) {
                packets.append(p.data)
                if p.discardPaddingNs > 0 {
                    let padding = Int((Double(p.discardPaddingNs) * 48_000 / 1_000_000_000).rounded())
                    remainder += min(padding, try OpusTOC.samples(in: p.data))   // не больше самого блока
                }
            }
            guard reader.position == before else { continue }
            if bytes.count >= chunk { throw PackError.malformedContainer("WebM: element over 1 MB at \(before)") }
            if header.segmentEnd != nil { throw PackError.malformedContainer("WebM: truncated segment") }
            break                                                // Segment неизвестного размера кончился с файлом
        }
        guard !packets.isEmpty else { throw PackError.malformedContainer("WebM: no Opus packets") }
        return OpusStream(head: header.head, packets: packets,
                          samplesPerPacket: try packets.map(OpusTOC.samples(in:)), remainderSamples: remainder)
    }

    public static func demux(data: Data) throws -> OpusStream {
        let bytes = [UInt8](data)
        var c = EBMLCursor(bytes)
        guard bytes.count >= 4, try c.readID() == ID.ebml else {
            throw PackError.malformedContainer("WebM: no EBML header")
        }
        c.pos = 0
        var state = State()
        while !c.atEnd {
            let id = try c.readID()
            let size = try c.readSize()
            if id == ID.segment {
                let segmentEnd = size.map { c.pos + $0 } ?? c.end
                guard segmentEnd <= c.end else { throw PackError.malformedContainer("WebM: truncated segment") }
                try parseSegment(&c, end: segmentEnd, &state)
            } else {
                c.pos = try c.childEnd(size, within: c.end)
            }
        }
        guard state.opusTrack != nil, let codecPrivate = state.codecPrivate else { throw PackError.noOpusTrack }
        guard !state.packets.isEmpty else { throw PackError.malformedContainer("WebM: no Opus packets") }
        let head = try OpusHead(parsing: Data(codecPrivate))
        let samples = try state.packets.map(OpusTOC.samples(in:))
        return OpusStream(head: head, packets: state.packets, samplesPerPacket: samples,
                          remainderSamples: state.remainderSamples)
    }

    static func parseSegment(_ c: inout EBMLCursor, end: Int, _ s: inout State) throws {
        while c.pos < end {
            let id = try c.readID()
            let size = try c.readSize()
            switch id {
            case ID.tracks:
                let e = try c.childEnd(size, within: end)
                try parseTracks(EBMLCursor(c.bytes, from: c.pos, to: e), &s)
                c.pos = e
            case ID.cluster:
                if size != nil {
                    let e = try c.childEnd(size, within: end)
                    var sub = EBMLCursor(c.bytes, from: c.pos, to: e)
                    try parseCluster(&sub, knownSize: true, &s)
                    c.pos = e
                } else {
                    var sub = EBMLCursor(c.bytes, from: c.pos, to: end)
                    try parseCluster(&sub, knownSize: false, &s)
                    c.pos = sub.pos
                }
            default:
                c.pos = try c.childEnd(size, within: end)
            }
        }
    }

    static func parseTracks(_ cursor: EBMLCursor, _ s: inout State) throws {
        var c = cursor
        while !c.atEnd {
            let id = try c.readID()
            let size = try c.readSize()
            let e = try c.childEnd(size, within: c.end)
            if id == ID.trackEntry {
                var t = EBMLCursor(c.bytes, from: c.pos, to: e)
                var number: UInt64?
                var codec = ""
                var codecPrivate: [UInt8]?
                while !t.atEnd {
                    let tid = try t.readID()
                    let tsize = try t.readSize()
                    let te = try t.childEnd(tsize, within: t.end)
                    switch tid {
                    case ID.trackNumber:
                        let n = te - t.pos
                        number = try t.uint(n)
                    case ID.codecID:
                        codec = String(decoding: t.bytes[t.pos..<te].prefix { $0 != 0 }, as: UTF8.self)
                    case ID.codecPrivate:
                        codecPrivate = Array(t.bytes[t.pos..<te])
                    default:
                        break
                    }
                    t.pos = te
                }
                if codec == "A_OPUS", s.opusTrack == nil, let number, let codecPrivate {
                    s.opusTrack = number
                    s.codecPrivate = codecPrivate
                }
            }
            c.pos = e
        }
    }

    static func parseCluster(_ c: inout EBMLCursor, knownSize: Bool, _ s: inout State) throws {
        while !c.atEnd {
            let start = c.pos
            let id = try c.readID()
            if !knownSize, ID.level1.contains(id) {
                c.pos = start
                return
            }
            let size = try c.readSize()
            let e = try c.childEnd(size, within: c.end)
            switch id {
            case ID.simpleBlock:
                try addBlock(c.bytes, from: c.pos, to: e, discardPaddingNs: 0, &s)
            case ID.blockGroup:
                var g = EBMLCursor(c.bytes, from: c.pos, to: e)
                var block: Range<Int>?
                var padding: Int64 = 0
                while !g.atEnd {
                    let gid = try g.readID()
                    let gsize = try g.readSize()
                    let ge = try g.childEnd(gsize, within: g.end)
                    if gid == ID.block { block = g.pos..<ge }
                    if gid == ID.discardPadding {
                        let n = ge - g.pos
                        padding = try g.sint(n)
                    }
                    g.pos = ge
                }
                if let block {
                    try addBlock(c.bytes, from: block.lowerBound, to: block.upperBound, discardPaddingNs: padding, &s)
                }
            default:
                break
            }
            c.pos = e
        }
    }

    /// Тело блока: VINT номера дорожки, таймкод int16, флаги, данные кадра.
    static func addBlock(_ bytes: [UInt8], from start: Int, to end: Int, discardPaddingNs: Int64, _ s: inout State) throws {
        var b = EBMLCursor(bytes, from: start, to: end)
        guard let track = try b.readSize() else { throw PackError.malformedContainer("WebM: bad block track") }
        guard b.pos + 3 <= end else { throw PackError.malformedContainer("WebM: short block") }
        guard UInt64(track) == s.opusTrack else { return }
        let flags = bytes[b.pos + 2]
        guard flags & 0x06 == 0 else { throw PackError.unsupportedLacing }
        let packet = Data(bytes[(b.pos + 3)..<end])
        s.packets.append(packet)
        if discardPaddingNs > 0 {
            let padding = Int((Double(discardPaddingNs) * 48_000 / 1_000_000_000).rounded())
            s.remainderSamples += min(padding, try OpusTOC.samples(in: packet))   // не больше самого блока
        }
    }
}
