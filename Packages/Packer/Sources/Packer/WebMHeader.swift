import Foundation

extension WebMOpusDemuxer.ID {
    static let info: UInt32 = 0x1549_A966
    static let timecodeScale: UInt32 = 0x2A_D7B1
    static let duration: UInt32 = 0x4489
    static let cues: UInt32 = 0x1C53_BB6B
    static let cuePoint: UInt32 = 0xBB
    static let cueTime: UInt32 = 0xB3
    static let cueTrackPositions: UInt32 = 0xB7
    static let cueClusterPosition: UInt32 = 0xF1
    static let timecode: UInt32 = 0xE7
}

/// Голова WebM-потока: всё до первого Cluster — Info (масштаб, длительность), Tracks (Opus) и Cues, если они там.
/// У DASH-WebM YouTube голова ≈ 1,3 КБ в начале файла (initRange + indexRange, проверено 2026-12-06 на двух видео).
public struct WebMHeader: Sendable, Equatable {
    public struct Cue: Sendable, Equatable {
        public let timeNs: Int64
        /// Абсолютное смещение Cluster в файле.
        public let offset: Int64

        public init(timeNs: Int64, offset: Int64) {
            self.timeNs = timeNs
            self.offset = offset
        }
    }

    public let head: OpusHead
    public let trackNumber: UInt64
    public let timecodeScaleNs: Int64
    public let durationSeconds: Double
    /// Начало данных Segment (абсолютное): от него считаются позиции Cues.
    public let segmentStart: Int64
    /// Конец Segment (абсолютный); nil — размер неизвестен.
    public let segmentEnd: Int64?
    /// Первый Cluster (абсолютное смещение его ID).
    public let firstCluster: Int64
    /// По возрастанию времени; пусто — в голове Cues нет (ffmpeg кладёт их в конец): перемотка — от первого кластера.
    public let cues: [Cue]

    /// Кадры трека 48 кГц: Duration без preSkip; хвост DiscardPadding дополняется тишиной (решение 11).
    public var frames: Int64 { max(0, Int64((durationSeconds * 48_000).rounded()) - Int64(head.preSkip)) }

    /// Наносекунды сэмпла 48 кГц шкалы пакетов (с preSkip): 10⁹ / 48 000 = 62 500 / 3.
    static func ns(_ sample: Int64) -> Int64 { sample * 62_500 / 3 }

    /// Кластер, с которого декодировать, чтобы дойти до сэмпла sample (шкала пакетов): последний Cue не позже него.
    public func cue(forSample sample: Int64) -> Cue {
        let t = Self.ns(max(0, sample))
        return cues.last { $0.timeNs <= t } ?? Cue(timeNs: 0, offset: firstCluster)
    }

    /// Примерный байт сэмпла: линейно между соседними Cues, после последнего — к концу файла. Для «скачано ли на N
    /// секунд вперёд»; точность — кластер, запас добавляет вызывающий.
    public func byteOffset(forSample sample: Int64, fileLength: Int64) -> Int64 {
        let t = Self.ns(max(0, sample))
        let end = Cue(timeNs: Int64(durationSeconds * 1e9), offset: segmentEnd.map { min($0, fileLength) } ?? fileLength)
        let points = (cues.isEmpty ? [Cue(timeNs: 0, offset: firstCluster)] : cues) + [end]
        guard let i = points.lastIndex(where: { $0.timeNs <= t }) else { return firstCluster }
        guard i + 1 < points.count else { return end.offset }
        let a = points[i], b = points[i + 1]
        guard b.timeNs > a.timeNs else { return b.offset }
        return a.offset + Int64(Double(b.offset - a.offset) * Double(t - a.timeNs) / Double(b.timeNs - a.timeNs))
    }

    /// Разбор головы. nil — байт пока мало (голова не вся); ошибка — не WebM или до первого кластера нет Info/Opus.
    public static func parse(_ bytes: [UInt8]) throws -> WebMHeader? {
        typealias ID = WebMOpusDemuxer.ID
        var c = EBMLCursor(bytes)
        guard let ebml = try element(&c) else { return nil }
        guard ebml.id == ID.ebml, let ebmlSize = ebml.size else {
            throw PackError.malformedContainer("WebM: no EBML header")
        }
        c.pos += ebmlSize
        guard let segment = try element(&c) else { return nil }
        guard segment.id == ID.segment else { throw PackError.malformedContainer("WebM: no Segment") }
        let segmentStart = c.pos
        let segmentEnd = segment.size.map { Int64(segmentStart + $0) }
        var scale: Int64 = 1_000_000
        var duration: Double?
        var tracks = WebMOpusDemuxer.State()
        var rawCues: [(time: UInt64, position: UInt64)] = []
        while true {
            let start = c.pos
            guard let e = try element(&c) else { return nil }
            if e.id == ID.cluster {
                guard let number = tracks.opusTrack, let codecPrivate = tracks.codecPrivate else { throw PackError.noOpusTrack }
                guard let duration else { throw PackError.malformedContainer("WebM: no Duration") }
                let cues = rawCues.map {
                    Cue(timeNs: Int64($0.time) * scale, offset: Int64(segmentStart) + Int64($0.position))
                }
                return WebMHeader(head: try OpusHead(parsing: Data(codecPrivate)), trackNumber: number,
                                  timecodeScaleNs: scale, durationSeconds: duration * Double(scale) / 1e9,
                                  segmentStart: Int64(segmentStart), segmentEnd: segmentEnd,
                                  firstCluster: Int64(start), cues: cues.sorted { $0.timeNs < $1.timeNs })
            }
            guard let size = e.size else { throw PackError.malformedContainer("WebM: unknown size at \(start)") }
            let end = c.pos + size
            if e.id == ID.info || e.id == ID.tracks || e.id == ID.cues {
                guard end <= bytes.count else { return nil }
                let body = EBMLCursor(bytes, from: c.pos, to: end)
                if e.id == ID.info {
                    try parseInfo(body, scale: &scale, duration: &duration)
                } else if e.id == ID.tracks {
                    try WebMOpusDemuxer.parseTracks(body, &tracks)
                } else {
                    rawCues = try parseCues(body)
                }
            }
            c.pos = end   // SeekHead, Void, Tags… — тело не нужно (может уйти за конец байт: тогда nil выше)
        }
    }

    /// ID и размер элемента с c.pos. nil — байт не хватило даже на них.
    static func element(_ c: inout EBMLCursor) throws -> (id: UInt32, size: Int?)? {
        let p = c.pos
        guard p < c.bytes.count else { return nil }
        let idLength = c.bytes[p].leadingZeroBitCount + 1
        guard idLength <= 4 else { throw PackError.malformedContainer("EBML: bad ID at \(p)") }
        guard p + idLength < c.bytes.count else { return nil }
        let sizeLength = c.bytes[p + idLength].leadingZeroBitCount + 1
        guard sizeLength <= 8 else { throw PackError.malformedContainer("EBML: bad size at \(p)") }
        guard p + idLength + sizeLength <= c.bytes.count else { return nil }
        let id = try c.readID()
        let size = try c.readSize()
        return (id, size)
    }

    static func parseInfo(_ cursor: EBMLCursor, scale: inout Int64, duration: inout Double?) throws {
        var c = cursor
        while !c.atEnd {
            let id = try c.readID()
            let size = try c.readSize()
            let end = try c.childEnd(size, within: c.end)
            let n = end - c.pos
            if id == WebMOpusDemuxer.ID.timecodeScale {
                scale = Int64(try c.uint(n))
            } else if id == WebMOpusDemuxer.ID.duration {
                let bits = try c.uint(n)
                switch n {
                case 4: duration = Double(Float(bitPattern: UInt32(truncatingIfNeeded: bits)))
                case 8: duration = Double(bitPattern: bits)
                default: throw PackError.malformedContainer("WebM: Duration of \(n) bytes")
                }
            }
            c.pos = end
        }
    }

    /// CuePoint → (CueTime в единицах масштаба, CueClusterPosition относительно данных Segment).
    static func parseCues(_ cursor: EBMLCursor) throws -> [(time: UInt64, position: UInt64)] {
        typealias ID = WebMOpusDemuxer.ID
        var c = cursor
        var out: [(time: UInt64, position: UInt64)] = []
        while !c.atEnd {
            let id = try c.readID()
            let size = try c.readSize()
            let end = try c.childEnd(size, within: c.end)
            if id == ID.cuePoint {
                var p = EBMLCursor(c.bytes, from: c.pos, to: end)
                var time: UInt64?
                var position: UInt64?
                while !p.atEnd {
                    let pid = try p.readID()
                    let psize = try p.readSize()
                    let pend = try p.childEnd(psize, within: p.end)
                    if pid == ID.cueTime { time = try p.uint(pend - p.pos) }
                    if pid == ID.cueTrackPositions, position == nil {
                        var t = EBMLCursor(p.bytes, from: p.pos, to: pend)
                        while !t.atEnd {
                            let tid = try t.readID()
                            let tsize = try t.readSize()
                            let tend = try t.childEnd(tsize, within: t.end)
                            if tid == ID.cueClusterPosition { position = try t.uint(tend - t.pos) }
                            t.pos = tend
                        }
                    }
                    p.pos = pend
                }
                if let time, let position { out.append((time, position)) }
            }
            c.pos = end
        }
        return out
    }
}
