import SwiftUI
import Core
import Library
import Player
import Presentation

extension LyricsItem {
    /// Что играет → чей текст: трек библиотеки (текст сохранится у него) или поток (до конца сессии); ничего — nil.
    init?(_ info: NowPlayingInfo?, track: LibraryTrack?) {
        guard let info else { return nil }
        if info.isStream {
            self.init(streamID: info.id, title: info.title, artist: info.artist, album: info.album,
                      durationSeconds: info.durationSeconds)
        } else if let track, track.id == info.id {
            self.init(track: track, durationSeconds: info.durationSeconds)
        } else {
            return nil
        }
    }
}

/// «Текст» вместо обложки на «Сейчас играет» (план 13, решения 5–6). Синхронный текст: текущая строка ярче,
/// прокрутка держит её по центру, тап по строке — перемотка к ней. Простой текст — как есть, с пометкой.
/// Дальше — честные пустые состояния; внизу — откуда текст.
struct LyricsPanel: View {
    let item: LyricsItem
    @Environment(AppModel.self) private var app

    var body: some View {
        let board = app.lyrics
        VStack(spacing: 8) {
            switch board.state(of: item) {
            case nil, .loading?:
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Ищу текст…").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let message)?:
                VStack(spacing: 12) {
                    ContentUnavailableView(message, systemImage: "exclamationmark.bubble")
                    Button("Повторить") { board.refresh(item) }
                        .buttonStyle(.bordered)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .loaded(let content, let unsaved)?:
                loaded(content)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if let unsaved {
                    Text(unsaved).font(.caption).foregroundStyle(.red).multilineTextAlignment(.center)
                }
                Text("Текст: LRCLIB").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .task(id: item) { board.show(item) }
    }

    @ViewBuilder private func loaded(_ content: LyricsContent) -> some View {
        switch content {
        case .synced(let lines):
            SyncedLyrics(lines: lines)
                .id(item.id)                    // новый трек — прокрутка с начала
        case .plain(let lines):
            VStack(spacing: 8) {
                Text("Текст без времени — строки не подсвечиваются").font(.caption).foregroundStyle(.secondary)
                ScrollView { PlainLyrics(lines: lines) }
                    .scrollIndicators(.hidden)
            }
        case .instrumental:
            ContentUnavailableView("Инструментальная композиция — слов нет", systemImage: "pianokeys")
        case .notFound:
            VStack(spacing: 12) {
                ContentUnavailableView("В LRCLIB нет текста этой песни", systemImage: "text.badge.xmark")
                Button("Поискать ещё раз") { app.lyrics.refresh(item) }
                    .buttonStyle(.bordered)
            }
        }
    }
}

/// Синхронный текст: секунда — `PlaybackClock` между тиками плеера, строка на `LyricsBoard.lead` раньше метки.
/// `TimelineView` обновляется 10 раз в секунду и замирает на паузе.
private struct SyncedLyrics: View {
    let lines: [LyricLine]
    @Environment(AppModel.self) private var app
    @State private var clock = PlaybackClock()

    var body: some View {
        let player = app.player
        ScrollViewReader { proxy in
            TimelineView(.animation(minimumInterval: 0.1, paused: !player.isPlaying)) { context in
                let current = lines.lineIndex(at: clock.seconds(at: context.date) + LyricsBoard.lead)
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(lines.indices, id: \.self) { index in
                            row(index, isCurrent: index == current)
                        }
                    }
                    .padding(.vertical, 160)
                }
                .scrollIndicators(.hidden)
                .onChange(of: current, initial: true) { _, index in
                    guard let index else { return }
                    withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo(index, anchor: .center) }
                }
            }
        }
        .onChange(of: player.elapsedSeconds, initial: true) { _, seconds in
            clock.tick(seconds, isPlaying: player.isPlaying, at: .now)
        }
        .onChange(of: player.isPlaying) { _, playing in
            clock.tick(player.elapsedSeconds, isPlaying: playing, at: .now)
        }
    }

    private func row(_ index: Int, isCurrent: Bool) -> some View {
        let line = lines[index]
        return Button {
            let player = app.player
            clock.tick(line.time, isPlaying: player.isPlaying, at: .now)
            Task { await player.seek(to: line.time) }
        } label: {
            Text(line.text.isEmpty ? "♪" : line.text)
                .font(.title3.weight(isCurrent ? .bold : .semibold))
                .foregroundStyle(isCurrent ? Color.white : Color.white.opacity(0.4))
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .animation(.easeInOut(duration: 0.2), value: isCurrent)
        }
        .buttonStyle(.plain)
        .id(index)
        .accessibilityLabel(line.text.isEmpty ? "Проигрыш" : line.text)
        .accessibilityHint("Перемотать к этой строке")
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}

/// Простой текст: строки как есть, пустая — граница куплетов; можно выделить и скопировать.
private struct PlainLyrics: View {
    let lines: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(lines.indices, id: \.self) { index in
                Text(lines[index].isEmpty ? " " : lines[index])
                    .font(.title3.weight(.semibold))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.vertical, 16)
        .textSelection(.enabled)
    }
}
