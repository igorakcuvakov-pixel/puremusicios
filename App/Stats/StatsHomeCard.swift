import SwiftUI
import Library
import Presentation

/// Карточка «Итоги недели» / «Итоги месяца» на Главной (план 21): время, треки и исполнители периода, три обложки
/// топа. Период выбирает `StatsBoard.homeReport` (эта неделя, прошлая, этот месяц); показать нечего — карточки нет.
/// Тап — «Итоги» на этом периоде.
struct StatsHomeCard: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        if let report = app.stats.home {
            NavigationLink {
                StatsScreen(period: report.period)
            } label: {
                card(report)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 20)
            .accessibilityHint("Открыть итоги")
        }
    }

    private func card(_ report: StatsReport) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(StatsText.cardTitle(report.period.kind))
                    .font(.headline)
                Text(StatsText.title(report.period, calendar: app.stats.calendar, now: .now))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(StatsText.duration(report.totalSeconds))
                    .font(.title2.bold())
                    .padding(.top, 6)
                Text("\(StatsText.tracks(report.trackCount)) · \(StatsText.artists(report.artistCount))")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            covers(report)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(16)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    /// Обложки топа треков внахлёст.
    private func covers(_ report: StatsReport) -> some View {
        let ranks = StatsShareCard.coverRanks(report)
        return ZStack(alignment: .leading) {
            ForEach(Array(ranks.enumerated()), id: \.element.id) { index, rank in
                CoverImage(artwork: rank.artwork, size: 52)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color(uiColor: .secondarySystemBackground), lineWidth: 2))
                    .offset(x: CGFloat(index) * 26)
                    .zIndex(Double(-index))
            }
        }
        .frame(width: ranks.isEmpty ? 0 : 52 + CGFloat(ranks.count - 1) * 26, alignment: .leading)
        .accessibilityHidden(true)
    }
}
