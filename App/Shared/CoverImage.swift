import SwiftUI
import UIKit

/// Обложка: миниатюра 200 px для списков, 1200 px для «Сейчас играет», или картинка по сети. Нет обложки — нота.
/// Картинку держит `CoverCache`, а не @State вида (почему — в его описании).
struct CoverImage: View {
    let artwork: Artwork?
    let size: CGFloat
    let thumbnail: Bool
    /// nil — 8 % стороны.
    let cornerRadius: CGFloat?
    @Environment(AppModel.self) private var app

    init(artwork: Artwork?, size: CGFloat, thumbnail: Bool = true, cornerRadius: CGFloat? = nil) {
        self.artwork = artwork
        self.size = size
        self.thumbnail = thumbnail
        self.cornerRadius = cornerRadius
    }

    init(sha256: String?, size: CGFloat, thumbnail: Bool = true, cornerRadius: CGFloat? = nil) {
        self.init(artwork: sha256.map { .library(sha256: $0) }, size: size, thumbnail: thumbnail,
                  cornerRadius: cornerRadius)
    }

    var body: some View {
        let variant: CoverCache.Variant = thumbnail ? .thumbnail : .full
        // Пока грузится полная — показываем миниатюру, если она уже есть.
        let image = artwork.flatMap {
            app.covers.image($0, variant: variant) ?? app.covers.image($0, variant: .thumbnail)
        }
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Rectangle().fill(Color(white: 0.18))
                Image(systemName: "music.note").foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius ?? size * 0.08))
        // Вытеснили из памяти — новый id, загрузка заново (а не нота до следующего трека).
        .task(id: CoverRequest(artwork: artwork, evictions: artwork.map { app.covers.evictions($0, variant: variant) } ?? 0)) {
            guard let artwork else { return }
            await app.covers.load(artwork, variant: variant)
        }
    }
}

/// Что грузить для вида обложки: источник и номер вытеснения.
struct CoverRequest: Hashable {
    let artwork: Artwork?
    let evictions: Int
}
