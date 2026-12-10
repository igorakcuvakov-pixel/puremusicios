import SwiftUI
import Presentation

/// План 26: «Подкасты: N ч» — отдельной строкой «Итогов»; в остальных блоках подкастов нет.
struct StatsPodcastsLine: View {
    let seconds: Double

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "mic")
                .foregroundStyle(Color.accentColor)
            Text("Подкасты")
            Spacer()
            Text(StatsText.duration(seconds))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
    }
}
