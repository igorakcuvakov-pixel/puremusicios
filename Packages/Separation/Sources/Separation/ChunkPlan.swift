import Foundation

/// Нарезка как `demucs.apply.apply_model(split=True, overlap=0.25, transition_power=1, shifts=0)`:
/// - куски длины `segment` со смещениями `0, stride, 2·stride, … < frames`, `stride = Int(0,75·segment)`;
/// - вход куска — `TensorChunk(mix, offset, length).padded(segment)`: короткий последний кусок берёт контекст
///   по центру (часть звука до смещения) и нули за концом трека; выход обрезается по центру обратно (`center_trim`);
/// - вес — треугольник `1…segment/2, …1`, делённый на максимум; итог = Σ вес·выход / Σ вес.
public struct ChunkPlan: Sendable, Equatable {
    public let frames: Int
    public let segment: Int
    public let stride: Int

    /// Сегмент HTDemucs v4: `int(7,8 с · 44 100)`.
    public static let htdemucsSegment = 343_980

    public init(frames: Int, segment: Int = ChunkPlan.htdemucsSegment, overlap: Double = 0.25) {
        precondition(segment > 1 && overlap >= 0 && overlap < 1)
        self.frames = frames
        self.segment = segment
        stride = Int((1 - overlap) * Double(segment))
    }

    /// Смещения кусков; пусто для пустого трека.
    public var offsets: [Int] { Array(Swift.stride(from: 0, to: frames, by: stride)) }

    public var count: Int { frames <= 0 ? 0 : (frames + stride - 1) / stride }

    /// Длина полезной части куска (последний короче).
    public func chunkLength(at offset: Int) -> Int { min(segment, frames - offset) }

    /// Окно входа модели `[start, start + segment)` в кадрах трека (может выходить за края — там нули)
    /// и сколько кадров срезать слева с выхода модели.
    public func inputWindow(at offset: Int) -> (start: Int, trimLeft: Int) {
        let delta = segment - chunkLength(at: offset)
        return (offset - delta / 2, delta / 2)
    }

    /// Кадры `< finalizedBefore(k)` больше не меняются после куска `k`: следующий кусок начинается там.
    public func finalizedBefore(chunk k: Int) -> Int { min(frames, (k + 1) * stride) }

    /// Треугольный вес `segment` точек, как в apply_model (float32, деление на максимум).
    public func weights() -> [Float] {
        let half = segment / 2
        let peak = Float(max(half, segment - half))
        return (0..<segment).map { i in i < half ? Float(i + 1) / peak : Float(segment - i) / peak }
    }
}
