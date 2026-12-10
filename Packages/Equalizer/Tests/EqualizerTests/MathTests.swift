import CEQ
import Equalizer
import Foundation
import Testing

struct MathTests {
    /// G10: 121 точка, 1/12 октавы, плюс 20 kHz.
    @Test func curveGrid() {
        #expect(Curve.frequencies.count == 121)
        #expect(Curve.frequencies.first == 20)
        #expect(Curve.frequencies.last == 20_000)
        #expect(abs(Curve.frequencies[119] - 19_330.5) <= 0.1)
    }

    /// Example A, шаг 6: слои на 20 Hz — коррекция +0,49, вкус +3,99, итог +10,57.
    @Test func curveLayers() throws {
        let point = try #require(Curve.layers(correction: ExampleA.correction, taste: ExampleA.taste,
                                              loudness: [ExampleA.loudness]).first)
        #expect(abs(point.correction - 0.49) <= 0.01)
        #expect(abs(point.taste - 3.992) <= 0.01)
        #expect(abs(point.total - 10.566) <= 0.01)
    }

    /// Example A, шаги 7–8: преамп −10,57, ΔL_eq +1,56, bypass −9,00.
    @Test func exampleAPreampAndBypass() {
        #expect(Preamp.grid.count == 480)
        #expect(abs(Preamp.compute(ExampleA.all) - -10.5655) <= 0.01)
        #expect(abs(Preamp.bypassOffset(ExampleA.all) - 1.5631) <= 0.01)
        #expect(abs(Preamp.bypassGain(ExampleA.all) - -9.00) <= 0.01)
    }

    /// Громкость на эталоне (без тонкомпенсации) и одна коррекция; пустой профиль — 0 и 0.
    @Test func preampTable() {
        let noLoudness = ExampleA.correction + ExampleA.taste
        #expect(abs(Preamp.maxBoost(noLoudness) - 4.4816) <= 0.01)
        #expect(abs(Preamp.bypassOffset(noLoudness) - 0.0356) <= 0.01)
        #expect(abs(Preamp.maxBoost(ExampleA.correction) - 2.8474) <= 0.01)
        #expect(abs(Preamp.bypassOffset(ExampleA.correction) - 0.0494) <= 0.01)
        let afterTest = ExampleA.correction + [Section(.lowShelf, 105, 3, q: 0.7), Section(.highShelf, 3000, 1, q: 0.7)]
        #expect(abs(Preamp.maxBoost(afterTest) - 3.4837) <= 0.01)
        #expect(Preamp.compute([]) == 0)
        #expect(Preamp.bypassOffset([]) == 0)
    }

    /// Узкий PK Q 8 +6 dB: максимум ровно на Fc — центры PK добавлены к сетке.
    @Test func narrowPeakUsesCenter() {
        let peak = [Section(.peak, 2400, 6, q: 8)]
        let atCenter = Section.responseDB(peak, at: 2400)
        let gridOnly = Preamp.grid.map { Section.responseDB(peak, at: $0) }.max()!
        #expect(abs(Preamp.maxBoost(peak) - 6.00) <= 0.01)
        #expect(Preamp.maxBoost(peak) == atCenter)
        #expect(gridOnly < atCenter - 0.001)
    }

    /// Тонкомпенсация (§7.1): ΔL и G, clamp.
    @Test func loudnessCompensation() {
        #expect(LoudnessComp.deltaL(reference: 0.625, volume: 0.375) == 12)
        #expect(abs(LoudnessComp.gain(deltaL: 12) - 6.24) <= 1e-9)
        #expect(LoudnessComp.deltaL(reference: 0.625, volume: 0.6875) == 0)
        #expect(LoudnessComp.deltaL(reference: 0.625, volume: 0.0625) == 24)
        #expect(abs(LoudnessComp.gain(deltaL: 24) - 12.48) <= 1e-9)
        #expect(LoudnessComp.section(gainDB: 6.24) == ExampleA.loudness)
    }

    /// ISO 226:2003, уравнение (1): Lp(f, Ln) для 29 частот 20 Hz–12,5 kHz.
    enum ISO226 {
        static let f: [Double] = [20, 25, 31.5, 40, 50, 63, 80, 100, 125, 160, 200, 250, 315, 400, 500, 630, 800, 1000,
                                  1250, 1600, 2000, 2500, 3150, 4000, 5000, 6300, 8000, 10_000, 12_500]
        static let af: [Double] = [0.532, 0.506, 0.480, 0.455, 0.432, 0.409, 0.387, 0.367, 0.349, 0.330, 0.315, 0.301,
                                   0.288, 0.276, 0.267, 0.259, 0.253, 0.250, 0.246, 0.244, 0.243, 0.243, 0.243, 0.242,
                                   0.242, 0.245, 0.254, 0.271, 0.301]
        static let lu: [Double] = [-31.6, -27.2, -23.0, -19.1, -15.9, -13.0, -10.3, -8.1, -6.2, -4.5, -3.1, -2.0, -1.1,
                                   -0.4, 0.0, 0.3, 0.5, 0.0, -2.7, -4.1, -1.0, 1.7, 2.5, 1.2, -2.1, -7.1, -11.2, -10.7, -3.1]
        static let tf: [Double] = [78.5, 68.7, 59.5, 51.1, 44.0, 37.5, 31.5, 26.5, 22.1, 17.9, 14.4, 11.4, 8.6, 6.2, 4.4,
                                   3.0, 2.2, 2.4, 3.5, 1.7, -1.3, -4.2, -6.0, -5.4, -1.5, 6.0, 12.6, 13.9, 12.3]

        static func lp(_ i: Int, phon: Double) -> Double {
            let a = 4.47e-3 * (pow(10, 0.025 * phon) - 1.15) + pow(0.4 * pow(10, (tf[i] + lu[i]) / 10 - 9), af[i])
            return 10 / af[i] * log10(a) - lu[i] + 94
        }
    }

    @Test func iso226Formula() {
        #expect(abs(ISO226.lp(7, phon: 40) - 64.37) <= 0.01)       // 100 Hz
        #expect(abs(ISO226.lp(4, phon: 40) - 77.78) <= 0.01)       // 50 Hz
    }

    /// LS1 130 Hz, G = 0,52 ΔL против ISO 226 при L_ref 80 phon: 18 частот 20 Hz–1 kHz, ΔL 6…30 → ≤ 0,82 dB.
    @Test func loudnessMatchesISO226() {
        var worst = 0.0
        for deltaL in [6.0, 12, 18, 24, 30] {
            let section = LoudnessComp.section(gainDB: LoudnessComp.gain(deltaL: deltaL))
            for i in 0..<18 {
                let need = ISO226.lp(i, phon: 80 - deltaL) - ISO226.lp(i, phon: 80) + deltaL
                worst = max(worst, abs(Section.responseDB([section], at: ISO226.f[i]) - need))
            }
        }
        #expect(worst <= 0.82)
    }

    @Test func format() {
        #expect(EQFormat.number(-10.566) == "−10,6")
        #expect(EQFormat.number(6.24, plus: true) == "+6,2")
        #expect(EQFormat.number(0.004) == "0")
        #expect(EQFormat.number(0.606, digits: 2) == "0,61")
        #expect(EQFormat.caption(loudnessDB: 6.24, volume: 0.375)
            == "Громкость как без эквалайзера · тонкомпенсация +6,2 дБ (громкость 6/16)")
        #expect(EQFormat.caption(loudnessDB: 0, volume: 1) == "Громкость как без эквалайзера")
        #expect(EQFormat.hz(105) == "105 Гц")
        #expect(EQFormat.hz(2400) == "2,4 кГц")
        #expect(EQFormat.hz(10_000) == "10 кГц")
    }
}
