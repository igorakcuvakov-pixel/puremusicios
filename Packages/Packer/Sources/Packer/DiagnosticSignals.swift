import AVFoundation

/// Детерминированные тестовые сигналы и сравнение. Нужны тестам пакета и Lab-экрану на iPhone.
public enum DiagnosticSignals {
    public static func amplitude(dbfs: Double) -> Float {
        Float(pow(10, dbfs / 20))
    }

    /// Моно-синус. `phase` переносится между вызовами: так склеиваются куски без разрыва.
    public static func sine(frequency: Double, amplitudeDBFS: Double, frames: Int,
                            sampleRate: Double = 48_000, phase: inout Double) -> [Float] {
        let a = amplitude(dbfs: amplitudeDBFS)
        let step = 2 * Double.pi * frequency / sampleRate
        var out = [Float](repeating: 0, count: frames)
        for i in 0..<frames {
            out[i] = a * Float(sin(phase))
            phase += step
            if phase >= 2 * Double.pi { phase -= 2 * Double.pi }
        }
        return out
    }

    /// Розовый шум: белый шум из LCG через фильтр Пола Келлета, пик около `amplitude`. Один seed — один и тот же сигнал.
    public static func pinkNoise(frames: Int, seed: UInt64, amplitude: Float = 0.25) -> [Float] {
        var state = seed &* 0x9E37_79B9_7F4A_7C15 | 1
        var b0 = 0.0, b1 = 0.0, b2 = 0.0, b3 = 0.0, b4 = 0.0, b5 = 0.0, b6 = 0.0
        var out = [Float](repeating: 0, count: frames)
        for i in 0..<frames {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let white = Double(state >> 11) / Double(UInt64(1) << 53) * 2 - 1
            b0 = 0.99886 * b0 + white * 0.0555179
            b1 = 0.99332 * b1 + white * 0.0750759
            b2 = 0.96900 * b2 + white * 0.1538520
            b3 = 0.86650 * b3 + white * 0.3104856
            b4 = 0.55000 * b4 + white * 0.5329522
            b5 = -0.7616 * b5 - white * 0.0168980
            let pink = b0 + b1 + b2 + b3 + b4 + b5 + b6 + white * 0.5362
            b6 = white * 0.115926
            out[i] = Swift.max(-1, Swift.min(1, Float(pink * 0.11) * amplitude))
        }
        return out
    }

    /// Логарифмический свип f0 → f1.
    public static func sweep(seconds: Double, from f0: Double = 200, to f1: Double = 2_000,
                             sampleRate: Double = 48_000, amplitude: Float = 0.5) -> [Float] {
        let n = Int(seconds * sampleRate)
        let k = log(f1 / f0)
        return (0..<n).map { i in
            let t = Double(i) / sampleRate
            let phase = 2 * Double.pi * f0 * seconds / k * (exp(t * k / seconds) - 1)
            return amplitude * Float(sin(phase))
        }
    }

    public static func split(_ samples: [Float], at frame: Int) -> ([Float], [Float]) {
        (Array(samples[..<frame]), Array(samples[frame...]))
    }

    /// Не перемежённый float32-буфер из массивов каналов одинаковой длины.
    public static func buffer(_ channels: [[Float]], sampleRate: Double = 48_000) -> AVAudioPCMBuffer {
        precondition(!channels.isEmpty && channels.allSatisfy { $0.count == channels[0].count })
        let n = channels[0].count
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate,
                                   channels: AVAudioChannelCount(channels.count))!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(Swift.max(n, 1)))!
        buffer.frameLength = AVAudioFrameCount(n)
        if n > 0 {
            for (c, samples) in channels.enumerated() {
                samples.withUnsafeBufferPointer { src in
                    buffer.floatChannelData![c].update(from: src.baseAddress!, count: n)
                }
            }
        }
        return buffer
    }

    /// WAV float32, частота как задана.
    public static func writeWAV(channels: [[Float]], sampleRate: Double = 48_000, to url: URL) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channels.count,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings,
                                   commonFormat: .pcmFormatFloat32, interleaved: false)
        try file.write(from: buffer(channels, sampleRate: sampleRate))
        file.close()
    }

    /// Весь файл в PCM 48 кГц, массив на канал.
    public static func decodeAll(_ url: URL) throws -> [[Float]] {
        var out: [[Float]] = []
        try PCM48.forEachChunk(of: url) { buffer in
            let channels = Int(buffer.format.channelCount)
            let n = Int(buffer.frameLength)
            if out.isEmpty { out = Array(repeating: [], count: channels) }
            for c in 0..<channels {
                out[c].append(contentsOf: UnsafeBufferPointer(start: buffer.floatChannelData![c], count: n))
            }
        }
        return out
    }

    /// SNR в дБ по общей длине: 10·log10(Σ ref² / Σ (ref − test)²).
    public static func snrDB(reference: [[Float]], test: [[Float]]) -> Double {
        var signal = 0.0
        var noise = 0.0
        for c in 0..<Swift.min(reference.count, test.count) {
            for i in 0..<Swift.min(reference[c].count, test[c].count) {
                let r = Double(reference[c][i])
                let d = r - Double(test[c][i])
                signal += r * r
                noise += d * d
            }
        }
        return noise == 0 ? .infinity : 10 * log10(signal / noise)
    }
}
