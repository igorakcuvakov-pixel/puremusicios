import Accelerate

/// Отпечаток Shazam из 16 кГц моно (Int16). Каждые 128 сэмплов (8 мс): окно Ханна на последних 2048, БПФ (vDSP),
/// мощность |X|² / 2¹⁷ по 1025 бинам; «размазанная» копия — максимум по 3 соседним бинам и по проходам 1, 3, 6 назад;
/// пик — бин прохода «46 назад», который выше соседей по частоте и по времени (в размазанных проходах вокруг).
/// Частота пика уточняется параболой по соседним бинам; пики вне 250…5500 Гц не пишутся.
/// Описание алгоритма — открытые реализации (SongRec, shazamio); код написан заново, БПФ — Accelerate.
public final class SignatureGenerator {
    static let fftSize = 2048
    static let bins = 1025
    static let hop = 128
    static let history = 256
    /// Пик ищется в проходе на 46 назад: нужны размазанные проходы вокруг него (до 91 назад и 45 вперёд от того).
    static let lookback = 46
    static let minPeak: Float = 1.0 / 64
    static let neighborBins = [-10, -7, -4, -3, 1, 2, 5, 8]
    static let neighborPasses = [-53, -45, 165, 172, 179, 186, 193, 200, 214, 221, 228, 235, 242, 249]

    /// numpy.hanning(2050)[1:-1]: 0,5 − 0,5·cos(2π(i+1)/2049).
    static let window: [Float] = (0..<fftSize).map { i in
        Float(0.5 - 0.5 * cos(2 * Double.pi * Double(i + 1) / Double(fftSize + 1)))
    }

    private let setup: FFTSetup
    private var ring = [Float](repeating: 0, count: fftSize)
    private var ringIndex = 0
    private var windowed = [Float](repeating: 0, count: fftSize)
    private var real = [Float](repeating: 0, count: fftSize / 2)
    private var imag = [Float](repeating: 0, count: fftSize / 2)
    /// Кольца по 256 проходов × 1025 бинов: мощность и её размазанная копия.
    private var power = [Float](repeating: 0, count: history * bins)
    private var spread = [Float](repeating: 0, count: history * bins)
    private var row = 0
    private var passes: UInt32 = 0
    private var sampleCount = 0
    private var peaks: [ShazamSignature.Band: [ShazamSignature.Peak]] = [:]

    public init() {
        setup = vDSP_create_fftsetup(11, FFTRadix(kFFTRadix2))!
    }

    deinit {
        vDSP_destroy_fftsetup(setup)
    }

    /// Отпечаток целого куска. Хвост короче 128 сэмплов не обрабатывается (как у эталона), но в длительность входит.
    public static func signature(of samples: [Int16]) -> ShazamSignature {
        let generator = SignatureGenerator()
        generator.feed(samples)
        return generator.signature
    }

    /// Дописать сэмплы (16 кГц моно). Кусками по 128; неполный последний кусок отбрасывается.
    public func feed(_ samples: [Int16]) {
        sampleCount += samples.count
        samples.withUnsafeBufferPointer { all in
            var start = 0
            while start + Self.hop <= all.count {
                step(UnsafeBufferPointer(rebasing: all[start..<start + Self.hop]))
                start += Self.hop
            }
        }
    }

    public var signature: ShazamSignature {
        ShazamSignature(sampleCount: sampleCount, peaks: peaks)
    }

    /// Для тестов: мощность последнего прохода (1025 бинов).
    func lastPower() -> [Float] {
        let start = ((row - 1) & (Self.history - 1)) * Self.bins
        return Array(power[start..<start + Self.bins])
    }

    // MARK: - Проход

    private func step(_ chunk: UnsafeBufferPointer<Int16>) {
        for (i, s) in chunk.enumerated() { ring[ringIndex + i] = Float(s) }
        ringIndex = (ringIndex + Self.hop) & (Self.fftSize - 1)
        fft()
        spreadPeaks()
        row = (row + 1) & (Self.history - 1)
        passes += 1
        if passes >= UInt32(Self.lookback) { recognizePeaks() }
    }

    /// Окно по кольцу (свежие сэмплы в конце), БПФ, мощность в строку `row`.
    private func fft() {
        let n = Self.fftSize
        ring.withUnsafeBufferPointer { ring in
            Self.window.withUnsafeBufferPointer { window in
                windowed.withUnsafeMutableBufferPointer { out in
                    let tail = n - ringIndex
                    // out[0..<tail] = ring[ringIndex..<n] · w, out[tail..<n] = ring[0..<ringIndex] · w
                    vDSP_vmul(ring.baseAddress! + ringIndex, 1, window.baseAddress!, 1, out.baseAddress!, 1,
                              vDSP_Length(tail))
                    if ringIndex > 0 {
                        vDSP_vmul(ring.baseAddress!, 1, window.baseAddress! + tail, 1, out.baseAddress! + tail, 1,
                                  vDSP_Length(ringIndex))
                    }
                }
            }
        }
        let base = row * Self.bins
        real.withUnsafeMutableBufferPointer { re in
            imag.withUnsafeMutableBufferPointer { im in
                var split = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
                windowed.withUnsafeBufferPointer { input in
                    input.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: n / 2) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(n / 2))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, 11, FFTDirection(FFT_FORWARD))
                // vDSP даёт 2·X[k]; DC — в realp[0], Найквист — в imagp[0]. |X|² / 2¹⁷ = (re² + im²) / 4 / 2¹⁷.
                let scale: Float = 1.0 / (4 * 131_072)
                power.withUnsafeMutableBufferPointer { p in
                    let out = p.baseAddress! + base
                    out[0] = re[0] * re[0] * scale
                    out[n / 2] = im[0] * im[0] * scale
                    for k in 1..<(n / 2) {
                        out[k] = (re[k] * re[k] + im[k] * im[k]) * scale
                    }
                    for k in 0..<Self.bins where out[k] < 1e-10 { out[k] = 1e-10 }
                }
            }
        }
    }

    /// Размазанная копия строки: максимум по бинам k, k+1, k+2; потом она поднимает проходы 1, 3, 6 назад.
    private func spreadPeaks() {
        let bins = Self.bins
        let base = row * bins
        power.withUnsafeBufferPointer { p in
            spread.withUnsafeMutableBufferPointer { s in
                let src = p.baseAddress! + base
                let dst = s.baseAddress! + base
                for k in 0..<bins { dst[k] = src[k] }
                for k in 0..<(bins - 2) { dst[k] = max(dst[k], dst[k + 1], dst[k + 2]) }
                for back in [1, 3, 6] {
                    let former = s.baseAddress! + ((row - back) & (Self.history - 1)) * bins
                    vDSP_vmax(former, 1, dst, 1, former, 1, vDSP_Length(bins))
                }
            }
        }
    }

    /// Пики прохода 46 назад (строки уже сдвинуты: `row` — следующая к записи).
    private func recognizePeaks() {
        let bins = Self.bins
        let history = Self.history
        let pass = passes - UInt32(Self.lookback)
        power.withUnsafeBufferPointer { p in
            spread.withUnsafeBufferPointer { s in
                let current = p.baseAddress! + ((row - Self.lookback) & (history - 1)) * bins
                let around = s.baseAddress! + ((row - 49) & (history - 1)) * bins
                for bin in 10...1014 {
                    let value = current[bin]
                    guard value >= Self.minPeak, value >= around[bin - 1] else { continue }
                    var neighbor: Float = 0
                    for offset in Self.neighborBins { neighbor = max(neighbor, around[bin + offset]) }
                    guard value > neighbor else { continue }
                    for offset in Self.neighborPasses {
                        let other = s.baseAddress! + ((row + offset) & (history - 1)) * bins
                        neighbor = max(neighbor, other[bin - 1])
                    }
                    guard value > neighbor else { continue }
                    record(bin: bin, value: value, before: current[bin - 1], after: current[bin + 1], pass: pass)
                }
            }
        }
    }

    private func record(bin: Int, value: Float, before: Float, after: Float, pass: UInt32) {
        let magnitude = Self.magnitude(value)
        let below = Self.magnitude(before)
        let above = Self.magnitude(after)
        let curvature = magnitude * 2 - below - above
        // Парабола через три точки: сдвиг вершины в 1/64 бина. Плоская вершина (все три у нижней границы) — без сдвига.
        var shift: Float = curvature > 0 ? (above - below) * 32 / curvature : 0
        shift = min(64, max(-64, shift))
        let corrected = bin * 64 + Int(shift)
        let hz = Int(Float(corrected) * Float(ShazamSignature.hzPerBinUnit))
        guard let band = ShazamSignature.Band.of(hz: hz) else { return }
        peaks[band, default: []].append(ShazamSignature.Peak(
            pass: pass, magnitude: UInt16(min(65_535, max(0, magnitude))), bin: UInt16(clamping: corrected)))
    }

    /// Магнитуда в шкале Shazam: max(ln p, 1/64) · 1477,3 + 6144.
    static func magnitude(_ power: Float) -> Float {
        max(log(power), 1.0 / 64) * 1477.3 + 6144
    }
}
