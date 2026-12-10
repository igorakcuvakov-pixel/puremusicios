import SwiftUI
import Library
import Presentation

/// «Поделиться» (план 21): картинка-карточка периода — время, прослушивания, исполнители, дни, топ-3 с обложками,
/// темп и тональность. Без окружения приложения: рисуется ImageRenderer'ом, обложки приходят готовыми картинками.
/// Цвета — сцена макета A (#d85a30), как у карточки «Моя волна».
struct StatsShareCard: View {
    let report: StatsReport
    let periodTitle: String
    let covers: [UIImage]

    static let size = CGSize(width: 360, height: 480)

    /// Треки топа, чьи обложки лягут на карточку (до трёх, только с обложкой).
    static func coverRanks(_ report: StatsReport) -> [StatsRank] {
        Array(report.topTracks.filter { $0.coverSHA256 != nil || $0.artworkURL != nil }.prefix(3))
    }

    var body: some View {
        let scene = CoverPalette.scene(CoverPalette.fallback)
        ZStack(alignment: .topLeading) {
            Color(scene.hero)
            Circle()
                .fill(Color(scene.heroRing))
                .frame(width: 260, height: 260)
                .offset(x: 170, y: -90)
            Circle()
                .fill(Color(scene.heroDot))
                .frame(width: 90, height: 90)
                .offset(x: 250, y: 40)
            VStack(alignment: .leading, spacing: 0) {
                Text("Н.Музыка · Итоги")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color(scene.text))
                Text(periodTitle)
                    .font(.title3.bold())
                    .foregroundStyle(.white)
                    .padding(.top, 2)
                Text(StatsText.headline(report.totalSeconds))
                    .font(.system(size: 56, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(.top, 18)
                Text(numbers)
                    .font(.subheadline)
                    .foregroundStyle(Color(scene.text))
                    .padding(.top, 2)
                if !covers.isEmpty {
                    HStack(spacing: 10) {
                        ForEach(Array(covers.enumerated()), id: \.offset) { _, image in
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 96, height: 96)
                                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                    }
                    .padding(.top, 22)
                }
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(report.topTracks.prefix(3)) { rank in
                        Text("\(rank.rank). \(rank.title)" + (rank.subtitle.map { " — \($0)" } ?? ""))
                            .lineLimit(1)
                    }
                    if let artist = report.topArtists.first {
                        Text("Исполнитель: \(artist.title)").lineLimit(1).padding(.top, 4)
                    }
                    if let sound = soundLine {
                        Text(sound).lineLimit(1)
                    }
                }
                .font(.footnote)
                .foregroundStyle(.white)
                .padding(.top, 16)
                Spacer(minLength: 0)
            }
            .padding(24)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .clipped()                     // без скруглений: углы картинки не прозрачные
    }

    private var numbers: String {
        [StatsText.count(report.listenCount, "прослушивание", "прослушивания", "прослушиваний"),
         StatsText.artists(report.artistCount), StatsText.days(report.activeDays)].joined(separator: " · ")
    }

    /// «118 BPM · чаще всего 8A»; анализа мало — nil.
    private var soundLine: String? {
        guard let sound = report.sound else { return nil }
        let parts = [sound.averageBPM.map { "\(Int($0.rounded())) BPM" }, sound.topKeys.first.map { "чаще всего \($0.label)" }]
            .compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
