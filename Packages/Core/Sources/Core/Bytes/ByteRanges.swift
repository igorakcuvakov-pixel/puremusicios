import Foundation

/// Скачанные куски файла: отсортированные непересекающиеся полуинтервалы, соседние слиты.
public struct ByteRanges: Codable, Sendable, Equatable {
    public private(set) var ranges: [Range<Int64>]

    public init(_ ranges: [Range<Int64>] = []) {
        self.ranges = []
        for r in ranges { insert(r) }
    }

    public mutating func insert(_ r: Range<Int64>) {
        guard !r.isEmpty else { return }
        var lower = r.lowerBound
        var upper = r.upperBound
        var result: [Range<Int64>] = []
        result.reserveCapacity(ranges.count + 1)
        var placed = false
        for x in ranges {
            if x.upperBound < lower {
                result.append(x)
            } else if x.lowerBound > upper {
                if !placed {
                    result.append(lower..<upper)
                    placed = true
                }
                result.append(x)
            } else {
                lower = min(lower, x.lowerBound)
                upper = max(upper, x.upperBound)
            }
        }
        if !placed { result.append(lower..<upper) }
        ranges = result
    }

    /// Сколько байт подряд есть с offset (0 — offset не скачан).
    public func contiguous(from offset: Int64) -> Int64 {
        guard let r = ranges.first(where: { $0.lowerBound <= offset && offset < $0.upperBound }) else { return 0 }
        return r.upperBound - offset
    }

    public func contains(_ r: Range<Int64>) -> Bool {
        r.isEmpty || contiguous(from: r.lowerBound) >= r.upperBound - r.lowerBound
    }

    /// Первая дыра в [from, end): от первого нескачанного байта до начала следующего куска (или end). nil — всё есть.
    public func gap(from: Int64, end: Int64) -> Range<Int64>? {
        var p = from
        for x in ranges where x.upperBound > p {
            if x.lowerBound > p { break }
            p = x.upperBound
        }
        guard p < end else { return nil }
        let next = ranges.first(where: { $0.lowerBound > p })?.lowerBound ?? end
        return p..<min(next, end)
    }

    /// Всего скачано байт.
    public var count: Int64 { ranges.reduce(0) { $0 + ($1.upperBound - $1.lowerBound) } }

    public func isComplete(length: Int64) -> Bool { length > 0 && gap(from: 0, end: length) == nil }
}
