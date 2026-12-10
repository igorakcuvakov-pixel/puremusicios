import Core
import CoreGraphics
import Foundation
import ImageIO
import Library
import Recognizer
import UniformTypeIdentifiers

/// Обложка рендера (спека G8): коллаж из обложек источников в порядке звучания — одна обложка → она же
/// (квадрат по центру), две → пополам (слева первая), три → слева первая на всю высоту, справа две,
/// четыре и больше → 2×2 первых четырёх. Картинки обрезаются по центру под свою клетку. Ни у одного источника
/// нет обложки — трек остаётся без обложки (честно, без выдуманной картинки).
public enum MashupCover {
    /// Сторона коллажа, px (как полноразмерная обложка `CoverStore`).
    public static let side = CoverStore.fullPixels
    /// Тёмный зазор между клетками, px.
    static let gap = 6

    /// Обложки источников проекта (sha256) в порядке звучания, по одной на трек: слышимые дорожки, клипы
    /// по позиции в долях.
    public static func sourceCovers(_ project: MashupProject, store: LibraryStore) throws -> [String] {
        let soloed = project.lanes.contains(where: \.solo)
        let clips = project.lanes.filter { !$0.mute && (!soloed || $0.solo) }.flatMap(\.clips)
            .sorted { $0.atBeat < $1.atBeat }
        var order: [String] = []
        for clip in clips where !order.contains(clip.sourceTrackID) { order.append(clip.sourceTrackID) }
        guard !order.isEmpty else { return [] }
        let covers = Dictionary(try store.allTracks().compactMap { track in
            track.coverSHA256.map { (track.id, $0) }
        }, uniquingKeysWith: { first, _ in first })
        var seen: Set<String> = []
        return order.compactMap { covers[$0] }.filter { seen.insert($0).inserted }
    }

    /// Клетки коллажа для `count` картинок (в координатах сверху-слева).
    static func tiles(count: Int, side: Int = side) -> [CGRect] {
        let s = CGFloat(side), g = CGFloat(gap), half = (s - g) / 2
        switch count {
        case ...0: return []
        case 1: return [CGRect(x: 0, y: 0, width: s, height: s)]
        case 2: return [CGRect(x: 0, y: 0, width: half, height: s), CGRect(x: half + g, y: 0, width: half, height: s)]
        case 3:
            return [CGRect(x: 0, y: 0, width: half, height: s),
                    CGRect(x: half + g, y: 0, width: half, height: half),
                    CGRect(x: half + g, y: half + g, width: half, height: half)]
        default:
            return [CGRect(x: 0, y: 0, width: half, height: half), CGRect(x: half + g, y: 0, width: half, height: half),
                    CGRect(x: 0, y: half + g, width: half, height: half),
                    CGRect(x: half + g, y: half + g, width: half, height: half)]
        }
    }

    /// Коллаж из картинок (берутся первые четыре). nil — картинок нет.
    public static func collage(_ images: [CGImage], side: Int = side) -> CGImage? {
        let used = Array(images.prefix(4))
        guard !used.isEmpty,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.setFillColor(CGColor(srgbRed: 0.08, green: 0.08, blue: 0.08, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        context.interpolationQuality = .high
        for (image, tile) in zip(used, tiles(count: used.count, side: side)) {
            guard let cropped = centerCrop(image, aspect: tile.width / tile.height) else { continue }
            // CoreGraphics считает y снизу.
            let rect = CGRect(x: tile.minX, y: CGFloat(side) - tile.maxY, width: tile.width, height: tile.height)
            context.draw(cropped, in: rect)
        }
        return context.makeImage()
    }

    /// Середина картинки с соотношением сторон `aspect` (ширина / высота).
    static func centerCrop(_ image: CGImage, aspect: CGFloat) -> CGImage? {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        guard w > 0, h > 0, aspect > 0 else { return nil }
        let rect: CGRect
        if w / h > aspect {
            let cw = (h * aspect).rounded()
            rect = CGRect(x: ((w - cw) / 2).rounded(.down), y: 0, width: cw, height: h)
        } else {
            let ch = (w / aspect).rounded()
            rect = CGRect(x: 0, y: ((h - ch) / 2).rounded(.down), width: w, height: ch)
        }
        return image.cropping(to: rect)
    }

    /// Коллаж из обложек источников → `CoverStore` (HEIC + миниатюра, `cover.source = collage`).
    /// nil — у источников нет обложек (или ни одна не читается). Синхронный: не с главного потока.
    public static func make(for project: MashupProject, store: LibraryStore) throws -> CoverRecord? {
        let images = try sourceCovers(project, store: store).compactMap { sha -> CGImage? in
            guard let source = CGImageSourceCreateWithURL(store.paths.coverURL(sha256: sha) as CFURL, nil) else {
                return nil
            }
            return CGImageSourceCreateImageAtIndex(source, 0, nil)
        }
        guard let image = collage(images) else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return try CoverStore(paths: store.paths).ingest(data as Data, source: .collage)
    }
}
