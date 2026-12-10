import Foundation
import Testing
@testable import Separation

/// Нарезка и сложение с перекрытием — числа apply_model и спеки (§4.6, Example B).
struct ChunkPlanTests {
    @Test func htdemucsNumbers() {
        let plan = ChunkPlan(frames: 240 * 44_100)
        #expect(plan.segment == 343_980)
        #expect(plan.stride == 257_985)
        #expect(plan.count == 42)
        #expect(plan.offsets.count == 42)
        #expect(plan.offsets.last == 10_577_385)
        #expect(ChunkPlan(frames: 210 * 44_100).count == 36)
        #expect(ChunkPlan(frames: 0).offsets.isEmpty && ChunkPlan(frames: 0).count == 0)
        #expect(plan.finalizedBefore(chunk: 17) == 18 * 257_985)
    }

    @Test func shortLastChunkTakesCenteredContext() {
        let plan = ChunkPlan(frames: 600_000)
        #expect(plan.offsets == [0, 257_985, 515_970])
        #expect(plan.chunkLength(at: 0) == 343_980)
        #expect(plan.chunkLength(at: 515_970) == 84_030)
        // delta = 343 980 − 84 030 = 259 950 → окно начинается на 129 975 раньше смещения.
        let w = plan.inputWindow(at: 515_970)
        #expect(w.start == 515_970 - 129_975 && w.trimLeft == 129_975)
        #expect(plan.inputWindow(at: 0) == (start: 0, trimLeft: 0))
        // Трек короче куска: контекст по центру — нули с обеих сторон.
        let tiny = ChunkPlan(frames: 1_000)
        #expect(tiny.offsets == [0] && tiny.inputWindow(at: 0).start == -171_490)
    }

    @Test func triangleWeights() {
        let w = ChunkPlan(frames: 1, segment: 10).weights()
        #expect(w == [1, 2, 3, 4, 5, 5, 4, 3, 2, 1].map { Float($0) / 5 })
        let odd = ChunkPlan(frames: 1, segment: 7).weights()
        #expect(odd == [1, 2, 3, 4, 3, 2, 1].map { Float($0) / 4 })
        let real = ChunkPlan(frames: 1).weights()
        #expect(real.count == 343_980 && real[171_989] == 1 && real[171_990] == 1 && real[0] == 1 / Float(171_990))
    }

    /// Если каждый кусок — точный срез одного сигнала, Σ вес·x / Σ вес = x: обвязка ничего не искажает.
    @Test(arguments: [1, 7, 10, 25, 26, 33, 100, 101])
    func overlapAddOfConsistentChunksIsIdentity(frames: Int) {
        let plan = ChunkPlan(frames: frames, segment: 12)
        var rng = SplitMix(seed: UInt64(frames))
        let signal = (0..<(2 * frames)).map { _ in rng.nextFloat() }    // 2 канала планарно
        var ola = OverlapAdd(channels: 2, segment: plan.segment)
        var out = [Float](repeating: .nan, count: 2 * frames)
        let emit: (Int, Int, [Float]) -> Void = { start, count, planar in
            for c in 0..<2 { for i in 0..<count { out[c * frames + start + i] = planar[c * count + i] } }
        }
        let weights = plan.weights()
        for offset in plan.offsets {
            ola.advance(to: offset, emit: emit)
            let n = plan.chunkLength(at: offset)
            var chunk = [Float](repeating: 0, count: 2 * plan.segment)
            for c in 0..<2 { for i in 0..<n { chunk[c * plan.segment + i] = signal[c * frames + offset + i] } }
            chunk.withUnsafeBufferPointer { ola.add(planar: $0.baseAddress!, stride: plan.segment, length: n, weights: weights) }
        }
        ola.finish(end: frames, emit: emit)
        for i in 0..<(2 * frames) { #expect(abs(out[i] - signal[i]) < 1e-6) }
    }

    /// Потоковое сложение = прямой apply_model на целых массивах при разных выходах кусков.
    @Test func streamingMatchesDirectApplyModel() {
        let frames = 157
        let plan = ChunkPlan(frames: frames, segment: 40)
        var rng = SplitMix(seed: 9)
        let outputs = plan.offsets.map { _ in (0..<(3 * plan.segment)).map { _ in rng.nextFloat() } }
        let weights = plan.weights()

        // Прямо, как в demucs: out[..., off:off+seg] += w[:len]·chunk; out /= Σw.
        var direct = [Double](repeating: 0, count: 3 * frames), sum = [Double](repeating: 0, count: frames)
        for (k, offset) in plan.offsets.enumerated() {
            for i in 0..<plan.chunkLength(at: offset) {
                for c in 0..<3 { direct[c * frames + offset + i] += Double(weights[i] * outputs[k][c * plan.segment + i]) }
                sum[offset + i] += Double(weights[i])
            }
        }
        for c in 0..<3 { for i in 0..<frames { direct[c * frames + i] /= sum[i] } }

        var ola = OverlapAdd(channels: 3, segment: plan.segment)
        var streamed = [Float](repeating: .nan, count: 3 * frames)
        let emit: (Int, Int, [Float]) -> Void = { start, count, planar in
            for c in 0..<3 { for i in 0..<count { streamed[c * frames + start + i] = planar[c * count + i] } }
        }
        for (k, offset) in plan.offsets.enumerated() {
            ola.advance(to: offset, emit: emit)
            outputs[k].withUnsafeBufferPointer {
                ola.add(planar: $0.baseAddress!, stride: plan.segment, length: plan.chunkLength(at: offset), weights: weights)
            }
        }
        ola.finish(end: frames, emit: emit)
        for i in 0..<(3 * frames) { #expect(abs(Double(streamed[i]) - direct[i]) < 1e-5) }
    }
}
