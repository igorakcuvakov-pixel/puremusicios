import Accelerate
import Foundation

/// Потоковое сложение с перекрытием для `apply_model`: в памяти только окно `[base, base + segment)` по всем
/// каналам выхода (4 стема × 2 = 8), а не весь трек. Кадры до смещения следующего куска готовы — их отдаёт `advance`.
struct OverlapAdd {
    let channels: Int
    let segment: Int
    private(set) var base = 0
    private var acc: [Float]       // [канал][segment]
    private var weightSum: [Float] // [segment]

    init(channels: Int, segment: Int) {
        self.channels = channels
        self.segment = segment
        acc = [Float](repeating: 0, count: channels * segment)
        weightSum = [Float](repeating: 0, count: segment)
    }

    /// Готовые кадры `[base, offset)` (Σ вес·выход / Σ вес) — в `emit` планарно `[канал][count]`; окно сдвигается.
    mutating func advance(to offset: Int, emit: (_ start: Int, _ count: Int, _ planar: [Float]) throws -> Void) rethrows {
        precondition(offset >= base && offset - base <= segment, "куски идут по порядку и перекрываются")
        let count = offset - base
        guard count > 0 else { return }
        try emit(base, count, normalized(count: count))
        let keep = segment - count
        acc.withUnsafeMutableBufferPointer { a in
            for c in 0..<channels {
                let row = a.baseAddress! + c * segment
                if keep > 0 { row.update(from: row + count, count: keep) }
                (row + keep).update(repeating: 0, count: count)
            }
        }
        weightSum.withUnsafeMutableBufferPointer { w in
            let row = w.baseAddress!
            if keep > 0 { row.update(from: row + count, count: keep) }
            (row + keep).update(repeating: 0, count: count)
        }
        base = offset
    }

    /// Добавить выход куска, начинающегося в `base`: `planar` — `[канал][stride]`, берутся первые `length` кадров
    /// каждого канала; вес — `weights[0..<length]` (как `weight[:chunk_length]` в apply_model).
    mutating func add(planar: UnsafePointer<Float>, stride: Int, length: Int, weights: [Float]) {
        precondition(length <= segment && weights.count >= length)
        weights.withUnsafeBufferPointer { w in
            acc.withUnsafeMutableBufferPointer { a in
                for c in 0..<channels {
                    // acc += w · x
                    vDSP_vma(planar + c * stride, 1, w.baseAddress!, 1, a.baseAddress! + c * segment, 1,
                             a.baseAddress! + c * segment, 1, vDSP_Length(length))
                }
            }
            weightSum.withUnsafeMutableBufferPointer { s in
                vDSP_vadd(s.baseAddress!, 1, w.baseAddress!, 1, s.baseAddress!, 1, vDSP_Length(length))
            }
        }
    }

    /// Последние кадры `[base, end)`.
    mutating func finish(end: Int, emit: (_ start: Int, _ count: Int, _ planar: [Float]) throws -> Void) rethrows {
        try advance(to: end, emit: emit)
    }

    private func normalized(count: Int) -> [Float] {
        var out = [Float](repeating: 0, count: channels * count)
        out.withUnsafeMutableBufferPointer { o in
            acc.withUnsafeBufferPointer { a in
                weightSum.withUnsafeBufferPointer { w in
                    for c in 0..<channels {
                        vDSP_vdiv(w.baseAddress!, 1, a.baseAddress! + c * segment, 1,
                                  o.baseAddress! + c * count, 1, vDSP_Length(count))
                    }
                }
            }
        }
        return out
    }
}
