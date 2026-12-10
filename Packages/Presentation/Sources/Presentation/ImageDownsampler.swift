import CoreGraphics
import Foundation
import ImageIO

/// Декодирование обложки сразу в нужный размер (ImageIO): миниатюра поиска 544 px для ячейки 48 pt не должна
/// занимать в памяти ~1,2 МБ. Картинка декодируется здесь же, вне главного потока, а не лениво при первой отрисовке.
public enum ImageDownsampler {
    /// Длинная сторона не больше `maxPixels`; меньшая картинка не растягивается. Битые байты — nil.
    public static func cgImage(data: Data, maxPixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else { return nil }
        return thumbnail(source, maxPixels: maxPixels)
    }

    /// То же для файла. Нет файла или он битый — nil.
    public static func cgImage(url: URL, maxPixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions) else { return nil }
        return thumbnail(source, maxPixels: maxPixels)
    }

    /// Байты готовой картинки в памяти — её цена в кэше.
    public static func cost(_ image: CGImage) -> Int {
        image.bytesPerRow * image.height
    }

    /// Исходник не держим декодированным: нужна только уменьшенная копия.
    private static var sourceOptions: CFDictionary {
        [kCGImageSourceShouldCache: false] as CFDictionary
    }

    private static func thumbnail(_ source: CGImageSource, maxPixels: Int) -> CGImage? {
        guard CGImageSourceGetCount(source) > 0 else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixels),
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
