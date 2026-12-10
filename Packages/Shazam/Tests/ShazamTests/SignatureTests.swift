import Foundation
import Testing
@testable import Shazam

/// Синтетика 16 кГц: короткие посылки тона (чистый непрерывный тон пиков не даёт — пик обязан быть выше соседей и по
/// времени), тишина, повторяемость.
enum Synth {
    static let rate = 16_000.0

    /// Посылки тона `hz`: `on` с звука (огибающая sin² — без щелчков на краях), `off` с тишины, всего `seconds`;
    /// амплитуда в долях полной шкалы.
    static func beeps(_ hz: Double, seconds: Double = 12, on: Double = 0.12, off: Double = 0.38,
                      amplitude: Double = 0.5) -> [Int16] {
        let n = Int(seconds * rate)
        let period = on + off
        return (0..<n).map { i in
            let t = Double(i) / rate
            let inside = t.truncatingRemainder(dividingBy: period)
            guard inside < on else { return 0 }
            let envelope = pow(sin(.pi * inside / on), 2)
            return Int16(amplitude * 32767 * envelope * sin(2 * .pi * hz * t))
        }
    }

    /// Псевдослучайный «шум с мелодией»: фиксированное зерно — одинаковый вход в каждом прогоне.
    static func melody(seconds: Double = 8, seed: UInt64 = 42) -> [Int16] {
        var state = seed
        func next() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(state >> 11) / Double(1 << 53)
        }
        let notes = (0..<64).map { _ in 300 + next() * 3000 }
        let n = Int(seconds * rate)
        return (0..<n).map { i in
            let t = Double(i) / rate
            let note = notes[Int(t / 0.125) % notes.count]
            let envelope = exp(-8 * t.truncatingRemainder(dividingBy: 0.125))
            return Int16(0.4 * 32767 * envelope * sin(2 * .pi * note * t) + 300 * (next() - 0.5))
        }
    }
}

@Suite struct SignatureTests {
    @Test func crc32MatchesTheIEEEVector() {
        #expect(CRC32.checksum(Array("123456789".utf8)) == 0xCBF4_3926)
        #expect(CRC32.checksum([UInt8]()) == 0)
    }

    @Test func hanningWindowIsNumpysHanning2050WithoutEnds() {
        let w = SignatureGenerator.window
        #expect(w.count == 2048)
        #expect(abs(w[0] - 2.3508e-6) < 1e-9)
        #expect(abs(w[1023] - w[1024]) < 1e-6)          // симметрия около середины
        #expect(w.allSatisfy { $0 > 0 && $0 <= 1 })
    }

    /// Мощность vDSP совпадает с прямым ДПФ: |X|² / 2¹⁷ (vDSP отдаёт 2·X — поправка внутри).
    @Test func powerSpectrumMatchesANaiveDFT() {
        let tone = (0..<2048).map { Int16(8000 * sin(2 * .pi * 1000 * Double($0) / 16_000)) }
        let generator = SignatureGenerator()
        generator.feed(tone)
        let power = generator.lastPower()
        // Прямое ДПФ окна (тот же порядок: после 16 кусков кольцо целиком — по порядку).
        for k in [0, 100, 128, 129, 500, 1024] {
            var re = 0.0, im = 0.0
            for i in 0..<2048 {
                let x = Double(tone[i]) * Double(SignatureGenerator.window[i])
                re += x * cos(2 * .pi * Double(k * i) / 2048)
                im -= x * sin(2 * .pi * Double(k * i) / 2048)
            }
            let expected = max((re * re + im * im) / 131_072, 1e-10)
            let got = Double(power[k])
            #expect(abs(got - expected) <= max(1e-3 * expected, 1e-6), "бин \(k): \(got) против \(expected)")
        }
    }

    /// Сильные пики — заметно выше нижней границы шкалы (6167 у мощности ≈ 1/64). Слабые на нечётных гармониках —
    /// след округления Int16 (и у эталона тоже): у тона 0,5 полной шкалы они на 30 дБ ниже.
    static func strong(_ signature: ShazamSignature) -> [ShazamSignature.Band: [ShazamSignature.Peak]] {
        signature.peaks.mapValues { $0.filter { $0.magnitude > 20_000 } }.filter { !$0.value.isEmpty }
    }

    @Test(arguments: [(400.0, ShazamSignature.Band.hz250to520), (1000, .hz520to1450), (2000, .hz1450to3500),
                      (4500, .hz3500to5500)])
    func pureToneBeepsPeakInTheirBand(hz: Double, band: ShazamSignature.Band) {
        let signature = SignatureGenerator.signature(of: Synth.beeps(hz))
        let strong = Self.strong(signature)
        #expect(Set(strong.keys) == [band])
        let peaks = strong[band] ?? []
        #expect(peaks.count >= 20, "посылок 24 — пиков \(peaks.count)")
        for peak in peaks {
            #expect(abs(peak.hz - hz) < 8, "пик \(peak.hz) Гц у тона \(hz)")
            #expect((30_000...40_000).contains(Int(peak.magnitude)), "магнитуда \(peak.magnitude)")
        }
        // Пики идут по времени, у каждой посылки свой проход (шаг посылок 0,5 с = 62,5 прохода).
        let passes = peaks.map(\.pass)
        #expect(passes == passes.sorted())
        #expect(Set(passes).count == passes.count)
    }

    @Test(arguments: [100.0, 7000])
    func tonesOutsideTheBandsLeaveNoStrongPeaks(hz: Double) {
        #expect(Self.strong(SignatureGenerator.signature(of: Synth.beeps(hz))).isEmpty)
    }

    @Test func silenceHasNoPeaksButKeepsItsLength() {
        let signature = SignatureGenerator.signature(of: [Int16](repeating: 0, count: 64_000))
        #expect(signature.peakCount == 0)
        #expect(signature.sampleCount == 64_000)
        #expect(signature.durationMs == 4000)
    }

    @Test func sameInputGivesTheSameBytes() {
        let input = Synth.melody()
        let a = SignatureGenerator.signature(of: input).encoded()
        let b = SignatureGenerator.signature(of: input).encoded()
        #expect(a == b)
        #expect(SignatureGenerator.signature(of: input).peakCount > 50)
    }

    /// Кусками по 128 — то же, что целиком (отпечаток по потоку для попыток не отличается от разового).
    @Test func feedingInPiecesEqualsOneShot() {
        let input = Synth.melody(seconds: 5)
        let generator = SignatureGenerator()
        var start = 0
        while start < input.count {
            let end = min(input.count, start + 128 * 37)
            generator.feed(Array(input[start..<end]))
            start = end
        }
        #expect(generator.signature == SignatureGenerator.signature(of: input))
    }
}

@Suite struct SignatureFormatTests {
    /// Отпечаток с пиками в двух полосах, один — после скачка ≥ 255 проходов (экранирование 0xFF + u32).
    static let sample = ShazamSignature(sampleCount: 64_000, peaks: [
        .hz520to1450: [.init(pass: 3, magnitude: 0x1234, bin: 0x5678), .init(pass: 300, magnitude: 7, bin: 8)],
        .hz250to520: [.init(pass: 0, magnitude: 1, bin: 2)],
    ])

    @Test func binaryLayoutIsExact() throws {
        let bytes = [UInt8](Self.sample.encoded())
        func u32(_ at: Int) -> UInt32 { (0..<4).reduce(0) { $0 | UInt32(bytes[at + $1]) << UInt32(8 * $1) } }
        #expect(u32(0) == 0xCAFE_2580)
        #expect(u32(8) == UInt32(bytes.count - 48))
        #expect(u32(12) == 0x9411_9C00)
        #expect(u32(16) == 0 && u32(20) == 0 && u32(24) == 0)
        #expect(u32(28) == 3 << 27)                        // 16 кГц
        #expect(u32(32) == 0 && u32(36) == 0)
        #expect(u32(40) == 64_000 + 3840)                  // сэмплы + 0,24 с
        #expect(u32(44) == 0x007C_0000)
        #expect(u32(48) == 0x4000_0000)
        #expect(u32(52) == UInt32(bytes.count - 48))
        #expect(u32(4) == CRC32.checksum(bytes[8...]))
        // Полоса 0 первой: тег, длина 5, пик (0, 1, 2), 3 байта выравнивания.
        #expect(u32(56) == 0x6003_0040)
        #expect(u32(60) == 5)
        #expect(Array(bytes[64..<72]) == [0, 1, 0, 2, 0, 0, 0, 0])
        // Полоса 1: (3, 0x1234, 0x5678), скачок 297 → 0xFF + 300, потом (0, 7, 8): 5 + 5 + 5 = 15 байт + 1.
        #expect(u32(72) == 0x6003_0041)
        #expect(u32(76) == 15)
        #expect(Array(bytes[80..<96]) == [3, 0x34, 0x12, 0x78, 0x56, 0xFF, 0x2C, 0x01, 0, 0, 0, 7, 0, 8, 0, 0])
        #expect(bytes.count == 96)
        #expect(bytes.count % 4 == 0)
    }

    @Test func decodeRoundTrips() throws {
        #expect(try ShazamSignature.decode(Self.sample.encoded()) == Self.sample)
        let real = SignatureGenerator.signature(of: Synth.melody())
        #expect(try ShazamSignature.decode(real.encoded()) == real)
    }

    @Test func dataURIIsBase64OfTheBinary() throws {
        let uri = Self.sample.dataURI()
        #expect(uri.hasPrefix("data:audio/vnd.shazam.sig;base64,"))
        let payload = String(uri.dropFirst("data:audio/vnd.shazam.sig;base64,".count))
        #expect(Data(base64Encoded: payload) == Self.sample.encoded())
        #expect(try ShazamSignature.decode(uri: uri) == Self.sample)
    }

    @Test func corruptedBytesFailTheChecksum() {
        var bytes = [UInt8](Self.sample.encoded())
        bytes[66] ^= 0x01
        #expect(throws: ShazamSignature.DecodeError.badChecksum) { try ShazamSignature.decode(Data(bytes)) }
        #expect(throws: ShazamSignature.DecodeError.tooShort) { try ShazamSignature.decode(Data([1, 2, 3])) }
    }

    @Test func emptySignatureIsJustTheHeaders() {
        let bytes = [UInt8](ShazamSignature(sampleCount: 16_000).encoded())
        #expect(bytes.count == 56)
    }

    @Test func bandsByFrequency() {
        #expect(ShazamSignature.Band.of(hz: 249) == nil)
        #expect(ShazamSignature.Band.of(hz: 250) == .hz250to520)
        #expect(ShazamSignature.Band.of(hz: 520) == .hz520to1450)
        #expect(ShazamSignature.Band.of(hz: 1450) == .hz1450to3500)
        #expect(ShazamSignature.Band.of(hz: 3500) == .hz3500to5500)
        #expect(ShazamSignature.Band.of(hz: 5500) == .hz3500to5500)
        #expect(ShazamSignature.Band.of(hz: 5501) == nil)
    }
}
