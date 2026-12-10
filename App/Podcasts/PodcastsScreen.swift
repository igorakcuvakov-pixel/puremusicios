import SwiftUI
import Library
import Presentation
import Settings

/// План 26: «Подкасты» — длинные видео отдельно от музыки. Наверху «Продолжить» (начатый, слушали последним), ниже —
/// все в выбранном порядке. Тап — играть с места остановки; кольцо — сколько прослушано; свайп вправо — отметка
/// «прослушано», влево — удалить.
struct PodcastsScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(SettingsStore.self) private var settings
    @AppStorage(PodcastSortKey.defaultsKey) private var sortRaw = PodcastSortKey.dateAdded.rawValue

    var body: some View {
        let key = PodcastSortKey(rawValue: sortRaw) ?? .dateAdded
        let items = PodcastShelf.items(app.podcasts, states: app.podcastStates, sort: key)
        let resume = PodcastShelf.continueItem(items)
        List {
            if let resume {
                Section("Продолжить") {
                    PodcastRow(item: resume)
                }
            }
            if !items.isEmpty {
                Section {
                    ForEach(items) { item in
                        PodcastRow(item: item)
                    }
                } header: {
                    if resume != nil { Text("Все") }
                }
            }
        }
        .overlay {
            if items.isEmpty {
                ContentUnavailableView {
                    Label("Подкастов пока нет", systemImage: "mic")
                } description: {
                    Text(settings[.podcastsAuto]
                         ? "Видео с YouTube длиннее \(settings[.podcastsThreshold]) мин — интервью, лекции, подкасты — попадают сюда сами. Любой трек можно перевести сюда из меню «⋯»."
                         : "Любой трек можно перевести сюда из меню «⋯». Автоматически — в «Настройки» → «Подкасты».")
                }
            }
        }
        .navigationTitle("Подкасты")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Сортировка", selection: $sortRaw) {
                        ForEach(PodcastSortKey.allCases) { key in
                            Text(key.titleRU).tag(key.rawValue)
                        }
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                }
                .accessibilityLabel("Сортировка")
                .disabled(items.isEmpty)
            }
        }
    }
}

/// Строка подкаста: обложка, название, канал и остаток, кольцо прослушанного, «⋯».
struct PodcastRow: View {
    let item: PodcastItem
    @Environment(AppModel.self) private var app

    var body: some View {
        let current = app.player.current?.id == item.id
        HStack(spacing: 12) {
            Button {
                app.playPodcast(item.track)
            } label: {
                HStack(spacing: 12) {
                    CoverImage(sha256: item.track.coverSHA256, size: 48)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.track.title)
                            .lineLimit(2)
                            .foregroundStyle(current ? Color.accentColor : (item.isPlayed ? .secondary : .primary))
                        Text([item.track.artistName, PodcastShelf.caption(item)].compactMap { $0 }
                                .joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    PodcastProgressRing(progress: item.progress, played: item.isPlayed)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(item.isInProgress ? "Продолжить" : "Играть")
            TrackMenuButton(track: item.track)
        }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                app.setPodcastPlayed(item.track, !item.isPlayed)
            } label: {
                Label(item.isPlayed ? "Не прослушано" : "Прослушано",
                      systemImage: item.isPlayed ? "circle" : "checkmark.circle")
            }
            .tint(.blue)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button(role: .destructive) {
                app.delete(trackID: item.id)
            } label: {
                Label("Удалить", systemImage: "trash")
            }
        }
    }
}

/// Кольцо прослушанного: доля — дугой; прослушано — галочка.
struct PodcastProgressRing: View {
    let progress: Double
    let played: Bool

    var body: some View {
        ZStack {
            if played {
                Image(systemName: "checkmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            } else {
                Circle().stroke(Color.secondary.opacity(0.25), lineWidth: 3)
                Circle()
                    .trim(from: 0, to: progress)
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
        }
        .frame(width: 22, height: 22)
        .accessibilityElement()
        .accessibilityLabel(played ? "Прослушано" : "Прослушано \(Int((progress * 100).rounded())) %")
    }
}
