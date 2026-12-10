import SwiftUI

/// Главная (редизайн A): карточка «Моя волна» (план 18), «Новые релизы» отслеживаемых (план 20), «Недавнее» из
/// журнала (план 03; журнал пуст — недавно добавленные) и «Перемешать всё». «Потянуть вниз» — проверить релизы.
struct HomeView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 26) {
                        WaveCard()
                            .padding(.horizontal, 20)
                        DailyCard()
                        NewReleasesShelf()
                        RecentShelf()
                        StatsHomeCard()
                        shuffleAll
                    }
                    .padding(.top, 8)
                    .padding(.bottom, 24)
                }
                .refreshable { await app.checkReleases(force: true) }
                // Тап по уведомлению о нескольких релизах — к «Новым релизам».
                .onChange(of: ReleaseNotifier.shared.revealShelf) {
                    withAnimation { proxy.scrollTo(NewReleasesShelf.anchor, anchor: .top) }
                }
            }
            .navigationTitle("Главная")
        }
        .trackMenu()
    }

    private var shuffleAll: some View {
        Button {
            app.play(app.tracks.shuffled(), startAt: 0)
        } label: {
            Label("Перемешать всё", systemImage: "shuffle")
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
        }
        .buttonStyle(.bordered)
        .disabled(app.tracks.isEmpty)
        .padding(.horizontal, 20)
    }
}
