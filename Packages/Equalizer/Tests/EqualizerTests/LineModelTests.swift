@testable import Equalizer
import Foundation
import Testing

/// Модель подбора поиском по линии (спека 2026-12-07, §4.4, §7.1).
struct LineModelTests {
    /// Бас +2,75 → u 0,675 и обратно; нейтраль u0.
    @Test func normalization() {
        let u = LineCube.unit([2.75, 0, 0, 0, 0])
        #expect(abs(u[0] - 0.675) < 1e-12)
        #expect(abs(LineCube.db(u)[0] - 2.75) < 1e-12)
        #expect(LineCube.neutral == [0.4, 0.5, 0.5, 0.5, 0.5])
        #expect(LineCube.unit([6, -2.5, -2.5, -3, -3]) == [1, 0, 0, 0, 0])
        #expect(EQConstants.lineAxes.map(\.id) == ["bass", "warmth", "presence", "high", "air"])
        #expect(EQConstants.lineAxes[1].section(0) == .identity)
        #expect(EQConstants.lineAxes[1].section(-1.2) == Section(.peak, 250, -1.2, q: 0.9))
    }

    /// Косинус кривых при +3 dB на сетке 1/48 октавы 20 Hz – 20 kHz (§4.2): 0,161 / 0,378 / 0,153.
    @Test func axesOverlap() {
        let grid = (0...478).map { 20 * pow(2, Double($0) / 48) } + [20_000.0]
        func curve(_ axis: Int) -> [Double] {
            grid.map { Section.responseDB([EQConstants.lineAxes[axis].section(3)], at: $0) }
        }
        func cosine(_ x: [Double], _ y: [Double]) -> Double {
            zip(x, y).map(*).reduce(0, +)
                / (x.map { $0 * $0 }.reduce(0, +).squareRoot() * y.map { $0 * $0 }.reduce(0, +).squareRoot())
        }
        #expect(abs(cosine(curve(0), curve(1)) - 0.161) <= 0.005)
        #expect(abs(cosine(curve(2), curve(3)) - 0.378) <= 0.005)
        #expect(abs(cosine(curve(3), curve(4)) - 0.153) <= 0.005)
    }

    /// k(u0, бас +2,75) = 0,034385; m(бас +2,75) = −0,00605; m(угол (+6; −2,5; −2,5; −3; −3)) = −0,1088 (§4.4.2).
    @Test func kernelAndPrior() {
        let c = LineCube.unit([2.75, 0, 0, 0, 0])
        #expect(abs(LineModel.kernel(LineCube.neutral, c) - 0.034385) < 1e-6)
        #expect(abs(LineModel.priorMean(c) - -0.00605) < 1e-6)
        #expect(abs(LineModel.priorMean(LineCube.unit([6, -2.5, -2.5, -3, -3])) - -0.1088) < 1e-6)
        #expect(LineModel.priorMean(LineCube.neutral) == 0)
    }

    /// Ничья при z = 0: Φ(0,5) − Φ(−0,5) = 0,383 (D3).
    @Test func tieLikelihood() {
        #expect(abs(LineModel.probability(0, tie: true) - 0.383) < 1e-3)
        #expect(abs(LineModel.probability(0, tie: false) - 0.5) < 1e-12)
        // Пробит машины не изменился: тот же вклад через общий terms(z:lo:hi:).
        let old = PreferenceModel.terms(d: 0.3, answer: 1)
        let new = PreferenceModel.terms(z: 0.3, lo: 0.5, hi: 1.5)
        #expect(old.g == new.g && old.h == new.h)
    }

    /// Шаг 1 Example A: точки x_c, e0, e1, x⁺ = u0; x_c ≻ каждой. f̂ = (0,0917; −0,0660; 0,0422; 0,0473), 5 итераций.
    @Test func laplaceStep1() throws {
        let points = [LineCube.unit([2.75, 0, 0, 0, 0]), LineCube.unit([-4, 0, 0, 0, 0]), LineCube.unit([6, 0, 0, 0, 0]),
                      LineCube.neutral]
        let model = try LineModel(points: points, comparisons: [.init(0, beats: 1), .init(0, beats: 2), .init(0, beats: 3)])
        for (f, expected) in zip(model.f, [0.0917, -0.0660, 0.0422, 0.0473]) { #expect(abs(f - expected) < 1e-4) }
        #expect(model.iterations <= 6)
        #expect(model.bestIndex == 0)
        #expect(abs(model.mean(points[0]) - 0.0917) < 1e-4)
        #expect(model.covariance(points[0], points[0]) < LineModel.kernel(points[0], points[0]))
    }

    /// Не сошлось — ошибка, а не подставное значение (D8).
    @Test func fitFailsHonestly() {
        let points = [LineCube.neutral, LineCube.unit([6, 0, 0, 0, 0])]
        #expect(throws: LineModel.FitError.notFinite) {
            try LineModel(points: points, comparisons: [.init(0, beats: 1)], start: [.nan, .nan], jitter: .nan)
        }
    }

    /// LU с выбором ведущего: A·x = b и Aᵀ·x = b; вырожденная — nil.
    @Test func luSolves() throws {
        let a: [Double] = [0, 2, 1, 1, 1, 0, 3, 0, 1]
        let lu = try #require(LUDecomposition(a, n: 3))
        for (x, e) in zip(lu.solve([7, 3, 6]), [1.0, 2, 3]) { #expect(abs(x - e) < 1e-12) }
        for (x, e) in zip(lu.solveTransposed([11, 4, 4]), [1.0, 2, 3]) { #expect(abs(x - e) < 1e-12) }
        #expect(LUDecomposition([1, 2, 2, 4], n: 2) == nil)
    }

    /// Холтон: основания 2, 3, 5, 7, 11, индекс — целое ≥ 1 (решение 3 плана 31).
    @Test func haltonPoints() {
        let one = LineModel.halton(1)
        for (x, e) in zip(one, [1.0 / 2, 1.0 / 3, 1.0 / 5, 1.0 / 7, 1.0 / 11]) { #expect(abs(x - e) < 1e-15) }
        #expect(LineModel.halton(21)[0] == 0.65625)            // 21 = 10101₂ → 0,10101₂
    }

    /// Те же данные — тот же x^EI до бита; x^EI в кубе; EI ≥ 0, в самом x⁺ ≈ 0.
    @Test func eiSearchDeterministic() throws {
        let points = [LineCube.unit([2.75, 0, 0, 0, 0]), LineCube.unit([-4, 0, 0, 0, 0]), LineCube.unit([6, 0, 0, 0, 0]),
                      LineCube.neutral]
        let model = try LineModel(points: points, comparisons: [.init(0, beats: 1), .init(0, beats: 2), .init(0, beats: 3)])
        let plus = points[model.bestIndex]
        let first = model.argmaxEI(plus: plus), second = model.argmaxEI(plus: plus)
        #expect(first == second)
        #expect(first.x.allSatisfy { (0...1).contains($0) })
        #expect(first.ei > 0 && first.evaluations > 1_088)
        #expect(model.expectedImprovement(at: plus, over: plus) < 1e-5)
        #expect(abs(model.expectedImprovement(at: first.x, over: plus) - first.ei) < 1e-15)
    }
}
