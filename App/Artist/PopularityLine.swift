import SwiftUI
import Presentation

/// Подпись строки на странице исполнителя: стрелка места с прошлого снимка (▲3 зелёным, ▼2 красным, «новое»),
/// прослушивания коротко («264 млн») и обычная серая подпись — одной строкой, шрифтом подписи `TrackListRow`.
/// Нет счётчика и стрелки — только подпись, как у всех строк.
struct PopularityLine: View {
    let popularity: TrackPopularity
    let subtitle: String

    var body: some View {
        HStack(spacing: 6) {
            if let change = popularity.change {
                RankChangeBadge(change: change)
            }
            Text(text)
                .font(TrackRowStyle.subtitleFont)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .accessibilityLabel(spoken)
        }
    }

    private var text: String {
        [popularity.plays.map(Formatting.plays), subtitle.isEmpty ? nil : subtitle].compactMap { $0 }
            .joined(separator: " · ")
    }

    private var spoken: String {
        [popularity.plays.map(Formatting.playsSpoken), subtitle.isEmpty ? nil : subtitle].compactMap { $0 }
            .joined(separator: ", ")
    }
}

/// Стрелка места: ▲ с числом мест — системным зелёным, ▼ — системным красным, «новое» — цветом акцента; мелко.
/// VoiceOver: «поднялся на 3», «опустился на 2», «новое».
struct RankChangeBadge: View {
    let change: RankChange

    var body: some View {
        Group {
            switch change {
            case .up(let places):
                arrow("arrowtriangle.up.fill", places).foregroundStyle(.green)
            case .down(let places):
                arrow("arrowtriangle.down.fill", places).foregroundStyle(.red)
            case .new:
                Text("новое").foregroundStyle(Color.accentColor)
            }
        }
        .font(.caption2.weight(.semibold).monospacedDigit())
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(change.accessibilityLabel)
    }

    private func arrow(_ symbol: String, _ places: Int) -> some View {
        HStack(spacing: 1) {
            Image(systemName: symbol)
                .imageScale(.small)
            Text("\(places)")
        }
    }
}
