import SwiftUI
import UIKit
import Library
import Packer
import Presentation

/// Лист «Поделиться» трека (план 28): превью карточки и что отдать — ссылку на источник, картинку-карточку
/// со ссылкой или (у сохранённого трека) файл M4A. Ссылки нет (импорт, миксап, версия) — пункта нет, вместо него
/// подпись почему. Отдаёт системный лист; сама Пластинка ничего никуда не загружает.
struct TrackSharePanel: View {
    let request: TrackShareRequest
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var card: UIImage?
    @State private var cover: UIImage?
    @State private var cardFailed = false
    @State private var activity: ActivityRequest?
    @State private var problem: String?
    @State private var export = TrackFileExport()

    private var track: ShareTrack { request.track }
    private var files: ShareFiles { ShareFiles(caches: app.paths.caches) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    preview
                        .frame(maxWidth: .infinity)
                        .listRowBackground(Color.clear)
                }
                Section {
                    if let link = track.link {
                        Button {
                            shareLink(link)
                        } label: {
                            ShareOptionLabel(title: "Ссылка", subtitle: link.host() ?? link.absoluteString,
                                             systemImage: "link")
                        }
                        .disabled(export.isRunning)
                    }
                    Button {
                        shareCard()
                    } label: {
                        ShareOptionLabel(title: "Карточка",
                                         subtitle: track.link == nil ? "Картинка с обложкой" : "Картинка с обложкой и ссылка",
                                         systemImage: "photo")
                    }
                    .disabled(card == nil || export.isRunning)
                    if let library = request.library {
                        TrackFileRow(export: export, durationMs: library.durationMs) { startExport(library) }
                    }
                    if let problem {
                        Text(problem)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        if let reason = track.missingLinkReason { Text(reason) }
                        if request.library == nil {
                            Text("Файл — только у сохранённых треков, а этот играет потоком.")
                        }
                        Text("Н.Музыка ничего не загружает сама: делится только тем, что ты выберешь в системном листе.")
                    }
                }
            }
            .navigationTitle("Поделиться")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { dismiss() }
                }
            }
        }
        .task { await renderCard() }
        // Закрыли посреди сборки M4A — сборка отменяется, недописанное убирается.
        .onDisappear { export.cancel() }
        // Файлы уходят, как только закрыт системный лист; закрыли этот — ShareHost убирает всё оставшееся.
        .activitySheet($activity) { discard($0) }
    }

    @ViewBuilder private var preview: some View {
        if let card {
            Image(uiImage: card)
                .resizable()
                .scaledToFit()
                .frame(width: 210)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .shadow(color: .black.opacity(0.3), radius: 12, y: 6)
                .accessibilityLabel("Карточка: \(ShareText.line(artist: track.artist, title: track.title))")
        } else if cardFailed {
            Label("Карточка не нарисовалась", systemImage: "exclamationmark.triangle")
                .foregroundStyle(.secondary)
                .frame(height: 280)
        } else {
            ProgressView()
                .frame(width: 210, height: 280)
        }
    }

    // MARK: - Карточка

    /// Обложка и её цвет (сцена редизайна A) → карточка ImageRenderer'ом в 3x. Остатки прошлых листов — в уборку.
    private func renderCard() async {
        files.sweep()
        let covers = app.covers
        if let artwork = request.artwork {
            cover = await covers.load(artwork, variant: .full)
            await covers.loadTint(artwork)
        }
        let view = TrackShareCard(track: track, cover: cover, scene: covers.scene(request.artwork))
        let renderer = ImageRenderer(content: view)
        renderer.scale = 3
        if let image = renderer.uiImage {
            card = image
        } else {
            cardFailed = true
        }
    }

    private func shareLink(_ link: URL) {
        problem = nil
        activity = ActivityRequest(items: [ShareActivityItem(url: link, title: ShareText.line(artist: track.artist,
                                                                                               title: track.title),
                                                             icon: cover)])
    }

    /// PNG карточки — файлом с человеческим именем (так его поймут и «Фото», и мессенджеры) плюс текст со ссылкой.
    private func shareCard() {
        guard let card else { return }
        problem = nil
        let files = self.files
        Task {
            do {
                let url = try await ShareCardFile.write(card, name: track.fileName, files: files)
                activity = ActivityRequest(items: [ShareActivityItem(url: url, title: track.fileName, icon: card),
                                                   ShareActivityItem(text: track.text)],
                                           files: [url])
            } catch {
                problem = ErrorText.describe(error, failed: "Карточка не сохранилась")
            }
        }
    }

    // MARK: - Файл

    private func startExport(_ library: LibraryTrack) {
        problem = nil
        export.start(library, paths: app.paths, files: files, fileName: track.fileName) { url in
            activity = ActivityRequest(items: [ShareActivityItem(url: url, title: track.fileName, icon: cover)],
                                       files: [url])
        }
    }

    private func discard(_ urls: [URL]) {
        let files = self.files
        for url in urls { files.discard(url) }
    }
}

/// Строка варианта: значок, название и что именно уйдёт.
struct ShareOptionLabel: View {
    let title: String
    let subtitle: String
    let systemImage: String

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: systemImage)
                .font(.title3)
                .frame(width: 30)
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(.primary)
                Text(subtitle)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 2)
    }
}
