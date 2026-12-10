import Core
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import Library
import Recognizer
import UniformTypeIdentifiers

/// Обложка версии трека (план 24): обложка источника + лёгкий тон пресета + метка стиля в левом нижнем углу.
/// Картинка своя только из обложки источника; нет обложки — нет и у версии (без выдуманной картинки).
public enum StyleCover {
    /// Сторона, px (как полноразмерная обложка `CoverStore`).
    public static let side = CoverStore.fullPixels
    /// Сила тона поверх обложки.
    static let tintAlpha: CGFloat = 0.16

    /// Обложка с тоном и меткой; nil — картинки нет.
    public static func styled(_ image: CGImage, preset: StylePreset, side: Int = side) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let square = MashupCover.centerCrop(image, aspect: 1) else { return nil }
        let s = CGFloat(side)
        context.interpolationQuality = .high
        context.draw(square, in: CGRect(x: 0, y: 0, width: s, height: s))
        let tint = preset.tint
        context.setFillColor(CGColor(srgbRed: tint.red, green: tint.green, blue: tint.blue, alpha: tintAlpha))
        context.fill(CGRect(x: 0, y: 0, width: s, height: s))

        // метка: тёмная плашка со скруглением и название стиля
        let fontSize = s * 0.055
        let font = CTFontCreateWithName("HelveticaNeue-Bold" as CFString, fontSize, nil)
        let text = NSAttributedString(string: preset.tag, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1),
        ])
        let line = CTLineCreateWithAttributedString(text)
        let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
        let padX = fontSize * 0.6, padY = fontSize * 0.35, margin = s * 0.045
        let badge = CGRect(x: margin, y: margin, width: bounds.width + 2 * padX, height: fontSize + 2 * padY)
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.55))
        context.addPath(CGPath(roundedRect: badge, cornerWidth: badge.height / 2, cornerHeight: badge.height / 2,
                               transform: nil))
        context.fillPath()
        context.setFillColor(CGColor(srgbRed: tint.red, green: tint.green, blue: tint.blue, alpha: 1))
        let dot = fontSize * 0.28
        context.fillEllipse(in: CGRect(x: badge.minX + padX * 0.45, y: badge.midY - dot / 2, width: dot, height: dot))
        context.textPosition = CGPoint(x: badge.minX + padX + dot * 0.35 - bounds.minX,
                                       y: badge.minY + padY + (fontSize - bounds.height) / 2 - bounds.minY)
        CTLineDraw(line, context)
        return context.makeImage()
    }

    /// Обложка источника (`Covers/<sha256>.heic`) → тон и метка → `CoverStore` (`cover.source = collage`:
    /// производная картинка движка миксапов). nil — у источника нет обложки или она не читается.
    public static func make(sourceSHA256: String?, preset: StylePreset, store: LibraryStore) throws -> CoverRecord? {
        guard let sha = sourceSHA256,
              let source = CGImageSourceCreateWithURL(store.paths.coverURL(sha256: sha) as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let styled = styled(image, preset: preset) else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, styled, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return try CoverStore(paths: store.paths).ingest(data as Data, source: .collage)
    }
}
