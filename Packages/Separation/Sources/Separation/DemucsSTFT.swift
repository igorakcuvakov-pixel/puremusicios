import Accelerate
import Foundation

/// STFT/ISTFT ровно как `HTDemucs._spec` / `HTDemucs._ispec` (demucs 4, `spec.py`):
/// - окно Ханна периодическое длины `nfft`, `torch.stft(normalized=True, center=True, pad_mode="reflect")`;
/// - перед STFT сигнал отражается на `hop/2·3` слева и `hop/2·3 + frames·hop − length` справа (`pad1d`);
/// - из `frames + 4` кадров берутся `2..<2+frames`, бин Найквиста отбрасывается → `[nfft/2 бинов × frames]`;
/// - ISTFT — обратное: Найквист и по 2 кадра с краёв нулями, `torch.istft(normalized=True, center=True)`,
///   сложение с перекрытием и деление на огибающую Σ окно², затем вырез `[pad, pad + length)`.
/// Спектры — построчно `[бин][кадр]` (как тензор `[…, nfft/2, frames]` модели).
final class DemucsSTFT: @unchecked Sendable {   // неизменяем после init; DFT-настройки vDSP только читаются
    let nfft: Int
    let hop: Int
    let length: Int
    /// nfft/2 — бины без Найквиста.
    let bins: Int
    /// ⌈length / hop⌉.
    let frames: Int

    private let pad: Int            // hop/2·3
    private let center: Int         // nfft/2
    private let paddedLength: Int   // frames·hop + 2·pad — длина после pad1d
    private let window: [Float]
    private let forwardSetup: vDSP_DFT_Setup
    private let inverseSetup: vDSP_DFT_Setup
    /// Индекс исходного сэмпла для каждой позиции сигнала после обоих отражений (pad1d, затем center).
    private let sourceIndex: [Int32]
    /// Огибающая Σ окно² по всем `frames + 4` кадрам — на отрезке, который остаётся после выреза.
    private let envelope: [Float]

    init(nfft: Int, hop: Int, length: Int) {
        precondition(nfft == 4 * hop && hop % 2 == 0, "demucs: hop = nfft/4")
        self.nfft = nfft
        self.hop = hop
        self.length = length
        bins = nfft / 2
        frames = (length + hop - 1) / hop
        pad = hop / 2 * 3
        center = nfft / 2
        paddedLength = frames * hop + 2 * pad
        precondition(length > pad + frames * hop - length, "кусок короче отражения pad1d")

        // torch.hann_window(n) — периодическое: 0,5 − 0,5·cos(2πn/N).
        window = (0..<nfft).map { n in Float(0.5 - 0.5 * cos(2 * Double.pi * Double(n) / Double(nfft))) }
        guard let f = vDSP_DFT_zrop_CreateSetup(nil, vDSP_Length(nfft), .FORWARD),
              let i = vDSP_DFT_zrop_CreateSetup(nil, vDSP_Length(nfft), .INVERSE) else {
            preconditionFailure("vDSP DFT: неподдерживаемая длина \(nfft)")
        }
        forwardSetup = f
        inverseSetup = i

        // Отражение как numpy/torch "reflect": край не повторяется.
        func reflect(_ i: Int, _ n: Int) -> Int { i < 0 ? -i : (i >= n ? 2 * (n - 1) - i : i) }
        let total = paddedLength + 2 * center
        let len = length, pad = pad, paddedLength = paddedLength, center = center
        sourceIndex = (0..<total).map { m in Int32(reflect(reflect(m - center, paddedLength) - pad, len)) }

        // Огибающая: все кадры 0..<frames+4, сумма окна² в порядке кадров (как torch.istft).
        let allFrames = frames + 4
        let olaLength = nfft + hop * (allFrames - 1)
        var env = [Float](repeating: 0, count: olaLength)
        let w2 = window.map { $0 * $0 }
        for j in 0..<allFrames {
            for n in 0..<nfft { env[j * hop + n] += w2[n] }
        }
        envelope = Array(env[(center + pad)..<(center + pad + length)])
    }

    deinit {
        vDSP_DFT_DestroySetup(forwardSetup)
        vDSP_DFT_DestroySetup(inverseSetup)
    }

    /// Спектр одного канала: `signal` — `length` сэмплов; `re`/`im` — по `bins·frames`, `[бин][кадр]`.
    func forward(_ signal: UnsafePointer<Float>, re: UnsafeMutablePointer<Float>, im: UnsafeMutablePointer<Float>) {
        let half = nfft / 2
        let scale = 0.5 / Float(Double(nfft).squareRoot())   // vDSP даёт 2·DFT; normalized → ·1/√N
        var frame = [Float](repeating: 0, count: nfft)
        var evenIn = [Float](repeating: 0, count: half), oddIn = [Float](repeating: 0, count: half)
        var outR = [Float](repeating: 0, count: half), outI = [Float](repeating: 0, count: half)
        sourceIndex.withUnsafeBufferPointer { idx in
            window.withUnsafeBufferPointer { win in
                for t in 0..<frames {
                    let start = (t + 2) * hop
                    for n in 0..<nfft { frame[n] = signal[Int(idx[start + n])] * win[n] }
                    for n in 0..<half {
                        evenIn[n] = frame[2 * n]
                        oddIn[n] = frame[2 * n + 1]
                    }
                    vDSP_DFT_Execute(forwardSetup, evenIn, oddIn, &outR, &outI)
                    // outR[0] — DC, outI[0] — Найквист (отбрасывается).
                    re[t] = outR[0] * scale
                    im[t] = 0
                    for k in 1..<bins {
                        re[k * frames + t] = outR[k] * scale
                        im[k * frames + t] = outI[k] * scale
                    }
                }
            }
        }
    }

    /// Обратное преобразование одного канала: `re`/`im` — `[бин][кадр]` с шагом строки `rowStride` (≥ frames);
    /// результат — `length` сэмплов в `out`.
    func inverse(re: UnsafePointer<Float>, im: UnsafePointer<Float>, rowStride: Int, out: UnsafeMutablePointer<Float>) {
        let half = nfft / 2
        // vDSP inverse по упакованному спектру даёт N·x при входе 2·X; у нас вход X → ·2/N, и ortho → ·√N.
        let scale = 1 / Float(Double(nfft).squareRoot())
        var inR = [Float](repeating: 0, count: half), inI = [Float](repeating: 0, count: half)
        var evenOut = [Float](repeating: 0, count: half), oddOut = [Float](repeating: 0, count: half)
        // Накопитель только на нужный отрезок: [center + pad, center + pad + length).
        let base = center + pad
        var acc = [Float](repeating: 0, count: length)
        window.withUnsafeBufferPointer { win in
            for t in 0..<frames {
                inR[0] = re[t]          // DC: мнимая часть игнорируется (irfft)
                inI[0] = 0              // Найквист — нулевой (F.pad)
                for k in 1..<bins {
                    inR[k] = re[k * rowStride + t]
                    inI[k] = im[k * rowStride + t]
                }
                vDSP_DFT_Execute(inverseSetup, inR, inI, &evenOut, &oddOut)
                let start = (t + 2) * hop - base      // начало кадра в координатах выхода
                let lo = max(0, -start), hi = min(nfft, length - start)
                guard lo < hi else { continue }
                for n in lo..<hi {
                    let sample = (n & 1 == 0 ? evenOut[n >> 1] : oddOut[n >> 1]) * scale
                    acc[start + n] += sample * win[n]
                }
            }
        }
        acc.withUnsafeBufferPointer { a in
            envelope.withUnsafeBufferPointer { e in
                vDSP_vdiv(e.baseAddress!, 1, a.baseAddress!, 1, out, 1, vDSP_Length(length))
            }
        }
    }
}
