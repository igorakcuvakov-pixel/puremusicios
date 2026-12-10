import SwiftUI
import Core
import Library
import Player
import Presentation

/// Лист «Очередь» (редизайн A): что играет и что дальше — с меткой «радио»; тап — играть с этой строки, смахнуть —
/// убрать, потянуть — переставить. Перемешивание и повтор живут здесь (на экране «Сейчас играет» их больше нет).
struct QueueSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let player = app.player
        let upcoming = app.upcoming
        let shown = upcoming.map(\.slot)
        NavigationStack {
            List {
                if let info = player.nowPlaying {
                    Section("Сейчас играет") {
                        QueueRow(title: info.title, artist: info.artist,
                                 artwork: Artwork(info.artwork), isRadio: app.isRadio(player.currentEntry))
                    }
                }
                Section {
                    ForEach(upcoming, id: \.slot) { entry in
                        Button {
                            app.jump(to: entry.slot)
                        } label: {
                            QueueRow(entry: entry, isRadio: app.isRadio(entry))
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Играть с этого трека")
                    }
                    .onDelete { offsets in
                        app.removeUpcoming(Set(offsets.map { shown[$0] }))
                    }
                    .onMove { offsets, destination in
                        app.moveUpcoming(offsets, to: destination, shown: shown)
                    }
                } header: {
                    Text("Далее")
                } footer: {
                    if upcoming.isEmpty {
                        Text(emptyCaption)
                    }
                }
            }
            .navigationTitle("Очередь")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    HStack(spacing: 4) {
                        ShuffleToggle()
                        RepeatToggle()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Готово") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    /// Пустое «Далее»: радио доберёт само, иначе — после текущего тишина.
    private var emptyCaption: String {
        if app.radio.seed != nil { return "Радио подберёт ещё, когда зазвучит последний трек." }
        if app.player.repeatMode == .all { return "Дальше — очередь сначала (повтор всех)." }
        return "Дальше ничего. «Играть следующим» и «В конец очереди» — в меню трека."
    }
}

/// Строка очереди: миниатюра, название, исполнитель, метка «радио».
private struct QueueRow: View {
    let title: String
    let artist: String?
    let artwork: Artwork?
    let isRadio: Bool

    init(title: String, artist: String?, artwork: Artwork?, isRadio: Bool) {
        self.title = title
        self.artist = artist
        self.artwork = artwork
        self.isRadio = isRadio
    }

    init(entry: QueueEntry, isRadio: Bool) {
        switch entry.content {
        case .track(let track):
            self.init(title: track.title, artist: track.artistName,
                      artwork: track.coverSHA256.map { .library(sha256: $0) }, isRadio: isRadio)
        case .stream(let request):
            self.init(title: request.title, artist: request.artist, artwork: request.artworkURL.map { .remote($0) },
                      isRadio: isRadio)
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            CoverImage(artwork: artwork, size: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).lineLimit(1)
                if let artist, !artist.isEmpty {
                    Text(artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if isRadio {
                RadioBadge()
                    .foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
    }
}

/// Перемешать оставшиеся; у одиночного потока прослушки перемешивать нечего.
private struct ShuffleToggle: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let player = app.player
        Button {
            player.setShuffle(!player.isShuffled)
        } label: {
            Image(systemName: "shuffle")
                .foregroundStyle(player.isShuffled ? Color.accentColor : Color.secondary)
        }
        .disabled(player.nowPlaying?.isStream == true && player.queue.isEmpty)
        .accessibilityLabel(player.isShuffled ? "Перемешано" : "Перемешать")
    }
}

/// Повтор по кругу: выкл → все → один.
private struct RepeatToggle: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let player = app.player
        let mode = player.repeatMode
        let label = switch mode {
        case .off: "Повтор выключен"
        case .all: "Повтор всех"
        case .one: "Повтор трека"
        }
        Button {
            let next: RepeatMode = switch mode {
            case .off: .all
            case .all: .one
            case .one: .off
            }
            player.setRepeat(next)
        } label: {
            Image(systemName: mode == .one ? "repeat.1" : "repeat")
                .foregroundStyle(mode == .off ? Color.secondary : Color.accentColor)
        }
        .accessibilityLabel(label)
    }
}
