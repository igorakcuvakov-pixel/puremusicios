import Accelerate
import CoreML
import Foundation

/// Разделитель одного куска фиксированной длины. Реальный — HTDemucs; в тестах — заглушки.
protocol SegmentSeparating: AnyObject, Sendable {
    /// Длина куска в кадрах.
    var segment: Int { get }
    /// `mix` — планарно `[2][segment]` (уже нормализован, как в demucs.api); результат — `[4 стема][2][segment]`.
    func separate(mix: [Float]) async throws -> [Float]
}

/// HTDemucs v4 на Core ML: STFT (vDSP) → нейросеть → ISTFT (vDSP) + временная ветка — ровно `HTDemucs.forward`.
final class HTDemucsModel: SegmentSeparating, @unchecked Sendable {   // MLModel потокобезопасен для prediction
    let segment = ModelStore.segment
    private let model: MLModel
    private let stft = DemucsSTFT(nfft: ModelStore.nfft, hop: ModelStore.hop, length: ModelStore.segment)

    init(model: MLModel) {
        self.model = model
    }

    func separate(mix: [Float]) async throws -> [Float] {
        precondition(mix.count == 2 * segment)
        let bins = stft.bins, frames = stft.frames, plane = bins * frames
        let mixArray: MLMultiArray
        let specArray: MLMultiArray
        do {
            mixArray = try MLMultiArray(shape: [1, 2, NSNumber(value: segment)], dataType: .float32)
            specArray = try MLMultiArray(shape: [1, 4, NSNumber(value: bins), NSNumber(value: frames)],
                                         dataType: .float32)
        } catch {
            throw SeparationError.inferenceFailed("буфер входа: \(error.localizedDescription)")
        }
        mixArray.withUnsafeMutableBufferPointer(ofType: Float.self) { dst, _ in
            _ = mix.withUnsafeBufferPointer { dst.update(fromContentsOf: $0) }
        }
        // Каналы спектра: L.re, L.im, R.re, R.im (view_as_real → permute → reshape в _magnitude).
        specArray.withUnsafeMutableBufferPointer(ofType: Float.self) { dst, _ in
            mix.withUnsafeBufferPointer { src in
                for c in 0..<2 {
                    stft.forward(src.baseAddress! + c * segment,
                                 re: dst.baseAddress! + (2 * c) * plane, im: dst.baseAddress! + (2 * c + 1) * plane)
                }
            }
        }

        let output: MLFeatureProvider
        do {
            let input = try MLDictionaryFeatureProvider(dictionary: [
                "mix": MLFeatureValue(multiArray: mixArray), "spec": MLFeatureValue(multiArray: specArray),
            ])
            output = try await model.prediction(from: input, options: MLPredictionOptions())
        } catch {
            throw SeparationError.inferenceFailed(error.localizedDescription)
        }
        guard let wave = output.featureValue(for: "wave")?.multiArrayValue,
              let zout = output.featureValue(for: "zout")?.multiArrayValue else {
            throw SeparationError.modelMismatch("нет выходов wave/zout")
        }
        try Self.expect(wave, ModelStore.outputs["wave"]!)
        try Self.expect(zout, ModelStore.outputs["zout"]!)

        var result = [Float](repeating: 0, count: 8 * segment)
        try Self.withFloats(wave) { w, ws in
            try Self.withFloats(zout) { z, zs in
                var spectral = [Float](repeating: 0, count: segment)
                result.withUnsafeMutableBufferPointer { out in
                    for s in 0..<4 {
                        for c in 0..<2 {
                            let k = s * 2 + c
                            let dst = out.baseAddress! + k * segment
                            // Временная ветка: wave[0, s, c, :].
                            let src = w + s * ws[1] + c * ws[2]
                            if ws[3] == 1 {
                                dst.update(from: src, count: segment)
                            } else {
                                for i in 0..<segment { dst[i] = src[i * ws[3]] }
                            }
                            // Спектральная ветка: zout[0, s·4 + c·2 + {0,1}, бин, кадр] → ISTFT.
                            let re = z + (s * 4 + c * 2) * zs[1]
                            let im = z + (s * 4 + c * 2 + 1) * zs[1]
                            spectral.withUnsafeMutableBufferPointer { sp in
                                stft.inverse(re: re, im: im, rowStride: zs[2], out: sp.baseAddress!)
                                vDSP_vadd(dst, 1, sp.baseAddress!, 1, dst, 1, vDSP_Length(segment))
                            }
                        }
                    }
                }
            }
        }
        return result
    }

    private static func expect(_ array: MLMultiArray, _ shape: [Int]) throws {
        let got = array.shape.map(\.intValue)
        guard got == shape else { throw SeparationError.modelMismatch("выход \(got), ждали \(shape)") }
    }

    /// Доступ к float32-данным выхода со strides; float16 (на всякий случай) переводится в float32 копией.
    private static func withFloats<R>(_ array: MLMultiArray,
                                      _ body: (UnsafePointer<Float>, [Int]) throws -> R) throws -> R {
        let strides = array.strides.map(\.intValue)
        switch array.dataType {
        case .float32:
            return try array.withUnsafeBufferPointer(ofType: Float.self) { try body($0.baseAddress!, strides) }
        case .float16:
            let shaped = MLShapedArray<Float>(converting: array)
            let dense = shaped.strides
            return try shaped.withUnsafeShapedBufferPointer { ptr, _, _ in try body(ptr.baseAddress!, dense) }
        default:
            throw SeparationError.modelMismatch("тип выхода \(array.dataType.rawValue)")
        }
    }
}
