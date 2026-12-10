import SwiftUI
import UIKit
import Packer
import Presentation

/// Карточка трека для «Поделиться» (план 28): обложка, название, исполнитель и тихая метка «Пластинка» на фоне
/// в цвет обложки (сцена редизайна A, как у «Итогов» и «Моей волны»). Без окружения приложения: рисуется
/// ImageRenderer'ом, обложка приходит готовой картинкой.
struct TrackShareCard: View {
    let track: ShareTrack
    let cover: UIImage?
    let scene: CoverPalette.Scene

    static let size = CGSize(width: 360, height: 480)

    var body: some View {
        ZStack(alignment: .topLeading) {
            ShareCardBackdrop(scene: scene)
            VStack(alignment: .leading, spacing: 0) {
                ShareCardCover(image: cover, scene: scene)
                    .frame(width: 272, height: 272)
                    .shadow(color: .black.opacity(0.35), radius: 18, y: 10)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 10)
                Text(track.title)
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .padding(.top, 22)
                if let artist = track.artist, !artist.isEmpty {
                    Text(artist)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(Color(scene.text))
                        .lineLimit(1)
                        .padding(.top, 4)
                }
                Spacer(minLength: 0)
                ShareCardMark(scene: scene)
            }
            .padding(24)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .clipped()                     // без скруглений: углы картинки не прозрачные
    }
}

/// Фон карточки: сцена обложки сверху вниз (`hero` → `background`) и круги макета A.
struct ShareCardBackdrop: View {
    let scene: CoverPalette.Scene

    var body: some View {
        ZStack(alignment: .topLeading) {
            LinearGradient(colors: [Color(scene.hero), Color(scene.background)], startPoint: .top, endPoint: .bottom)
            Circle()
                .fill(Color(scene.heroRing).opacity(0.55))
                .frame(width: 260, height: 260)
                .offset(x: 190, y: -110)
            Circle()
                .fill(Color(scene.heroDot).opacity(0.35))
                .frame(width: 90, height: 90)
                .offset(x: -30, y: 330)
        }
    }
}

/// Обложка на карточке; нет обложки — плашка сцены с нотой.
struct ShareCardCover: View {
    let image: UIImage?
    let scene: CoverPalette.Scene
    var cornerRadius: CGFloat = 18

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Color(scene.surface)
                Image(systemName: "music.note")
                    .font(.system(size: 64, weight: .semibold))
                    .foregroundStyle(Color(scene.text).opacity(0.7))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

/// Тихая метка внизу карточки: пластинка и «Пластинка».
struct ShareCardMark: View {
    let scene: CoverPalette.Scene

    var body: some View {
        HStack(spacing: 6) {
            ZStack {
                Circle().fill(Color(scene.text))
                Circle().stroke(Color(scene.background).opacity(0.5), lineWidth: 0.8).padding(3)
                Circle().fill(Color(scene.background)).frame(width: 4, height: 4)
            }
            .frame(width: 14, height: 14)
            Text("Н.Музыка")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color(scene.text))
        }
        .opacity(0.75)
    }
}

/// Карточка альбома, плейлиста или исполнителя: коллаж обложек, название, подпись и первые строки списка.
struct CollectionShareCard: View {
    let collection: ShareCollection
    let collage: UIImage?
    let scene: CoverPalette.Scene

    static let size = TrackShareCard.size
    /// Сколько строк списка помещается; остальные — «и ещё N треков».
    static let shownLines = 4

    var body: some View {
        ZStack(alignment: .topLeading) {
            ShareCardBackdrop(scene: scene)
            VStack(alignment: .leading, spacing: 0) {
                ShareCardCover(image: collage, scene: scene, cornerRadius: 16)
                    .frame(width: 188, height: 188)
                    .shadow(color: .black.opacity(0.35), radius: 16, y: 8)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 6)
                Text(collection.title)
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .padding(.top, 18)
                Text([collection.artist, collection.subtitle].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color(scene.text))
                    .lineLimit(1)
                    .padding(.top, 3)
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(collection.lines.prefix(Self.shownLines).enumerated()), id: \.offset) { index, line in
                        Text("\(index + 1). \(cardLine(line))")
                            .lineLimit(1)
                    }
                    let rest = collection.lines.count - Self.shownLines
                    if rest > 0 {
                        Text("и ещё \(Formatting.trackCount(rest))")
                            .foregroundStyle(Color(scene.text))
                    }
                }
                .font(.system(size: 14))
                .foregroundStyle(.white)
                .padding(.top, 14)
                Spacer(minLength: 0)
                ShareCardMark(scene: scene)
            }
            .padding(24)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .clipped()
    }

    /// В альбоме исполнитель трека совпадает с исполнителем альбома — на карточке только название.
    private func cardLine(_ line: ShareLine) -> String {
        if collection.kind == .album, line.artist == collection.artist { return line.title }
        return ShareText.line(artist: line.artist, title: line.title)
    }
}

/// PNG карточки — файлом с человеческим именем (так его поймут и «Фото», и мессенджеры), вне главного потока.
enum ShareCardFile {
    static func write(_ card: UIImage, name: String, files: ShareFiles) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            guard let png = card.pngData() else { throw CocoaError(.fileWriteUnknown) }
            let url = try files.prepare(fileName: name + ".png")
            try png.write(to: url, options: .atomic)
            return url
        }.value
    }
}
