import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Core

public enum CoverError: Error, Equatable, Sendable {
    case unreadable
    case writeFailed(String)
}

/// Обложки на диске (§4.1, G5 спеки): Covers/<sha256>.heic (≤ 1200 px, q 0,8), <sha256>_t.heic (≤ 200 px, q 0,7),
/// средний цвет для подложки стиля B. sha256 — от исходных байт, поэтому одна картинка лежит на диске один раз.
/// На диске — всегда квадрат (`SquareCover`: поля кадра YouTube срезаны, остальное — по центру): экран блокировки,
/// Пункт управления и строки показывают файл как есть. Коллаж миксапа рисуем квадратом сами — его не трогаем.
public struct CoverStore: Sendable {
    public static let fullPixels = 1_200
    public static let thumbPixels = 200
    /// Исходник больше 1200 px и не квадрат: квадрат вырезается из декода до 2400 px — в 1200 px остаётся вся резкость.
    static let squareSourcePixels = 2_400

    public let paths: StoragePaths

    public init(paths: StoragePaths) {
        self.paths = paths
    }

    /// Синхронный: вызывать не с главного потока.
    /// width/height записи — форма исходной картинки (уменьшенной до 1200), а не квадрата на диске: по ним «Кадр видео»
    /// находит обложки-кадры, которые стоит заменить настоящими (`tracksWithVideoFrameCovers`).
    public func ingest(_ data: Data, source: CoverSource) throws -> CoverRecord {
        let sha = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard let src = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(src) > 0 else {
            throw CoverError.unreadable
        }
        let decoded = try Self.scaled(src, maxPixels: Self.fullPixels)
        let full: CGImage
        let makeThumb: () throws -> CGImage
        if source != .collage, let crop = SquareCover.cropRect(for: decoded) {
            let square = try Self.square(src, decoded: decoded, crop: crop)
            full = SquareCover.fitted(square, maxPixels: Self.fullPixels)
            makeThumb = { SquareCover.fitted(square, maxPixels: Self.thumbPixels) }
        } else {
            full = decoded       // уже квадрат без полей: как раньше, байт в байт
            makeThumb = { try Self.scaled(src, maxPixels: Self.thumbPixels) }
        }
        let fullURL = paths.coverURL(sha256: sha)
        let thumbURL = paths.coverThumbURL(sha256: sha)
        let fm = FileManager.default
        if !fm.fileExists(atPath: fullURL.path(percentEncoded: false))
            || !fm.fileExists(atPath: thumbURL.path(percentEncoded: false)) {
            try fm.createDirectory(at: paths.coversDir, withIntermediateDirectories: true)
            let thumb = try makeThumb()
            try Self.writeHEIC(full, to: fullURL, quality: 0.8)
            do {
                try Self.writeHEIC(thumb, to: thumbURL, quality: 0.7)
            } catch {
                // пара — целиком или никак: без миниатюры полноразмерный файл не оставляем
                try? fm.removeItem(at: fullURL)
                if let cover = error as? CoverError { throw cover }
                throw CoverError.writeFailed("не удалось записать миниатюру обложки")
            }
        }
        return CoverRecord(sha256: sha, source: source, width: decoded.width, height: decoded.height,
                           tintHex: try Self.tintHex(full))
    }

    /// Квадрат из исходника: из уже декодированных 1200 px, а если исходник крупнее — из декода до 2400 px
    /// (поля ищутся заново на нём: точнее до пикселя).
    static func square(_ src: CGImageSource, decoded: CGImage, crop: CGRect) throws -> CGImage {
        let size = try pixelSize(src)
        if max(size.width, size.height) > max(decoded.width, decoded.height) {
            let large = try scaled(src, maxPixels: squareSourcePixels)
            let scale = CGFloat(large.width) / CGFloat(decoded.width)
            let rect = SquareCover.cropRect(for: large)
                ?? CGRect(x: crop.minX * scale, y: crop.minY * scale, width: crop.width * scale, height: crop.width * scale)
                    .integral
            if let square = large.cropping(to: rect) { return square }
        }
        guard let square = decoded.cropping(to: crop) else { throw CoverError.unreadable }
        return square
    }

    static func pixelSize(_ src: CGImageSource) throws -> (width: Int, height: Int) {
        guard let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0 else {
            throw CoverError.unreadable
        }
        return (width, height)
    }

    /// Уменьшает так, чтобы большая сторона была ≤ maxPixels. Меньшие картинки не растягивает.
    static func scaled(_ src: CGImageSource, maxPixels: Int) throws -> CGImage {
        let (width, height) = try pixelSize(src)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: min(maxPixels, max(width, height)),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else {
            throw CoverError.unreadable
        }
        return image
    }

    /// Пишет во временный файл рядом (<base>.tmp.heic) и переносит на место, заменяя существующий:
    /// оборванная запись не оставляет на финальном имени битый файл. `replaceOnly` — только заменить: файла уже нет
    /// (обложку удалили, пока шёл проход) — ничего не создаём.
    static func writeHEIC(_ image: CGImage, to url: URL, quality: Double, replaceOnly: Bool = false) throws {
        let fm = FileManager.default
        let tmp = FileNaming.temporaryURL(base: url.deletingPathExtension(), ext: url.pathExtension)
        try? fm.removeItem(at: tmp)
        guard let dest = CGImageDestinationCreateWithURL(tmp as CFURL, UTType.heic.identifier as CFString, 1, nil) else {
            throw CoverError.writeFailed("HEIC недоступен")
        }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            try? fm.removeItem(at: tmp)
            throw CoverError.writeFailed("не удалось записать \(url.lastPathComponent)")
        }
        do {
            if fm.fileExists(atPath: url.path(percentEncoded: false)) {
                _ = try fm.replaceItemAt(url, withItemAt: tmp)
            } else if replaceOnly {
                try? fm.removeItem(at: tmp)
                throw CoverError.writeFailed("\(url.lastPathComponent) уже удалён")
            } else {
                try fm.moveItem(at: tmp, to: url)
            }
        } catch let error as CoverError {
            throw error
        } catch {
            try? fm.removeItem(at: tmp)
            throw CoverError.writeFailed("не удалось переместить \(url.lastPathComponent) на место")
        }
    }

    /// Один контекст Core Image на процесс: создание стоит десятки миллисекунд (проход по библиотеке считает цвет
    /// у каждой переписанной обложки). CIContext потокобезопасен.
    private static let tintContext = CIContext(options: [.workingColorSpace: NSNull()])

    /// Средний цвет (CIAreaAverage) как "#rrggbb".
    static func tintHex(_ image: CGImage) throws -> String {
        let input = CIImage(cgImage: image)
        let filter = CIFilter.areaAverage()
        filter.inputImage = input
        filter.extent = input.extent
        guard let output = filter.outputImage else { throw CoverError.unreadable }
        var pixel = [UInt8](repeating: 0, count: 4)
        tintContext
            .render(output, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                    format: .RGBA8, colorSpace: nil)
        return String(format: "#%02x%02x%02x", pixel[0], pixel[1], pixel[2])
    }
}
