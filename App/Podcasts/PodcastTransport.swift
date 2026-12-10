import SwiftUI
import Core
import Presentation

/// План 26: кнопки «Сейчас играет» у подкаста — «−15 с», играть/пауза, «+30 с»; под ними — скорость (одна на все
/// подкасты, с сохранением тона). Вместо «Предыдущий» / «Следующий» обычного ряда (`NowPlayingTransport`).
struct PodcastTransport: View {
    let disabled: Bool
    @Environment(AppModel.self) private var app
    @Environment(\.coverScene) private var scene

    var body: some View {
        let player = app.player
        let preparing = app.listening.pending != nil
        let buffering = player.isBuffering && player.isPlaying
        VStack(spacing: 10) {
            HStack {
                Spacer()
                Button {
                    app.skipPodcast(by: -15)
                } label: {
                    Image(systemName: "gobackward.15").font(.system(size: 30))
                        .frame(width: 64, height: 64)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Назад на 15 секунд")
                Spacer()
                Button {
                    player.togglePlayPause()
                } label: {
                    ZStack {
                        Circle().fill(.white)
                        if preparing || buffering {
                            ProgressView().tint(Color(scene.background)).controlSize(.large)
                        } else {
                            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 34))
                                .foregroundStyle(Color(scene.background))
                                .contentTransition(.symbolEffect(.replace))
                        }
                    }
                    .frame(width: 84, height: 84)
                }
                .disabled(preparing)
                .accessibilityLabel(player.isPlaying ? "Пауза" : "Играть")
                Spacer()
                Button {
                    app.skipPodcast(by: 30)
                } label: {
                    Image(systemName: "goforward.30").font(.system(size: 30))
                        .frame(width: 64, height: 64)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Вперёд на 30 секунд")
                Spacer()
            }
            Menu {
                Picker("Скорость", selection: Binding(get: { app.podcastSpeed },
                                                      set: { app.setPodcastSpeed($0) })) {
                    ForEach(PodcastSpeed.options, id: \.self) { speed in
                        Text(PodcastSpeed.label(speed)).tag(speed)
                    }
                }
            } label: {
                Text(PodcastSpeed.label(app.podcastSpeed))
                    .font(.callout.weight(.semibold).monospacedDigit())
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(.white.opacity(0.18), in: Capsule())
            }
            .accessibilityLabel("Скорость")
            .accessibilityValue(PodcastSpeed.label(app.podcastSpeed))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }
}
