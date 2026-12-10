import Accelerate
import CEQ
import Equalizer
import Testing

struct DesignTests {
    func expectClose(_ got: [Double], _ want: [Double], _ tolerance: Double = 1e-7) {
        #expect(got.count == want.count)
        for (g, w) in zip(got, want) { #expect(abs(g - w) <= tolerance, "\(got) vs \(want)") }
    }

    @Test func lowShelf48k() {
        expectClose(Section(.lowShelf, 105, 4, q: 0.7).coefficients(),
                    [1.00226761, -1.98246024, 0.98042839, -1.98250374, 0.98265249])
    }

    @Test func lowShelf44k() {
        expectClose(Section(.lowShelf, 105, 4, q: 0.7).coefficients(sampleRate: 44_100),
                    [1.00246833, -1.98090532, 0.97871607, -1.98095682, 0.98113291])
    }

    @Test func peak() {
        expectClose(Section(.peak, 2400, 3, q: 2).coefficients(),
                    [1.02517884, -1.78601936, 0.85275305, -1.78601936, 0.87793189])
    }

    @Test func firstOrderShelf() {
        let ls1 = Section(.firstOrderLowShelf, 130, 6.24, q: 0)
        expectClose(ls1.coefficients(), [1.00620811, -0.98197998, 0, -0.9881881, 0])
        #expect(abs(Section.responseDB([ls1], at: 0.001) - 6.24) <= 0.01)
        #expect(abs(Section.responseDB([ls1], at: 23_999.99)) <= 0.01)
    }

    @Test func identityAndOutOfRange() {
        expectClose(Section.identity.coefficients(), [1, 0, 0, 0, 0], 0)
        expectClose(Section(.peak, 30_000, 6, q: 1).coefficients(), [1, 0, 0, 0, 0], 0)   // выше Найквиста
    }

    /// Раскладка vDSP_biquadm: индекс (s·N + c)·5 — секция-major, канал-minor.
    @Test func vDSPLayoutIsSectionMajor() throws {
        var coeffs = [Double](repeating: 0, count: 20)
        let gains: [[Double]] = [[2, 3], [5, 7]]                  // [секция][канал]
        for s in 0..<2 { for c in 0..<2 { coeffs[(s * 2 + c) * 5] = gains[s][c] } }
        let setup = try #require(vDSP_biquadm_CreateSetup(coeffs, 2, 2))
        defer { vDSP_biquadm_DestroySetup(setup) }
        let buffer = ChannelBuffer([[1, 0, 0, 0], [1, 0, 0, 0]])
        buffer.withPointers { p in
            var ins: [UnsafePointer<Float>] = [UnsafePointer(p[0]!), UnsafePointer(p[1]!)]
            var outs: [UnsafeMutablePointer<Float>] = [p[0]!, p[1]!]
            vDSP_biquadm(setup, &ins, 1, &outs, 1, 4)            // на месте
        }
        #expect(buffer[0][0] == 10)                              // канал 0: 2 × 5
        #expect(buffer[1][0] == 21)                              // канал 1: 3 × 7
    }

    /// Знаки: y = b0x + b1x₁ + b2x₂ − a1y₁ − a2y₂, импульс через vDSP против прямой формы.
    @Test func vDSPSignsMatchDirectForm() throws {
        let c = Section(.lowShelf, 105, 4, q: 0.7).coefficients()
        let setup = try #require(vDSP_biquadm_CreateSetup(c, 1, 1))
        defer { vDSP_biquadm_DestroySetup(setup) }
        var impulse = [Float](repeating: 0, count: 256)
        impulse[0] = 1
        let buffer = ChannelBuffer([impulse])
        buffer.withPointers { p in
            var ins: [UnsafePointer<Float>] = [UnsafePointer(p[0]!)]
            var outs: [UnsafeMutablePointer<Float>] = [p[0]!]
            vDSP_biquadm(setup, &ins, 1, &outs, 1, 256)
        }
        var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0, worst = 0.0
        for n in 0..<256 {
            let x = Double(impulse[n])
            let y = c[0] * x + c[1] * x1 + c[2] * x2 - c[3] * y1 - c[4] * y2
            worst = max(worst, abs(y - Double(buffer[0][n])))
            (x2, x1, y2, y1) = (x1, x, y1, y)
        }
        #expect(worst <= 1e-6)
    }

    /// АЧХ профиля Example A (§5): 20 Hz +10,57, 1 kHz −0,50, 5,6 kHz −3,70.
    @Test func exampleAResponse() {
        let expected: [(Double, Double)] = [(20, 10.566), (50, 9.591), (100, 6.122), (1000, -0.501),
                                            (2400, 2.576), (5600, -3.695), (16_000, -2.643)]
        for (hz, db) in expected {
            #expect(abs(Section.responseDB(ExampleA.all, at: hz) - db) <= 0.01, "\(hz) Hz")
        }
        #expect(abs(Section.responseDB(ExampleA.correction, at: 20) - 0.49) <= 0.01)
        #expect(abs(Section.responseDB(ExampleA.taste, at: 20) - 3.992) <= 0.01)
        #expect(abs(Section.responseDB([ExampleA.loudness], at: 20) - 6.084) <= 0.01)
    }

    @Test func kWeighting() {
        #expect(abs(eq_kweight_db(1000) - 0.6977) <= 0.001)
        #expect(abs(eq_kweight_db(20) - -13.275) <= 0.01)
    }

    /// Лимитер, статика (§7.1): −2,5 → −2,5; −1,5 → −1,5625; −0,5 → −1,0625; +0,5 → −1,0.
    @Test func limiterStaticCurve() {
        for (x, out) in [(-2.5, -2.5), (-1.5, -1.5625), (-0.5, -1.0625), (0.5, -1.0), (0.8, -1.0)] {
            #expect(abs(x + eq_limiter_static_gr_db(x) - out) <= 1e-9, "\(x) dBFS")
        }
    }

    /// Офлайн-рендер: пустой каскад × −6 дБ; LSC против vDSP с теми же коэффициентами.
    @Test func offlineRender() throws {
        let noise = (0..<4800).map { _ in Float.random(in: -0.25...0.25) }
        let quiet = offline([], [noise], gainDB: -6)
        #expect(maxAbsDiff(quiet[0][...], noise.map { $0 * 0.5011872 }[...]) <= 1e-6)
        let shelf = Section(.lowShelf, 105, 6, q: 0.7)
        let reference = offline([shelf], [noise])
        let setup = try #require(vDSP_biquadm_CreateSetup(shelf.coefficients(), 1, 1))
        defer { vDSP_biquadm_DestroySetup(setup) }
        let buffer = ChannelBuffer([noise])
        buffer.withPointers { p in
            var ins: [UnsafePointer<Float>] = [UnsafePointer(p[0]!)]
            var outs: [UnsafeMutablePointer<Float>] = [p[0]!]
            vDSP_biquadm(setup, &ins, 1, &outs, 1, 4800)
        }
        #expect(maxAbsDiff(buffer[0][...], reference[0][...]) <= 1e-4)
    }
}
