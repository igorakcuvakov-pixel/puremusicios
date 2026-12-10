import Foundation

/// Пакет Opus из блока WebM: время блока от начала сегмента (нс), данные, DiscardPadding (нс; 0 — нет).
public struct WebMPacket: Sendable, Equatable {
    public let timeNs: Int64
    public let data: Data
    public let discardPaddingNs: Int64
}

/// Блоки дорожки Opus подряд с кластера: читает байты файла с `position` по мере прихода. Возвращает пакеты целых
/// элементов и сдвигает `position` за последний целый; на неполном блоке останавливается, не сдвигаясь. Прочие
/// элементы (Cues, Tags, Void, CRC…) пропускает по размеру, не дожидаясь их тела.
public struct WebMBlockReader: Sendable {
    public private(set) var position: Int64
    let trackNumber: UInt64
    let scaleNs: Int64
    let segmentEnd: Int64?
    private var inCluster = false
    /// Конец текущего кластера (абсолютный); nil — неизвестный размер (кончится следующим элементом уровня 1).
    private var clusterEnd: Int64?
    private var clusterTime: Int64 = 0

    /// offset — начало Cluster (его ID): `WebMHeader.firstCluster` или `cue(forSample:).offset`.
    public init(header: WebMHeader, at offset: Int64) {
        position = offset
        trackNumber = header.trackNumber
        scaleNs = header.timecodeScaleNs
        segmentEnd = header.segmentEnd
    }

    /// Дальше Segment читать нечего.
    public var isAtEnd: Bool { segmentEnd.map { position >= $0 } ?? false }

    /// bytes — файл с `position`, сколько есть подряд.
    public mutating func read(_ bytes: [UInt8]) throws -> [WebMPacket] {
        typealias ID = WebMOpusDemuxer.ID
        var packets: [WebMPacket] = []
        var c = EBMLCursor(bytes)
        let base = position
        defer { position = base + Int64(c.pos) }
        while !(segmentEnd.map { base + Int64(c.pos) >= $0 } ?? false) {
            if inCluster, let end = clusterEnd, base + Int64(c.pos) >= end { inCluster = false }
            let start = c.pos
            guard let e = try WebMHeader.element(&c) else { break }
            if e.id == ID.cluster {
                inCluster = true
                clusterEnd = e.size.map { base + Int64(c.pos + $0) }
                clusterTime = 0
                continue                                   // вход в кластер: дальше — его дети
            }
            if inCluster, clusterEnd == nil, ID.level1.contains(e.id) { inCluster = false }
            guard let size = e.size else {
                throw PackError.malformedContainer("WebM: unknown size at \(base + Int64(start))")
            }
            let end = c.pos + size
            if inCluster, e.id == ID.timecode || e.id == ID.simpleBlock || e.id == ID.blockGroup {
                guard end <= bytes.count else {
                    c.pos = start                          // блок ещё не весь — ждать байт
                    break
                }
                if e.id == ID.timecode {
                    var t = EBMLCursor(bytes, from: c.pos, to: end)
                    clusterTime = Int64(try t.uint(size))
                } else if e.id == ID.simpleBlock {
                    if let p = try packet(bytes, c.pos..<end, paddingNs: 0) { packets.append(p) }
                } else if let p = try group(bytes, c.pos..<end) {
                    packets.append(p)
                }
            }
            c.pos = end
        }
        return packets
    }

    /// Тело блока: VINT дорожки, таймкод int16 (относительно кластера), флаги, кадр. Чужая дорожка — nil.
    private func packet(_ bytes: [UInt8], _ r: Range<Int>, paddingNs: Int64) throws -> WebMPacket? {
        var b = EBMLCursor(bytes, from: r.lowerBound, to: r.upperBound)
        guard let track = try b.readSize() else { throw PackError.malformedContainer("WebM: bad block track") }
        guard b.pos + 3 < r.upperBound else { throw PackError.malformedContainer("WebM: short block") }
        guard UInt64(track) == trackNumber else { return nil }
        let relative = Int64(Int16(bitPattern: UInt16(bytes[b.pos]) << 8 | UInt16(bytes[b.pos + 1])))
        guard bytes[b.pos + 2] & 0x06 == 0 else { throw PackError.unsupportedLacing }
        return WebMPacket(timeNs: (clusterTime + relative) * scaleNs, data: Data(bytes[(b.pos + 3)..<r.upperBound]),
                          discardPaddingNs: paddingNs)
    }

    private func group(_ bytes: [UInt8], _ r: Range<Int>) throws -> WebMPacket? {
        typealias ID = WebMOpusDemuxer.ID
        var g = EBMLCursor(bytes, from: r.lowerBound, to: r.upperBound)
        var block: Range<Int>?
        var padding: Int64 = 0
        while !g.atEnd {
            let id = try g.readID()
            let size = try g.readSize()
            let end = try g.childEnd(size, within: g.end)
            if id == ID.block { block = g.pos..<end }
            if id == ID.discardPadding { padding = try g.sint(end - g.pos) }
            g.pos = end
        }
        guard let block else { return nil }
        return try packet(bytes, block, paddingNs: padding)
    }
}
