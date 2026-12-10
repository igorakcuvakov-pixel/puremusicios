import SwiftUI
import Library
import Presentation

/// «Плейлист дня» (план 22): шапка (коллаж, дата, «25 треков · 1 ч 32 мин»), «Слушать», «Перемешать», «Обновить»,
/// «Сохранить как плейлист»; строки — тап играет день с неё, ♥ кнопкой или свайпом, долгое нажатие — меню трека или
/// строки.
struct DailyScreen: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let daily = app.daily
        List {
            if let today = daily.today {
                DailyHeader(today: today)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                Section {
                    ForEach(Array(today.items.enumerated()), id: \.element.id) { index, item in
                        DailyRow(item: item) { app.playDaily(startAt: index) }
                            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                                LikeSwipe(target: item.listTarget)
                            }
                    }
                }
            }
        }
        .trackListStyle()
        .overlay {
            if daily.today == nil {
                if let failure = daily.failure {
                    ContentUnavailableView("Плейлист дня не собрался", systemImage: "music.note.list",
                                           description: Text(failure))
                } else {
                    ProgressView("Собираю на сегодня…")
                }
            }
        }
        .navigationTitle("Плейлист дня")
        .navigationBarTitleDisplayMode(.inline)
        // Открытый экран дня — его новое вперёд в предзагрузке.
        .onAppear { app.showsDailyScreen = true }
        .onDisappear { app.showsDailyScreen = false }
    }
}

/// Шапка: коллаж, дата и длительность, пометка «без нового», причина сбоя «Обновить», четыре действия.
private struct DailyHeader: View {
    let today: DailyPlaylist.Today
    @Environment(AppModel.self) private var app
    @State private var saving = false

    var body: some View {
        let daily = app.daily
        VStack(spacing: 10) {
            CollageView(covers: Collage.covers(today.items.map(\.cover)))
                .frame(width: 200, height: 200)
                .shadow(color: .black.opacity(0.25), radius: 12, y: 6)
            Text("Плейлист дня")
                .font(.title2.bold())
            Text("\(today.title) · \(today.caption)")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            if let note = daily.note {
                Text(note).font(.footnote).foregroundStyle(.secondary)
            }
            if let failure = daily.failure {
                Text(failure)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
            }
            HStack(spacing: 12) {
                Button {
                    app.playDaily()
                } label: {
                    Label("Слушать", systemImage: "play.fill").frame(maxWidth: .infinity)
                }
                Button {
                    app.playDaily(shuffled: true)
                } label: {
                    Label("Перемешать", systemImage: "shuffle").frame(maxWidth: .infinity)
                }
            }
            .controlSize(.large)
            .padding(.top, 4)
            HStack(spacing: 12) {
                Button {
                    Task { await daily.refresh() }
                } label: {
                    Group {
                        if daily.isBuilding {
                            ProgressView()
                        } else {
                            Label("Обновить", systemImage: "arrow.clockwise")
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .disabled(daily.isBuilding)
                .accessibilityLabel(daily.isBuilding ? "Собираю заново" : "Обновить")
                .accessibilityHint("Собрать плейлист дня заново")
                Button {
                    saving = true
                    Task {
                        await app.saveDailyAsPlaylist()
                        saving = false
                    }
                } label: {
                    Label("Сохранить как плейлист", systemImage: "text.badge.plus")
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity)
                }
                .disabled(saving || daily.isBuilding)
            }
        }
        .buttonStyle(.bordered)
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity)
    }
}

/// Строка дня: обложка (играет — подложка и жёлтая точка), название, исполнитель и пометка («новое», «давно не
/// слушал»), ♥.
private struct DailyRow: View {
    let item: DailyItem
    let onPlay: () -> Void
    @Environment(AppModel.self) private var app

    var body: some View {
        let lists = app.lists
        let target = item.listTarget
        let liked = lists.isLiked(target)
        let player = app.player
        TrackListRow(leading: .artwork(item.cover.map { Artwork($0) }), title: item.title, subtitle: caption,
                     playback: TrackRowPlayback(current: player.nowPlaying?.id == item.id, isPlaying: player.isPlaying),
                     action: onPlay) {
            EmptyView()
        } trailing: {
            Button {
                Task { await lists.toggleLike(target) }
            } label: {
                Image(systemName: liked ? "heart.fill" : "heart")
                    .foregroundStyle(liked ? Color.red : Color.secondary)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: TrackRowStyle.hit, height: TrackRowStyle.hit)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .sensoryFeedback(.selection, trigger: liked)
            .accessibilityLabel(liked ? "Убрать из «Мне нравится»" : "Мне нравится")
        }
        .accessibilityHint("Играть плейлист дня с этого трека")
        .contextMenu {
            switch item.content {
            case .track(let track): TrackMenuItems(track: track)
            case .stream(let candidate): CandidateMenuItems(candidate: candidate)
            }
        }
    }

    /// «Кино · новое», «Кино · давно не слушал», «Кино».
    private var caption: String {
        [item.artist ?? "Неизвестный исполнитель", item.badge].compactMap { $0 }.joined(separator: " · ")
    }
}
