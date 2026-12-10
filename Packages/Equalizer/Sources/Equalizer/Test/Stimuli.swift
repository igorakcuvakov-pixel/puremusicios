import AVFoundation
import CEQ
import Packer

/// Отрывок для теста: 10 с PCM 48 кГц, стерео, float32.
public struct Excerpt: Sendable {
    public let url: URL
    public let startSecond: Int
    public let channels: [[Float]]
}

/// Отрывки, рендер вариантов и выравнивание громкости (§3.6, §4.6). Без MainActor: зовётся из `Task.detached`.
public enum Stimuli {
    public static let seconds = EQConstants.excerptSeconds

    /// K-взвешенная энергия каждой целой секунды файла (сумма квадратов по каналам).
    public static func secondEnergies(of url: URL) throws -> [Double] {
        var state = eq_kstate()
        eq_kstate_reset(&state)
        var energies: [Double] = []
        try PCM48.forEachChunk(of: url, chunkFrames: 48_000) { buffer in
            guard Int(buffer.frameLength) == 48_000, let data = buffer.floatChannelData else { return }
            let channels = Int(buffer.format.channelCount)
            let pointers = (0..<channels).map { UnsafePointer(data[$0]) as UnsafePointer<Float>? }
            energies.append(pointers.withUnsafeBufferPointer {
                eq_kweight_block(&state, $0.baseAddress, Int32(channels), 48_000)
            })
        }
        return energies
    }

    /// Начало окна 10 с с наибольшей громкостью: шаг 1 с, начало ≥ 15 с, конец ≤ длительность − 10 с,
    /// окно не пересекает taken. Трек короче 35 с — окно от 25 % длительности. Свободного места нет — nil.
    public static func windowStart(energies: [Double], taken: [Range<Int>] = []) -> Int? {
        let duration = energies.count
        let free = { (s: Int) in !taken.contains { $0.overlaps(s..<(s + seconds)) } }
        if duration < 35 {
            let s = max(0, min(duration / 4, duration - seconds))
            return free(s) ? s : nil
        }
        let first = EQConstants.excerptMinStartSeconds
        let last = duration - EQConstants.excerptTailSeconds - seconds
        guard first <= last else { return nil }
        var best: (start: Int, energy: Double)?
        for s in first...last where free(s) {
            let energy = energies[s..<(s + seconds)].reduce(0, +)
            if best == nil || energy > best!.energy { best = (s, energy) }
        }
        return best?.start
    }

    /// 3 окна: по одному с трека; если треков 1–2 — из разных частей тех же треков, окна не пересекаются,
    /// а когда место кончилось — вплотную к уже взятым.
    public static func plan(energies: [[Double]], count: Int = EQConstants.excerptCount) -> [(track: Int, start: Int)] {
        precondition(!energies.isEmpty)
        var taken = [[Range<Int>]](repeating: [], count: energies.count)
        var out: [(track: Int, start: Int)] = []
        for i in 0..<count {
            let track = i % energies.count
            let duration = energies[track].count
            var start = windowStart(energies: energies[track], taken: taken[track])
            if start == nil {
                let end = taken[track].map(\.upperBound).max() ?? 0
                start = end + seconds <= duration ? end : max(0, (taken[track].map(\.lowerBound).min() ?? 0) - seconds)
            }
            taken[track].append(start!..<(start! + seconds))
            out.append((track, start!))
        }
        return out
    }

    /// Прочитать окно [start, start + 10 с) в 48 кГц стерео (моно — в оба канала).
    public static func load(_ url: URL, startSecond: Int) throws -> Excerpt {
        let from = startSecond * 48_000, length = seconds * 48_000
        var channels: [[Float]] = [[], []]
        var position = 0
        try PCM48.forEachChunk(of: url, chunkFrames: 48_000) { buffer in
            defer { position += Int(buffer.frameLength) }
            guard let data = buffer.floatChannelData else { return }
            let n = Int(buffer.frameLength)
            let lo = max(from, position), hi = min(from + length, position + n)
            guard lo < hi else { return }
            let count = Int(buffer.format.channelCount)
            for c in 0..<2 {
                let source = data[min(c, count - 1)]
                channels[c].append(contentsOf: UnsafeBufferPointer(start: source + (lo - position), count: hi - lo))
            }
        }
        // Короткий хвост добиваем тишиной: стенд крутит ровно 10 с.
        for c in 0..<2 where channels[c].count < length {
            channels[c] += [Float](repeating: 0, count: length - channels[c].count)
        }
        return Excerpt(url: url, startSecond: startSecond, channels: channels)
    }

    /// Вариант: секции цепочки (коррекция + вкус), двойная точность, без преампа.
    public static func render(_ input: [[Float]], sections: [Section]) -> [[Float]] {
        let source = ChannelBuffer(input)
        let output = ChannelBuffer(channels: source.channels, frames: source.frames)
        let specs = sections.map(\.spec)
        specs.withUnsafeBufferPointer { specs in
            source.withConstPointers { input in
                output.withPointers { out in
                    eq_render_offline(specs.baseAddress, Int32(specs.count), 48_000, input, out,
                                      Int32(source.channels), Int32(source.frames), 0)
                }
            }
        }
        return output.arrays
    }

    public struct Matched: Sendable {
        public let a: [[Float]]
        public let b: [[Float]]
        public let gainA: Double
        public let gainB: Double
        /// L_T этой пробы (ниже исходной, если пришлось опустить оба варианта из-за пика).
        public let target: Double
    }

    /// Оба варианта на L_T по BS.1770, пик ≤ −1 dBFS: превышение e опускает оба на e.
    public static func levelMatch(_ a: [[Float]], _ b: [[Float]], targetLUFS: Double) -> Matched {
        let (la, pa) = measure(a), (lb, pb) = measure(b)
        var gainA = targetLUFS - la, gainB = targetLUFS - lb
        let excess = max(pa + gainA, pb + gainB) - EQConstants.testPeakCeilingDBFS
        if excess > 0 {
            gainA -= excess
            gainB -= excess
        }
        return Matched(a: scaled(a, gainA), b: scaled(b, gainB), gainA: gainA, gainB: gainB,
                       target: targetLUFS - max(0, excess))
    }

    /// Интегральная громкость (LUFS) и пик (dBFS) — тот же `LoudnessMeter`, что у упаковщика.
    public static func measure(_ channels: [[Float]]) -> (lufs: Double, peak: Double) {
        let meter = LoudnessMeter()
        meter.feed(DiagnosticSignals.buffer(channels))
        return (meter.integratedLUFS ?? -70, meter.peakDBFS)
    }

    static func scaled(_ channels: [[Float]], _ gainDB: Double) -> [[Float]] {
        let k = Float(pow(10, gainDB / 20))
        return channels.map { $0.map { $0 * k } }
    }
}
