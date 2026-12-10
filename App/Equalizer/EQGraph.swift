import Charts
import Equalizer
import SwiftUI

/// График (G10): «Коррекция», «Вкус», «Ручная» (если трогали), «Итог» на логарифмической оси 20 Hz – 20 kHz,
/// −15…+15 dB; «Было» (пунктир) — итог с прежним вкусом, только на экране итога подбора (спека 2026-12-07, §3.4).
struct EQGraph: View {
    let points: [Curve.Point]
    var showsManual = false
    /// Итог до подбора, dB на частотах `points`; пусто — слоя «Было» нет.
    var before: [Double] = []

    private static let ticks: [Double] = [20, 100, 1_000, 10_000]

    var body: some View {
        Chart {
            ForEach(points) { point in
                line(point, point.correction, "Коррекция")
                line(point, point.taste, "Вкус")
                if showsManual { line(point, point.manual, "Ручная") }
                line(point, point.total, "Итог")
            }
            ForEach(points.indices, id: \.self) { i in
                if i < before.count { line(points[i], before[i], "Было") }
            }
            RuleMark(y: .value("дБ", 0)).foregroundStyle(.secondary.opacity(0.4))
        }
        .chartXScale(domain: log10(20.0)...log10(20_000.0))
        .chartYScale(domain: -15...15)
        .chartXAxis {
            AxisMarks(values: Self.ticks.map { log10($0) }) { value in
                AxisGridLine()
                AxisValueLabel {
                    if let x = value.as(Double.self) { Text(EQFormat.hz(pow(10, x))) }
                }
            }
        }
        .chartYAxis {
            AxisMarks(values: [-12, -6, 0, 6, 12]) { value in
                AxisGridLine()
                AxisValueLabel {
                    if let y = value.as(Double.self) { Text(EQFormat.number(y, digits: 0, plus: true)) }
                }
            }
        }
        .chartForegroundStyleScale(domain: layers.map(\.0), range: layers.map(\.1))
        .accessibilityLabel("График эквалайзера")
    }

    /// Слои легенды: «Ручная» — только если ручные полосы трогали, «Было» — только если передано.
    private var layers: [(String, Color)] {
        [("Коррекция", .blue), ("Вкус", .orange)] + (showsManual ? [("Ручная", .green)] : []) + [("Итог", .white)]
            + (before.isEmpty ? [] : [("Было", .gray)])
    }

    private func line(_ point: Curve.Point, _ db: Double, _ layer: String) -> some ChartContent {
        LineMark(x: .value("Гц", log10(point.hz)), y: .value("дБ", max(-15, min(15, db))), series: .value("Слой", layer))
            .foregroundStyle(by: .value("Слой", layer))
            .lineStyle(StrokeStyle(lineWidth: layer == "Итог" ? 2.5 : 1.5, dash: layer == "Было" ? [4, 3] : []))
    }
}
