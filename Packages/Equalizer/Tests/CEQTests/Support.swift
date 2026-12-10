import CEQ
import Equalizer
import Foundation
import Packer

/// Профиль Example A спеки: 6 фильтров AutoEQ + вкус (+4, −1) + тонкомпенсация +6,24.
enum ExampleA {
    static let correction: [Section] = [
        Section(.lowShelf, 105, 0.5, q: 0.70), Section(.peak, 427, -2.6, q: 0.80),
        Section(.peak, 2400, 3.0, q: 2.00), Section(.peak, 5600, -3.4, q: 3.50),
        Section(.peak, 8200, 2.5, q: 2.00), Section(.highShelf, 10_000, -1.8, q: 0.70),
    ]
    static let taste = [Section(.lowShelf, 105, 4, q: 0.7), Section(.highShelf, 3000, -1, q: 0.7)]
    static let loudness = Section(.firstOrderLowShelf, 130, 6.24, q: 0)
    static var all: [Section] { correction + taste + [loudness] }
}

func sine(_ hz: Double, dbfs: Double, frames: Int, fs: Double = 48_000, phase: Double = 0) -> [Float] {
    let amplitude = pow(10, dbfs / 20)
    return (0..<frames).map { Float(amplitude * sin(2 * Double.pi * hz * Double($0) / fs + phase)) }
}

/// Прогнать кадры [from, to) буфера через поток кусками по block; start — кадр элемента для кадра from.
func process(_ stream: OpaquePointer, _ buffer: ChannelBuffer, block: Int = 480, start: Int64 = 0,
             from: Int = 0, to: Int? = nil, flags: UInt32 = 0) {
    let end = to ?? buffer.frames
    var offset = from
    while offset < end {
        let n = min(block, end - offset)
        let frame = start + Int64(offset - from)
        buffer.withPointers(offset: offset) { eq_stream_process(stream, $0, Int32(buffer.channels), Int32(n), frame, flags) }
        offset += n
    }
}

/// Эталон: прямая форма в double (`eq_render_offline`).
func offline(_ sections: [Section], _ input: [[Float]], fs: Double = 48_000, gainDB: Float = 0) -> [[Float]] {
    let source = ChannelBuffer(input)
    let out = ChannelBuffer(channels: source.channels, frames: source.frames)
    let specs = sections.map(\.spec)
    specs.withUnsafeBufferPointer { s in
        source.withConstPointers { i in
            out.withPointers { o in
                eq_render_offline(s.baseAddress, Int32(s.count), fs, i, o, Int32(source.channels), Int32(source.frames), gainDB)
            }
        }
    }
    return out.arrays
}

/// Задержка цепочки на 48 кГц (план 25): упреждение «Громче» + лимитер истинного пика — выход полного режима (не обход)
/// отстаёт на столько кадров.
let lag48 = Int(eq_processing_latency_frames(48_000))

/// Сигнал, задержанный на d кадров (нули впереди, длина та же): эталон для выхода полного режима.
func delayed(_ x: some Collection<Float>, by d: Int = lag48) -> [Float] {
    let a = Array(x)
    return [Float](repeating: 0, count: min(d, a.count)) + a.prefix(max(0, a.count - d))
}

func maxAbsDiff(_ a: some Collection<Float>, _ b: some Collection<Float>) -> Float {
    zip(a, b).map { abs($0 - $1) }.max() ?? 0
}

func peakDB(_ x: some Collection<Float>) -> Double {
    20 * log10(Double(x.map { abs($0) }.max() ?? 0) + 1e-12)
}

/// Движок с опубликованным блоком: секции для обоих каналов, усиление блока.
func makeEngine(_ sections: [Section], gainDB: Float = 0, policy: eq_state_policy = EQ_STATE_PER_TAP) -> OpaquePointer {
    let engine = eq_engine_create()!
    eq_engine_set_state_policy(engine, policy)
    publish(engine, sections, gainDB: gainDB, transition: EQ_DIP)
    return engine
}

@discardableResult
func publish(_ engine: OpaquePointer, _ sections: [Section], gainDB: Float = 0, transition: eq_transition = EQ_SMOOTH,
             bypass: Bool = false) -> UInt32 {
    let flags: UInt32 = bypass ? UInt32(EQ_PARAMS_BYPASS) : 0
    return Section.channelSpecs(sections).withUnsafeBufferPointer { eq_publish(engine, $0.baseAddress, gainDB, transition, flags) }
}

/// Поток 48 кГц, 2 канала, float не перемежённый.
func makeStream(_ engine: OpaquePointer, itemGainDB: Float = 0, fs: Double = 48_000, channels: Int32 = 2) -> OpaquePointer {
    let stream = eq_stream_create(engine, itemGainDB)!
    _ = eq_stream_prepare(stream, fs, channels, true)
    return stream
}

/// Фикстуры упаковщика (`Packages/Packer/Tests/PackerTests/Fixtures`) в 48 кГц стерео.
enum Fixture {
    static func load(_ name: String) throws -> [[Float]] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Packer/Tests/PackerTests/Fixtures/\(name)")
        var channels: [[Float]] = [[], []]
        try PCM48.forEachChunk(of: url, chunkFrames: 48_000) { buffer in
            let n = Int(buffer.frameLength), count = Int(buffer.format.channelCount)
            for c in 0..<2 {
                channels[c] += Array(UnsafeBufferPointer(start: buffer.floatChannelData![min(c, count - 1)], count: n))
            }
        }
        return channels
    }
}

/// Синтетика «музыки» для замеров громкости: бочка 2 раза в секунду, бас-линия, розовый шум; мастер на пик peakDB.
enum Music {
    static func synth(seconds: Int, kickDB: Double, peakDB: Double, drive: Double = 0, kickHz: Double = 55,
                      seed: UInt64 = 7) -> [[Float]] {
        let n = seconds * 48_000
        var rng = seed
        func noise() -> Double {
            rng = rng &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(rng >> 11) / Double(1 << 53) * 2 - 1
        }
        var b = [Double](repeating: 0, count: 7)
        var x = [Float](repeating: 0, count: n)
        let kickA = pow(10, kickDB / 20)
        let notes = [41.2, 55.0, 49.0, 61.7]
        for i in 0..<n {
            let t = Double(i) / 48_000
            let w = noise()
            b[0] = 0.99886 * b[0] + w * 0.0555179
            b[1] = 0.99332 * b[1] + w * 0.0750759
            b[2] = 0.96900 * b[2] + w * 0.1538520
            b[3] = 0.86650 * b[3] + w * 0.3104856
            b[4] = 0.55000 * b[4] + w * 0.5329522
            b[5] = -0.7616 * b[5] - w * 0.0168980
            let pink = (b[0] + b[1] + b[2] + b[3] + b[4] + b[5] + b[6] + w * 0.5362) * 0.11
            b[6] = w * 0.115926
            let beat = t.truncatingRemainder(dividingBy: 0.5)
            let kick = kickA * exp(-beat * 9) * sin(2 * .pi * (kickHz * beat + 40 * (1 - exp(-beat * 30)) / 30))
            let note = notes[Int(t / 2) % notes.count]
            let bass = 0.5 * kickA * sin(2 * .pi * note * t) * (0.6 + 0.4 * exp(-t.truncatingRemainder(dividingBy: 0.25) * 6))
            let v = kick + bass + pink
            x[i] = Float(drive > 0 ? tanh(v * drive) / drive : v)
        }
        let peak = Double(x.map { abs($0) }.max() ?? 1)
        let k = Float(pow(10, peakDB / 20) / peak)
        let y = x.map { $0 * k }
        return [y, y]
    }

    /// Интегральная громкость тем же `LoudnessMeter`, что у упаковщика.
    static func lufs(_ channels: [[Float]]) -> Double {
        let meter = LoudnessMeter()
        meter.feed(DiagnosticSignals.buffer(channels))
        return meter.integratedLUFS ?? -70
    }
}
