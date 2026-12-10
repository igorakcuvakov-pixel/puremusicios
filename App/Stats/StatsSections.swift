import SwiftUI
import Library
import Presentation

/// Блоки «Итогов» (план 21). Каждый показывается, только если за ним есть данные.
struct StatsReportView: View {
    let report: StatsReport

    /// Год и всё время — топы по 10, неделя и месяц — по 5.
    private var limit: Int { report.period.kind == .year || report.period.kind == .all ? 10 : 5 }

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            StatsHero(report: report)
            if !report.topArtists.isEmpty {
                StatsArtistsRow(ranks: Array(report.topArtists.prefix(limit)))
            }
            if !report.topTracks.isEmpty {
                StatsRankList(title: "Треки", ranks: Array(report.topTracks.prefix(limit)))
            }
            if !report.topAlbums.isEmpty {
                StatsRankList(title: "Альбомы", ranks: Array(report.topAlbums.prefix(limit)))
            }
            if let discoveries = report.discoveries, !discoveries.isEmpty {
                StatsRankList(title: "Открытия", caption: "Исполнители, которых раньше не слушал",
                              ranks: Array(discoveries.prefix(limit)), round: true)
            }
            if report.heatmap.maxSeconds > 0 {
                StatsHeatmapView(heatmap: report.heatmap)
            }
            if report.bars.count > 1, report.bars.contains(where: { $0.value > 0 }) {
                StatsBarsView(kind: report.period.kind, bars: report.bars)
            }
            StatsDaysView(report: report)
            if report.sources.total > 0 {
                StatsSourcesView(sources: report.sources)
            }
            if let sound = report.sound {
                StatsSoundView(sound: sound)
            }
            if !report.outputs.isEmpty {
                StatsOutputsView(outputs: report.outputs)
            }
            if report.podcastSeconds > 0 {
                StatsPodcastsLine(seconds: report.podcastSeconds)      // план 26
            }
        }
    }
}

/// Заголовок блока.
struct StatsSectionTitle: View {
    let title: String
    var caption: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
            if let caption {
                Text(caption).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}

/// Подложка плиток и карточек.
struct StatsTile<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

/// Сколько всего: крупно время, ниже прослушивания, треки, исполнители. Год — «Твой год».
private struct StatsHero: View {
    let report: StatsReport

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if report.period.kind == .year, let start = report.period.start {
                Text("Твой \(Calendar.autoupdatingCurrent.component(.year, from: start))")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.tint)
            }
            let headline = StatsText.headline(report.totalSeconds)
            let exact = StatsText.duration(report.totalSeconds)
            Text(headline)
                .font(.system(size: 44, weight: .bold, design: .rounded))
                .accessibilityLabel("Слушал \(exact)")
            Text(headline == exact ? "музыки" : "музыки · \(exact)")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text([StatsText.count(report.listenCount, "прослушивание", "прослушивания", "прослушиваний"),
                  StatsText.tracks(report.trackCount), StatsText.artists(report.artistCount)].joined(separator: " · "))
                .font(.subheadline)
                .padding(.top, 4)
        }
    }
}

/// Топ исполнителей: круглые обложки их самого слушаемого трека, лента.
private struct StatsArtistsRow: View {
    let ranks: [StatsRank]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            StatsSectionTitle(title: "Исполнители")
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(ranks) { rank in
                        VStack(spacing: 6) {
                            ArtworkSquare(artwork: rank.artwork, variant: .medium, cornerRadius: 48)
                                .frame(width: 96, height: 96)
                                .clipShape(Circle())
                                .overlay(alignment: .topLeading) {
                                    Text("\(rank.rank)")
                                        .font(.caption.weight(.bold))
                                        .frame(width: 24, height: 24)
                                        .background(.tint, in: Circle())
                                        .foregroundStyle(.black)
                                }
                            Text(rank.title)
                                .font(.footnote.weight(.medium))
                                .lineLimit(1)
                            Text(StatsText.times(rank.count))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .frame(width: 100)
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
    }
}

/// Топ строками: место, обложка, название, подпись, сколько раз.
private struct StatsRankList: View {
    let title: String
    var caption: String?
    let ranks: [StatsRank]
    var round = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            StatsSectionTitle(title: title, caption: caption)
            VStack(spacing: 10) {
                ForEach(ranks) { rank in
                    HStack(spacing: 12) {
                        Text("\(rank.rank)")
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 22, alignment: .trailing)
                        CoverImage(artwork: rank.artwork, size: 48)
                            .clipShape(round ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: 8)))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(rank.title).lineLimit(1)
                            if let subtitle = rank.subtitle, !round {
                                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        Spacer(minLength: 8)
                        Text(StatsText.times(rank.count))
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

/// Час × день недели: чем ярче клетка, тем больше слушал.
private struct StatsHeatmapView: View {
    let heatmap: StatsHeatmap

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            StatsSectionTitle(title: "Когда слушаешь", caption: heatmap.peakText)
            VStack(spacing: 3) {
                ForEach(0..<7, id: \.self) { row in
                    HStack(spacing: 2) {
                        Text(heatmap.rowTitles[row])
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .frame(width: 22, alignment: .leading)
                        ForEach(0..<24, id: \.self) { hour in
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .fill(Color.accentColor.opacity(opacity(heatmap.cells[row][hour])))
                                .aspectRatio(1, contentMode: .fit)
                                .frame(maxWidth: .infinity)
                        }
                    }
                }
                HStack(spacing: 0) {
                    Color.clear.frame(width: 24, height: 1)
                    ForEach([0, 6, 12, 18], id: \.self) { hour in
                        Text("\(hour)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(heatmap.peakText ?? "Когда слушаешь")
        }
    }

    private func opacity(_ seconds: Double) -> Double {
        guard heatmap.maxSeconds > 0, seconds > 0 else { return 0.08 }
        return 0.2 + 0.8 * seconds / heatmap.maxSeconds
    }
}

/// Столбики: по дням недели, по числам месяца, по месяцам года, по годам.
private struct StatsBarsView: View {
    let kind: StatsPeriodKind
    let bars: [StatsBar]

    var body: some View {
        let top = bars.map(\.value).max() ?? 0
        let peak = bars.max { $0.value < $1.value }
        VStack(alignment: .leading, spacing: 12) {
            StatsSectionTitle(title: title, caption: peak.map { "Больше всего — \(peakLabel($0)): \(StatsText.duration($0.value))" })
            HStack(alignment: .bottom, spacing: kind == .month ? 2 : 6) {
                ForEach(Array(bars.enumerated()), id: \.offset) { index, bar in
                    VStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(bar.value > 0 ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary))
                            .frame(height: max(3, 110 * (top > 0 ? bar.value / top : 0)))
                        Text(showsLabel(index) ? bar.label : " ")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 140, alignment: .bottom)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(peak.map { "Больше всего — \(peakLabel($0))" } ?? title)
        }
    }

    private var title: String {
        switch kind {
        case .week, .month: "По дням"
        case .year: "По месяцам"
        case .all: "По годам"
        }
    }

    private func peakLabel(_ bar: StatsBar) -> String {
        kind == .month ? "\(bar.label)-го" : bar.label
    }

    /// У месяца подписи через пять дней, иначе — все.
    private func showsLabel(_ index: Int) -> Bool {
        kind != .month || index == 0 || (index + 1) % 5 == 0
    }
}

/// Дни с музыкой, самая длинная серия и серия по сегодня.
private struct StatsDaysView: View {
    let report: StatsReport

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            StatsSectionTitle(title: "Дни с музыкой")
            HStack(spacing: 12) {
                StatsTile {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(report.activeDays)").font(.title.bold())
                        Text(StatsText.count(report.activeDays, "день", "дня", "дней") + " с музыкой")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let streak = report.longestStreak, streak.days > 1 {
                    StatsTile {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(streak.days)").font(.title.bold())
                            Text("подряд — самая длинная серия").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if let current = report.currentStreak, current > 1 {
                Label("Сейчас — \(StatsText.days(current)) подряд", systemImage: "flame")
                    .font(.subheadline)
            }
            if let skips = report.skips {
                StatsTile {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Пропускаешь \(StatsText.percent(skips.rate))")
                            .font(.headline)
                        Text(skipsCaption(skips)).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func skipsCaption(_ skips: StatsSkips) -> String {
        let base = "\(skips.skipped) из \(skips.plays) запусков"
        guard let position = skips.averagePosition else { return base }
        return base + " · в среднем на \(Formatting.duration(Int(position)))"
    }
}

/// Своё, потоки, радио: полоса долей и подписи.
private struct StatsSourcesView: View {
    let sources: StatsSources

    private var parts: [(title: String, seconds: Double, color: Color)] {
        [("Своё", sources.library, .accentColor), ("Потоки", sources.stream, .teal), ("Радио и волна", sources.radio, .purple)]
            .filter { $0.1 > 0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            StatsSectionTitle(title: "Откуда звучало", caption: "Своё — скачанное в библиотеку")
            GeometryReader { geometry in
                HStack(spacing: 2) {
                    ForEach(parts, id: \.title) { part in
                        part.color.frame(width: max(2, geometry.size.width * part.seconds / sources.total - 2))
                    }
                }
            }
            .frame(height: 14)
            .clipShape(Capsule())
            HStack(spacing: 16) {
                ForEach(parts, id: \.title) { part in
                    HStack(spacing: 6) {
                        Circle().fill(part.color).frame(width: 8, height: 8)
                        Text("\(part.title) \(StatsText.percent(part.seconds / sources.total))")
                            .font(.footnote)
                    }
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Темп и тональность по анализу.
private struct StatsSoundView: View {
    let sound: StatsSound

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            StatsSectionTitle(title: "Темп и тональность",
                              caption: "По анализу: \(max(sound.withTempo, sound.withKey)) из \(sound.listens) прослушиваний")
            if let line = headline {
                Text(line).font(.headline)
            }
            if !sound.tempoBins.isEmpty {
                let top = sound.tempoBins.map(\.value).max() ?? 0
                HStack(alignment: .bottom, spacing: 8) {
                    ForEach(sound.tempoBins) { bin in
                        VStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(bin.value > 0 ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary))
                                .frame(height: max(3, 70 * (top > 0 ? bin.value / top : 0)))
                            Text(bin.label).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                .minimumScaleFactor(0.7)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .frame(height: 96, alignment: .bottom)
                Text("BPM").font(.caption2).foregroundStyle(.tertiary)
            }
            if !sound.topKeys.isEmpty {
                HStack(spacing: 8) {
                    ForEach(sound.topKeys) { key in
                        Text("\(key.label) · \(Int(key.value))")
                            .font(.footnote.monospacedDigit())
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
                    }
                }
            }
            if let minor = sound.minorShare {
                Text("Минор \(StatsText.percent(minor)) · мажор \(StatsText.percent(1 - minor))")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// «В среднем 118 BPM, чаще всего 8A».
    private var headline: String? {
        let parts = [sound.averageBPM.map { "в среднем \(Int($0.rounded())) BPM" },
                     sound.topKeys.first.map { "чаще всего \($0.label)" }].compactMap { $0 }
        guard let first = parts.first else { return nil }
        return ([first.prefix(1).uppercased() + first.dropFirst()] + parts.dropFirst()).joined(separator: ", ")
    }
}

/// Выходы: наушники, машина, динамик…
private struct StatsOutputsView: View {
    let outputs: [StatsOutput]

    var body: some View {
        let total = outputs.reduce(0) { $0 + $1.seconds }
        VStack(alignment: .leading, spacing: 12) {
            StatsSectionTitle(title: "Где слушаешь")
            VStack(spacing: 10) {
                ForEach(outputs, id: \.route) { output in
                    HStack(spacing: 12) {
                        Image(systemName: icon(output.route))
                            .foregroundStyle(.tint)
                            .frame(width: 26)
                        Text(StatsText.route(output.route))
                        Spacer()
                        Text(StatsText.percent(total > 0 ? output.seconds / total : 0))
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func icon(_ route: ListeningRoute) -> String {
        switch route {
        case .headphones: "headphones"
        case .bluetooth: "wave.3.right"
        case .car: "car"
        case .airplay: "airplayaudio"
        case .speaker: "iphone"
        case .other: "hifispeaker"
        }
    }
}
