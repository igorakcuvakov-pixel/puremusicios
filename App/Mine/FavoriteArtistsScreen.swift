import SwiftUI
import Presentation

/// «Любимые исполнители ›»: все исполнители года местами (не только десять с корня) — место, круг, имя, сколько
/// слушал и движение против прошлого года (если в прошлом году что-то слушал). Тап — страница исполнителя.
struct FavoriteArtistsScreen: View {
    let period: StatsPeriod
    @Environment(AppModel.self) private var app
    @State private var ranking: [StatsRank]?
    @State private var previous: [StatsRank]?

    var body: some View {
        let stats = app.stats
        List {
            if let error = stats.loadError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .trackListItem()
            }
            ForEach(ranking ?? []) { rank in
                Button {
                    app.openArtist(FavoriteArtists.target(rank, library: app.artists))
                } label: {
                    FavoriteArtistRow(rank: rank, trend: ArtistTrend.of(rank, previous: previous),
                                      artwork: FavoriteArtists.artwork(rank, library: app.artists))
                }
                .buttonStyle(.plain)
                .trackListItem()
            }
        }
        .trackListStyle()
        .overlay {
            if let ranking, ranking.isEmpty {
                ContentUnavailableView("Пока никого", systemImage: "music.mic",
                                       description: Text("Послушай музыку — исполнители года соберутся здесь"))
            } else if ranking == nil, stats.loadError == nil {
                ProgressView()
            }
        }
        .navigationTitle("Любимые исполнители")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: stats.revision) {
            await stats.refresh()
            ranking = await stats.artistRanking(for: period) ?? ranking
            if let last = period.previous(calendar: stats.calendar) {
                previous = await stats.artistRanking(for: last)
            }
        }
    }
}

/// Строка: место (у первого — корона), круг, имя, время; справа — движение.
private struct FavoriteArtistRow: View {
    let rank: StatsRank
    let trend: ArtistTrend?
    let artwork: Artwork?

    var body: some View {
        HStack(spacing: 12) {
            Text("\(rank.rank)")
                .font(.headline.monospacedDigit())
                .frame(width: 30, alignment: .trailing)
            Group {
                if let artwork {
                    ArtworkSquare(artwork: artwork, variant: .thumbnail, cornerRadius: 0)
                } else {
                    InitialsCircle(name: rank.title)
                }
            }
            .frame(width: TrackRowStyle.artwork, height: TrackRowStyle.artwork)
            .clipShape(Circle())
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(rank.title).font(TrackRowStyle.titleFont).lineLimit(1)
                    if rank.rank == 1 {
                        Image(systemName: "crown.fill").font(.caption).foregroundStyle(CollectionPalette.gold)
                    }
                }
                Text(CollectionText.listeningTime(rank.seconds))
                    .font(TrackRowStyle.subtitleFont)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if let trend { TrendMark(trend: trend) }
        }
        .frame(minHeight: TrackRowStyle.height - 16)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Открыть страницу исполнителя")
    }
}
