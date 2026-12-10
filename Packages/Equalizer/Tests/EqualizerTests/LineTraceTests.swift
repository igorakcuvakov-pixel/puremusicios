@testable import Equalizer
import Foundation
import Testing

/// Example A спеки 2026-12-07 целиком: ответы t подаются сценарием, числа — из таблицы шагов 1–12.
struct LineTraceTests {
    struct Row {
        let from: [Double], to: [Double], t: Double, chosen: [Double], n: Int, m: Int, ei: Double?, mean: Double
    }

    static let rows: [Row] = [
        Row(from: [-4, 0, 0, 0, 0], to: [6, 0, 0, 0, 0], t: 0.675, chosen: [2.75, 0, 0, 0, 0], n: 4, m: 3, ei: nil,
            mean: 0.0917),
        Row(from: [2.75, 0, 0, -3, 0], to: [2.75, 0, 0, 3, 0], t: 0.250, chosen: [2.75, 0, 0, -1.5, 0], n: 7, m: 6,
            ei: nil, mean: 0.1498),
        Row(from: [2.75, 0, -2.5, -1.5, 0], to: [2.75, 0, 2.5, -1.5, 0], t: 0.675, chosen: [2.75, 0, 0.88, -1.5, 0],
            n: 10, m: 9, ei: nil, mean: 0.1966),
        Row(from: [2.75, -2.5, 0.88, -1.5, 0], to: [2.75, 2.5, 0.88, -1.5, 0], t: 0.100,
            chosen: [2.75, -2, 0.88, -1.5, 0], n: 13, m: 12, ei: nil, mean: 0.2171),
        Row(from: [2.75, -2, 0.88, -1.5, -3], to: [2.75, -2, 0.88, -1.5, 3], t: 0.550,
            chosen: [2.75, -2, 0.88, -1.5, 0.30], n: 16, m: 15, ei: nil, mean: 0.2521),
        Row(from: [2.76, -2.15, 0.94, -1.57, 0.35], to: [2.69, -0.64, 0.31, -0.91, -0.11], t: 0.625,
            chosen: [2.72, -1.21, 0.54, -1.15, 0.06], n: 18, m: 17, ei: 0.0300, mean: 0.2711),
        Row(from: [2.92, -1.15, 0.47, -0.99, 0.03], to: [0.89, -1.69, 1.20, -2.61, 0.37], t: 0.150,
            chosen: [2.62, -1.23, 0.58, -1.24, 0.08], n: 20, m: 19, ei: 0.0181, mean: 0.2844),
        Row(from: [2.56, -1.12, 0.47, -1.29, 0.02], to: [4.12, -1.98, 1.26, 0.02, 0.40], t: 0.325,
            chosen: [3.07, -1.40, 0.72, -0.86, 0.15], n: 22, m: 21, ei: 0.0177, mean: 0.2950),
        Row(from: [2.45, -1.16, 0.58, -1.08, 0.03], to: [5.15, -1.61, 0.19, -1.86, 0.35], t: 0.500,
            chosen: [3.80, -1.39, 0.39, -1.47, 0.19], n: 24, m: 23, ei: 0.0161, mean: 0.2991),
        Row(from: [2.64, -1.10, 0.67, -1.19, 0.02], to: [3.42, -2.18, -0.58, -0.87, 0.44], t: 0.075,
            chosen: [2.70, -1.18, 0.58, -1.16, 0.05], n: 26, m: 24, ei: 0.0164, mean: 0.3099),
        Row(from: [2.47, -1.19, 0.50, -1.10, 0.07], to: [4.74, -1.07, 1.29, -1.76, -0.11], t: 0.250,
            chosen: [3.04, -1.16, 0.70, -1.26, 0.02], n: 28, m: 26, ei: 0.0166, mean: 0.3192),
        Row(from: [2.69, -1.24, 0.55, -1.20, -0.12], to: [2.77, -0.66, 0.78, -0.83, 1.59], t: 0.475,
            chosen: [2.73, -0.96, 0.66, -1.02, 0.69], n: 30, m: 28, ei: 0.0143, mean: 0.3244),
    ]

    static func near(_ x: [Double], _ y: [Double], _ tolerance: Double) -> Bool {
        zip(x, y).allSatisfy { abs($0 - $1) <= tolerance }
    }

    /// Шаги 1–12: e0, e1, x_c ± 0,05 dB; n/m; EI_k ± 5e−4; μ(x⁺) ± 5e−4; стоп на 12; итог (+2,7; −1,2; +0,6; −1,2; +0,1).
    @Test func exampleATrace() throws {
        var session = LineSession()
        var rng = FixedRandom()
        for (k, row) in Self.rows.enumerated() {
            let line = session.nextLine(using: &rng)
            #expect(Self.near(LineCube.db(line.from), row.from, 0.05), "шаг \(k + 1): e0")
            #expect(Self.near(LineCube.db(line.to), row.to, 0.05), "шаг \(k + 1): e1")
            #expect(Self.near(line.db(at: row.t), row.chosen, 0.05), "шаг \(k + 1): x_c")
            if let ei = row.ei {
                #expect(abs((line.ei ?? .nan) - ei) <= 5e-4, "шаг \(k + 1): EI")
            } else {
                #expect(line.ei == nil)
            }
            #expect(!session.isFinished)
            try session.answer(t: row.t)
            #expect(session.points.count == row.n && session.comparisons.count == row.m, "шаг \(k + 1): n/m")
            #expect(abs(session.model!.mean(session.plus) - row.mean) <= 5e-4, "шаг \(k + 1): μ(x⁺)")
        }
        #expect(session.isFinished && session.stepsDone == 12)
        #expect(Self.near(LineCube.db(session.plus), [2.6971, -1.1798, 0.5760, -1.1625, 0.0511], 1e-3))
        #expect(session.resultDB == [2.7, -1.2, 0.6, -1.2, 0.1])
    }
}
