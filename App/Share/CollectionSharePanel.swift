import SwiftUI
import UIKit
import Mashup
import Packer
import Presentation

/// Лист «Поделиться» альбома, плейлиста или исполнителя (план 28): ссылка на альбом или канал YouTube Music,
/// «Список текстом» («1. Артист — Название» и ссылки, где они есть) и карточка-коллаж. Отдаёт системный лист;
/// сама Пластинка ничего никуда не загружает.
struct CollectionSharePanel: View {
    let request: CollectionShareRequest
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var card: UIImage?
    @State private var cardFailed = false
    @State private var activity: ActivityRequest?
    @State private var problem: String?

    private var collection: ShareCollection { request.collection }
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
                    if let link = collection.link {
                        Button {
                            activity = ActivityRequest(items: [ShareActivityItem(url: link, title: collection.header,
                                                                                 icon: card)])
                        } label: {
                            ShareOptionLabel(title: linkTitle, subtitle: link.host() ?? link.absoluteString,
                                             systemImage: "link")
                        }
                    }
                    if !collection.lines.isEmpty {
                        Button {
                            activity = ActivityRequest(items: [ShareActivityItem(text: collection.text)])
                        } label: {
                            ShareOptionLabel(title: "Список текстом", subtitle: listSubtitle, systemImage: "list.number")
                        }
                    }
                    Button {
                        shareCard()
                    } label: {
                        ShareOptionLabel(title: "Карточка", subtitle: "Картинка с обложками и названием",
                                         systemImage: "photo")
                    }
                    .disabled(card == nil)
                    if let problem {
                        Text(problem)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        if collection.kind == .playlist {
                            Text("У плейлиста нет публичной ссылки — он живёт только в Н.Музыке. В списке — ссылки на треки, где они есть.")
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
        // Файлы уходят, как только закрыт системный лист; закрыли этот — ShareHost убирает всё оставшееся.
        .activitySheet($activity) { urls in
            let files = self.files
            for url in urls { files.discard(url) }
        }
    }

    private var linkTitle: String {
        switch collection.kind {
        case .album: "Ссылка на альбом"
        case .artist: "Ссылка на исполнителя"
        case .playlist: "Ссылка"
        }
    }

    /// «12 треков · ссылки у 10» — сколько строк уйдёт со ссылкой.
    private var listSubtitle: String {
        let linked = collection.lines.count { $0.link != nil }
        let count = Formatting.trackCount(collection.lines.count)
        switch linked {
        case 0: return "\(count) · без ссылок"
        case collection.lines.count: return "\(count) · со ссылками"
        default: return "\(count) · ссылки у \(linked)"
        }
    }

    @ViewBuilder private var preview: some View {
        if let card {
            Image(uiImage: card)
                .resizable()
                .scaledToFit()
                .frame(width: 210)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .shadow(color: .black.opacity(0.3), radius: 12, y: 6)
                .accessibilityLabel("Карточка: \(collection.header)")
        } else if cardFailed {
            Label("Карточка не нарисовалась", systemImage: "exclamationmark.triangle")
                .foregroundStyle(.secondary)
                .frame(height: 280)
        } else {
            ProgressView()
                .frame(width: 210, height: 280)
        }
    }

    /// Обложки (своя обложка плейлиста — вместо коллажа) → коллаж `MashupCover` → карточка в 3x на сцене цвета
    /// первой обложки. Остатки прошлых листов — в уборку.
    private func renderCard() async {
        files.sweep()
        let covers = app.covers
        let artworks = request.custom.map { [$0] } ?? collection.covers.map { Artwork($0) }
        var images: [CGImage] = []
        for artwork in artworks {
            if let image = await covers.load(artwork, variant: .medium)?.cgImage { images.append(image) }
        }
        if let first = artworks.first { await covers.loadTint(first) }
        let collage: UIImage? = switch images.count {
        case 0: nil
        case 1: UIImage(cgImage: images[0])
        default: MashupCover.collage(images, side: 600).map { UIImage(cgImage: $0) }
        }
        let view = CollectionShareCard(collection: collection, collage: collage, scene: covers.scene(artworks.first))
        let renderer = ImageRenderer(content: view)
        renderer.scale = 3
        if let image = renderer.uiImage {
            card = image
        } else {
            cardFailed = true
        }
    }

    /// PNG карточки и к нему — заголовок со ссылкой (у плейлиста — только заголовок).
    private func shareCard() {
        guard let card else { return }
        problem = nil
        let files = self.files
        let text = [collection.header, collection.link?.absoluteString].compactMap { $0 }.joined(separator: "\n")
        Task {
            do {
                let url = try await ShareCardFile.write(card, name: collection.fileName, files: files)
                activity = ActivityRequest(items: [ShareActivityItem(url: url, title: collection.header, icon: card),
                                                   ShareActivityItem(text: text)],
                                           files: [url])
            } catch {
                problem = ErrorText.describe(error, failed: "Карточка не сохранилась")
            }
        }
    }
}
