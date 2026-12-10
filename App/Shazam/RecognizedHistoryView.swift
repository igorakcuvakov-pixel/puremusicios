import SwiftUI
import Library
import Presentation

/// «Распознанное»: что узнал микрофон, свежее сверху. Тап — карточка песни, свайп — удалить.
struct RecognizedHistoryView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let shazam = app.shazam
        List {
            if let error = shazam.historyError {
                Text(error).font(.footnote).foregroundStyle(.red)
            }
            ForEach(shazam.history) { song in
                Button {
                    shazam.show(song)
                } label: {
                    RecognizedRow(song: song)
                }
                .buttonStyle(.plain)
            }
            .onDelete { offsets in
                for song in offsets.map({ shazam.history[$0] }) { shazam.delete(song) }
            }
        }
        .overlay {
            if shazam.history.isEmpty && shazam.historyError == nil {
                ContentUnavailableView {
                    Label("Пока ничего", systemImage: "waveform.badge.magnifyingglass")
                } description: {
                    Text("Нажми «Распознать», когда рядом играет песня, — она появится здесь.")
                } actions: {
                    Button("Распознать") { shazam.start() }
                        .buttonStyle(.glassProminent)
                        .foregroundStyle(.black)
                }
            }
        }
        .navigationTitle("Распознанное")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Закрыть", role: .close) { shazam.showsHistory = false }
            }
            ToolbarItem(placement: .primaryAction) {
                Button("Распознать", systemImage: "waveform.badge.magnifyingglass") { shazam.start() }
            }
        }
    }
}

private struct RecognizedRow: View {
    let song: RecognizedSong

    var body: some View {
        HStack(spacing: 12) {
            CoverImage(artwork: song.coverURL.map(Artwork.remote), size: 52)
            VStack(alignment: .leading, spacing: 2) {
                Text(song.title).lineLimit(1)
                Text(song.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(song.recognizedAt, format: .relative(presentation: .named))
                .font(.caption)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
