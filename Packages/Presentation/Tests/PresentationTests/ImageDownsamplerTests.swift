import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import Presentation

/// Обложка декодируется сразу в нужный размер: миниатюра поиска 544 px для ячейки 48 pt не должна занимать в памяти
/// полный размер.
struct ImageDownsamplerTests {
    /// PNG заданного размера, залитый одним цветом.
    static func png(width: Int, height: Int) throws -> Data {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.8, green: 0.3, blue: 0.1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    @Test func bigPictureShrinksToTheLongestSide() throws {
        let image = try #require(ImageDownsampler.cgImage(data: try Self.png(width: 1_000, height: 500), maxPixels: 200))
        #expect(image.width == 200 && image.height == 100)
        // Цена в кэше — байты готовой картинки, а не исходника: 200×100 по 4 байта (строка может быть с запасом).
        #expect(ImageDownsampler.cost(image) >= 200 * 100 * 4)
        #expect(ImageDownsampler.cost(image) < 1_000 * 500 * 4 / 10)
    }

    /// Маленькая не растягивается: 120 px так и остаются 120.
    @Test func smallPictureIsNotUpscaled() throws {
        let image = try #require(ImageDownsampler.cgImage(data: try Self.png(width: 120, height: 120), maxPixels: 200))
        #expect(image.width == 120 && image.height == 120)
    }

    @Test func readsFilesToo() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "downsample-\(UUID().uuidString).png")
        try Self.png(width: 1_600, height: 1_600).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let image = try #require(ImageDownsampler.cgImage(url: url, maxPixels: 1_200))
        #expect(image.width == 1_200 && image.height == 1_200)
    }

    /// Битые байты и нет файла — nil (вид покажет ноту), а не падение.
    @Test func brokenDataIsNil() {
        #expect(ImageDownsampler.cgImage(data: Data("<html>not an image</html>".utf8), maxPixels: 200) == nil)
        #expect(ImageDownsampler.cgImage(url: URL(filePath: "/nonexistent/cover.jpg"), maxPixels: 200) == nil)
    }
}
