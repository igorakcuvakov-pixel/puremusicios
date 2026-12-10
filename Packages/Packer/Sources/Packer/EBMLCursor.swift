/// Курсор по байтам EBML (Matroska/WebM). Держит массив и диапазон [pos, end), не копирует.
struct EBMLCursor {
    let bytes: [UInt8]
    var pos: Int
    let end: Int

    init(_ bytes: [UInt8], from: Int = 0, to: Int? = nil) {
        self.bytes = bytes
        self.pos = from
        self.end = to ?? bytes.count
    }

    var atEnd: Bool { pos >= end }

    /// ID вместе с маркерными битами — так их пишет спецификация Matroska (0x1A45DFA3).
    mutating func readID() throws -> UInt32 {
        guard pos < end else { throw PackError.malformedContainer("EBML: ID past end") }
        let length = bytes[pos].leadingZeroBitCount + 1
        guard length <= 4, pos + length <= end else { throw PackError.malformedContainer("EBML: bad ID at \(pos)") }
        var value: UInt32 = 0
        for i in 0..<length { value = value << 8 | UInt32(bytes[pos + i]) }
        pos += length
        return value
    }

    /// Размер — VINT без маркера. nil означает «неизвестный размер» (все биты значения единичные).
    mutating func readSize() throws -> Int? {
        guard pos < end else { throw PackError.malformedContainer("EBML: size past end") }
        let first = bytes[pos]
        let length = first.leadingZeroBitCount + 1
        guard length <= 8, pos + length <= end else { throw PackError.malformedContainer("EBML: bad size at \(pos)") }
        let mask: UInt8 = length == 8 ? 0 : 0xFF >> UInt8(length)
        var value = UInt64(first & mask)
        var allOnes = (first & mask) == mask
        for i in 1..<length {
            let b = bytes[pos + i]
            value = value << 8 | UInt64(b)
            allOnes = allOnes && b == 0xFF
        }
        pos += length
        if allOnes { return nil }
        guard value <= UInt64(Int32.max) else { throw PackError.malformedContainer("EBML: size too large") }
        return Int(value)
    }

    /// Конец дочернего элемента. Неизвестный размер или выход за родителя — ошибка.
    func childEnd(_ size: Int?, within parentEnd: Int) throws -> Int {
        guard let size else { throw PackError.malformedContainer("EBML: unknown size at \(pos)") }
        let e = pos + size
        guard e <= parentEnd else { throw PackError.malformedContainer("EBML: element overruns parent at \(pos)") }
        return e
    }

    mutating func uint(_ size: Int) throws -> UInt64 {
        guard size <= 8, pos + size <= end else { throw PackError.malformedContainer("EBML: bad uint") }
        var value: UInt64 = 0
        for i in 0..<size { value = value << 8 | UInt64(bytes[pos + i]) }
        pos += size
        return value
    }

    mutating func sint(_ size: Int) throws -> Int64 {
        let u = try uint(size)
        guard size > 0, size < 8 else { return Int64(bitPattern: u) }
        let shift = UInt64(64 - 8 * size)
        return Int64(bitPattern: u << shift) >> Int64(shift)
    }
}
