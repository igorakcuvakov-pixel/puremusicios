import SwiftUI
import Presentation

/// «Плейлист дня» на Главной (план 22): коллаж обложек дня, дата, «25 треков · 1 ч 32 мин» и «Слушать»; тап по карточке —
/// экран дня. Собирается — «Собираю…»; не собрался — честная причина и «Повторить». Сегодняшний проверяется при
/// появлении и возвращении приложения: наступила полночь — новый день.
struct DailyCard: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let daily = app.daily
        Group {
            if let today = daily.today {
                ready(today)
            } else {
                placeholder(daily)
            }
        }
        .padding(.horizontal, 20)
        .task { await daily.ensureToday() }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            Task { await daily.ensureToday() }
        }
    }

    private func ready(_ today: DailyPlaylist.Today) -> some View {
        NavigationLink {
            DailyScreen()
        } label: {
            HStack(alignment: .top, spacing: 14) {
                CollageView(covers: Collage.covers(today.items.map(\.cover)), cornerRadius: 14)
                    .frame(width: 112, height: 112)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Плейлист дня")
                        .font(.title3.bold())
                        .foregroundStyle(Color.primary)
                    Text(today.title)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text(today.caption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    Spacer(minLength: 0)
                }
                .frame(height: 112, alignment: .topLeading)
                Spacer(minLength: 0)
            }
            .padding(14)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Плейлист дня, \(today.title), \(today.caption)")
        .accessibilityHint("Открыть список")
        // «Слушать» поверх ссылки: своё нажатие, не переход.
        .overlay(alignment: .bottomTrailing) {
            Button {
                app.playDaily()
            } label: {
                Label("Слушать", systemImage: "play.fill")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 16)
                    .frame(height: 38)
                    .background(Color.accentColor, in: Capsule())
                    .foregroundStyle(.black)
            }
            .buttonStyle(.plain)
            .padding(14)
            .accessibilityLabel("Слушать «Плейлист дня»")
        }
    }

    /// Ещё нет дня: собирается или не собрался.
    private func placeholder(_ daily: DailyPlaylist) -> some View {
        HStack(spacing: 14) {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(white: 0.16))
                .frame(width: 112, height: 112)
                .overlay {
                    if daily.failure == nil {
                        ProgressView()
                    } else {
                        Image(systemName: "music.note.list").font(.largeTitle).foregroundStyle(.tertiary)
                    }
                }
            VStack(alignment: .leading, spacing: 6) {
                Text("Плейлист дня").font(.title3.bold())
                if let failure = daily.failure {
                    Text(failure)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Повторить") {
                        Task { await daily.ensureToday() }
                    }
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.borderless)
                    .disabled(daily.isBuilding)
                } else {
                    Text("Собираю на сегодня…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}
