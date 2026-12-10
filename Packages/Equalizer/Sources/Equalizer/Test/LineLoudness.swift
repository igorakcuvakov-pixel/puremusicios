import Accelerate
import CEQ
import Foundation

/// Громкость стенда подбора (спека 2026-12-07, §4.6): ползунок меняет тембр, громкость по BS.1770 остаётся.
/// P_e[k] — K-взвешенная мощность отрывка в 121 полосе 1/12 октавы вокруг `Curve.frequencies`;
/// ΔL_e(g) = 10·lg(Σ P_e[k]·10^(T_g(f_k)/10) / Σ P_e[k]); компенсация G_e = −ΔL_e.
public enum LineLoudness {
    /// Края полос: геометрические середины соседних частот графика, крайние — 20·2^(−1/24) Hz и 24 kHz.
    static let bandEdges: [Double] = {
        let f = Curve.frequencies
        return [20 * pow(2, -1.0 / 24)] + (1..<f.count).map { (f[$0 - 1] * f[$0]).squareRoot() } + [24_000]
    }()

    /// K-взвешенная мощность по полосам (БПФ всего отрывка, оба канала с весом 1). Не на аудиопотоке: ~0,2 с на 10 с.
    public static func bandPower(_ channels: [[Float]], sampleRate: Double = 48_000) -> [Double] {
        let frames = channels.first?.count ?? 0
        var log2n = 1
        while (1 << log2n) < frames { log2n += 1 }
        let size = 1 << log2n, half = size / 2
        guard frames > 0, let setup = vDSP_create_fftsetupD(vDSP_Length(log2n), FFTRadix(kFFTRadix2)) else {
            return Array(repeating: 0, count: Curve.frequencies.count)
        }
        defer { vDSP_destroy_fftsetupD(setup) }
        let binHz = sampleRate / Double(size)
        let weight = (0...half).map { pow(10, eq_kweight_db(Double($0) * binHz) / 10) }
        var power = [Double](repeating: 0, count: half + 1)
        var real = [Double](repeating: 0, count: half), imag = [Double](repeating: 0, count: half)
        for channel in channels {
            var padded = [Double](repeating: 0, count: size)
            for i in 0..<frames { padded[i] = Double(channel[i]) }
            real.withUnsafeMutableBufferPointer { re in
                imag.withUnsafeMutableBufferPointer { im in
                    var split = DSPDoubleSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
                    padded.withUnsafeBufferPointer { input in
                        input.baseAddress!.withMemoryRebound(to: DSPDoubleComplex.self, capacity: half) {
                            vDSP_ctozD($0, 2, &split, 1, vDSP_Length(half))
                        }
                    }
                    vDSP_fft_zripD(setup, &split, 1, vDSP_Length(log2n), FFTDirection(FFT_FORWARD))
                    power[0] += re[0] * re[0]                     // DC — в re[0], Найквист — в im[0]
                    power[half] += im[0] * im[0]
                    for k in 1..<half { power[k] += re[k] * re[k] + im[k] * im[k] }
                }
            }
        }
        var bands = [Double](repeating: 0, count: Curve.frequencies.count)
        var band = 0
        for k in 0...half {
            let hz = Double(k) * binHz
            guard hz >= bandEdges[0] else { continue }
            while band < bands.count, hz >= bandEdges[band + 1] { band += 1 }
            guard band < bands.count else { break }
            bands[band] += power[k] * weight[k]
        }
        return bands
    }

    /// T(f_k): отклик секций на 121 частоте графика, dB.
    public static func curve(_ sections: [Section]) -> [Double] {
        Curve.frequencies.map { Section.responseDB(sections, at: $0) }
    }

    /// ΔL кривой T на отрывке с мощностью power, dB.
    public static func deltaL(power: [Double], curve: [Double]) -> Double {
        var num = 0.0, den = 0.0
        for k in power.indices {
            num += power[k] * pow(10, curve[k] / 10)
            den += power[k]
        }
        return den > 0 ? 10 * log10(num / den) : 0
    }

    public static func deltaL(power: [Double], sections: [Section]) -> Double {
        deltaL(power: power, curve: curve(sections))
    }

    /// Компенсация G_e = −ΔL_e для каждого отрывка при усилениях осей gainsDB (бас, тепло, присутствие, верх, воздух):
    /// одна кривая на все отрывки — 121 отклик, < 0,5 мс.
    public static func compensation(power: [[Double]], gainsDB: [Double]) -> [Double] {
        let t = curve(LineCube.sections(gainsDB))
        return power.map { -deltaL(power: $0, curve: t) }
    }
}
