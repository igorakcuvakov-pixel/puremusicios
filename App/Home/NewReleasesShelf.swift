import SwiftUI
import Library
import Presentation

/// «Новые релизы» на Главной (план 20): новые альбомы и синглы отслеживаемых исполнителей. Пусто (или никого не
/// отслеживаешь) — полки нет. Тап — наша страница альбома, метка «новое» снимается.
struct NewReleasesShelf: View {
    @Environment(AppModel.self) private var app

    /// Якорь прокрутки: уведомление о нескольких релизах открывает Главную у этой полки.
    static let anchor = "new-releases"

    var body: some View {
        let releases = app.follows.shelf
        if !releases.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("Новые релизы")
                    .font(.title3.bold())
                    .padding(.horizontal, 20)
                    .accessibilityAddTraits(.isHeader)
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(releases) { release in
                            Button {
                                app.openNewRelease(release)
                            } label: {
                                NewReleaseTile(release: release)
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint("Открыть релиз")
                        }
                    }
                    .padding(.horizontal, 20)
                }
                .scrollIndicators(.hidden)
            }
            .id(Self.anchor)
        }
    }
}

/// Обложка с меткой «новое», название, исполнитель, «Сингл · 27 нояб. 2026» (дата — только настоящая, иначе год).
private struct NewReleaseTile: View {
    let release: ShelfRelease

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ArtworkSquare(artwork: release.thumbnailURL.map { .remote($0) }, variant: .thumbnail, cornerRadius: 14)
                .frame(width: 132, height: 132)
                .overlay(alignment: .topLeading) {
                    if !release.opened {
                        Text("новое")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(.tint, in: Capsule())
                            .foregroundStyle(.white)
                            .padding(8)
                    }
                }
            Text(release.title)
                .font(.footnote.weight(.medium))
                .lineLimit(1)
                .padding(.top, 8)
            Text(release.artist)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.top, 2)
            Text(ReleaseCaption.text(kind: release.kind, date: release.releaseDate, year: release.year))
                .font(.caption)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .padding(.top, 1)
        }
        .frame(width: 132, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
