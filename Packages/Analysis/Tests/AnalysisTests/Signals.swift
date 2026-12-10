import AVFoundation
@testable import Analysis

/// Синтетика с известным ответом (спека миксапов §7.1): клик-треки, аккорды, тишина, шум.
enum Signals {
    static let rate = 48_000.0

    /// Клик-трек: доля — короткий щелчок 1,5 кГц, сильная доля — громче, 1 кГц и с ударом 70 Гц.
    /// `firstBeat` — время первой доли, она же сильная.
    static func clicks(bpm: Double, seconds: Double, firstBeat: Double = 0.5, meter: Int = 4) -> (samples: [Float], beats: [Double]) {
        let n = Int(seconds * rate)
        var out = [Float](repeating: 0, count: n)
        var beats: [Double] = []
        var k = 0
        while true {
            let t = firstBeat + Double(k) * 60 / bpm
            guard t < seconds - 0.2 else { break }
            beats.append(t)
            let accent = k % meter == 0
            let start = Int((t * rate).rounded())
            let length = Int(0.09 * rate)
            for i in 0..<length where start + i < n {
                let x = Double(i) / rate
                var v = (accent ? 0.8 : 0.4) * exp(-x / 0.008) * sin(2 * .pi * (accent ? 1_000 : 1_500) * x)
                if accent { v += 0.5 * exp(-x / 0.03) * sin(2 * .pi * 70 * x) }
                out[start + i] += Float(v)
            }
            k += 1
        }
        return (out, beats)
    }

    /// Аккорд из гармонических тонов (основной + 3 обертона) по MIDI-нотам.
    static func chord(_ notes: [Int], seconds: Double, amplitude: Double = 0.12) -> [Float] {
        let n = Int(seconds * rate)
        var out = [Float](repeating: 0, count: n)
        let fade = Int(0.02 * rate)
        for note in notes {
            let f = 440 * pow(2, Double(note - 69) / 12)
            for i in 0..<n {
                let t = Double(i) / rate
                var v = 0.0
                for h in 1...4 { v += sin(2 * .pi * f * Double(h) * t) / Double(h) }
                let env = min(1, Double(min(i, n - 1 - i)) / Double(fade))
                out[i] += Float(amplitude * v * env)
            }
        }
        return out
    }

    /// Каденция по ступеням (аккорды по 1 с), повторённая `times` раз.
    static func cadence(_ chords: [[Int]], times: Int, chordSeconds: Double = 1) -> [Float] {
        var out: [Float] = []
        for _ in 0..<times {
            for c in chords { out += chord(c, seconds: chordSeconds) }
        }
        return out
    }

    /// Белый шум LCG, детерминированный.
    static func noise(seconds: Double, amplitude: Float = 0.3, seed: UInt64 = 7) -> [Float] {
        var state = seed &* 0x9E37_79B9_7F4A_7C15 | 1
        return (0..<Int(seconds * rate)).map { _ in
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return amplitude * (Float(Double(state >> 11) / Double(UInt64(1) << 53)) * 2 - 1)
        }
    }

    /// Анализ: моно-сигнал кусками по 48 000 кадров (как у упаковки), стерео-дубль.
    static func analyze(_ samples: [Float], stereo: Bool = true) throws -> TrackAnalysis {
        let analyzer = AudioAnalyzer()
        let channels: AVAudioChannelCount = stereo ? 2 : 1
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: channels, interleaved: false)!
        var offset = 0
        while offset < samples.count {
            let count = min(48_000, samples.count - offset)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))!
            buffer.frameLength = AVAudioFrameCount(count)
            for c in 0..<Int(channels) {
                samples.withUnsafeBufferPointer { src in
                    buffer.floatChannelData![c].update(from: src.baseAddress! + offset, count: count)
                }
            }
            analyzer.feed(buffer)
            offset += count
        }
        return try analyzer.finish()
    }
}
