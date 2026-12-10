import SwiftUI
import Core
import Library
import Presentation

/// «Проверь»: у трека Яндекса — до трёх строк YouTube Music. «Послушать» — потоком, «Это он» — трек ложится в свои
/// списки с датой Яндекса и на скачивание, «Нет подходящего» — в «Не найдено».
struct YandexReviewView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        List {
            if app.yandex.review.isEmpty {
                Text("Проверять нечего").foregroundStyle(.secondary)
            }
            ForEach(app.yandex.review) { row in
                Section {
                    YandexTrackHeader(track: row.track)
                    ForEach(row.candidates, id: \.sourceKey) { candidate in
                        HStack(spacing: 12) {
                            CoverImage(artwork: candidate.thumbnailURL.map { .remote($0) }, size: 40)
                            VStack(alignment: .leading) {
                                Text(candidate.title)
                                Text(details(candidate)).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button {
                                app.listen(candidate.candidate)
                            } label: {
                                Image(systemName: "play.circle")
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Послушать")
                            Button("Это он") { Task { await app.yandex.pick(row, candidate) } }
                                .buttonStyle(.borderless)
                        }
                    }
                    Button("Нет подходящего", role: .destructive) { Task { await app.yandex.reject(row) } }
                }
            }
        }
        .navigationTitle("Проверь")
    }

    private func details(_ candidate: StoredCandidate) -> String {
        [candidate.artist, candidate.album, candidate.durationSeconds.map { Formatting.duration($0) }]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

/// Трек Яндекса строкой: обложка, название с версией, исполнители и длительность.
struct YandexTrackHeader: View {
    let track: YandexTrack

    var body: some View {
        HStack(spacing: 12) {
            CoverImage(artwork: track.coverURL.map { .remote($0) }, size: 40)
            VStack(alignment: .leading) {
                Text(track.displayTitle).font(.headline)
                Text([track.artistLine, track.durationMs > 0 ? Formatting.duration(track.durationMs / 1_000) : nil]
                    .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
