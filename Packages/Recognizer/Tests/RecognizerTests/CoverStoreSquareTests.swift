import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Core
@testable import Recognizer

/// Новая обложка на диске — всегда квадрат: поля кадра YouTube срезаны, квадрат без полей записывается как раньше.
@Suite(.cleansTemp)
struct CoverStoreSquareTests {
    typealias RGB = (r: UInt8, g: UInt8, b: UInt8)

    static func image(_ width: Int, _ height: Int, _ color: (Int, Int) -> RGB) throws -> CGImage {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let c = color(x, y)
                let i = (y * width + x) * 4
                (bytes[i], bytes[i + 1], bytes[i + 2]) = (c.r, c.g, c.b)
            }
        }
        let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
        return try #require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                    bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                    provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }

    static func encode(_ image: CGImage, _ type: UTType = .png) throws -> Data {
        let data = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(data as CFMutableData, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        #expect(CGImageDestinationFinalize(dest))
        return data as Data
    }

    /// Светлая «обложка альбома» (оранжевая) и почти чёрное поле.
    static let art: RGB = (230, 140, 40)
    static let bar: RGB = (4, 4, 4)

    /// Кадр w×h с квадратной обложкой по центру и полями по бокам.
    static func pillarboxed(_ width: Int, _ height: Int) throws -> Data {
        let left = (width - height) / 2
        return try encode(image(width, height) { x, _ in (left..<(left + height)).contains(x) ? art : bar }, .jpeg)
    }

    static func decoded(_ url: URL) throws -> CGImage {
        let src = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        return try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
    }

    /// Средний цвет полосы шириной 4 px у каждого края: везде обложка, а не поле.
    static func edgesAreArt(_ image: CGImage) throws -> Bool {
        let pixels = try #require(SquareCover.Pixels(image))
        let (w, h) = (image.width, image.height)
        let points = [(1, h / 2), (w - 2, h / 2), (w / 2, 1), (w / 2, h - 2), (1, 1), (w - 2, h - 2)]
        return points.allSatisfy { pixels.level($0.0, $0.1) > 150 }
    }

    static func makeStore() throws -> CoverStore {
        let paths = StoragePaths(root: TempFiles.url("covers"))
        try paths.createDirectories()
        return CoverStore(paths: paths)
    }

    /// Миниатюра YouTube 1280×720 с квадратной обложкой в полях → на диске ровно обложка 720×720, без чёрного;
    /// в записи — форма кадра (1200×675): «Кадр видео» по-прежнему видит, что это кадр.
    @Test func pillarboxedFrameIsStoredAsItsSquare() throws {
        let store = try Self.makeStore()
        let record = try store.ingest(try Self.pillarboxed(1_280, 720), source: .youtubeFrame)
        #expect(record.width == 1_200 && record.height == 675)
        let full = try Self.decoded(store.paths.coverURL(sha256: record.sha256))
        #expect(abs(full.width - 720) <= 2 && full.width == full.height)
        #expect(try Self.edgesAreArt(full))
        let thumb = try Self.decoded(store.paths.coverThumbURL(sha256: record.sha256))
        #expect(thumb.width == 200 && thumb.height == 200)
        #expect(try Self.edgesAreArt(thumb))
        // Цвет подложки — от обложки, а не от полей.
        let rgb = try #require(UInt32(record.tintHex.dropFirst(), radix: 16))
        #expect(rgb >> 16 >= 200)
    }

    /// Крупный кадр (2560×1440): квадрат режется из декода до 2400 px — на диске полные 1200×1200.
    @Test func largeFrameKeepsFullResolutionSquare() throws {
        let store = try Self.makeStore()
        let record = try store.ingest(try Self.pillarboxed(2_560, 1_440), source: .web)
        let full = try Self.decoded(store.paths.coverURL(sha256: record.sha256))
        #expect(full.width == 1_200 && full.height == 1_200)
        #expect(try Self.edgesAreArt(full))
    }

    /// Квадрат без полей — тот же путь, что и до квадратов: файл байт в байт как запись уменьшенного исходника.
    @Test func squareCoverIsWrittenExactlyAsBefore() throws {
        let store = try Self.makeStore()
        let data = try Self.encode(try Self.image(800, 800) { x, y in (UInt8(x % 256), UInt8(y % 256), 90) })
        let record = try store.ingest(data, source: .itunes)
        #expect(record.width == 800 && record.height == 800)
        let src = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let reference = TempFiles.url("reference", suffix: ".heic")
        try CoverStore.writeHEIC(try CoverStore.scaled(src, maxPixels: CoverStore.fullPixels), to: reference, quality: 0.8)
        #expect(try Data(contentsOf: store.paths.coverURL(sha256: record.sha256)) == Data(contentsOf: reference))
    }

    /// Коллаж миксапа рисуем сами — его форму не трогаем.
    @Test func collageIsNotSquared() throws {
        let store = try Self.makeStore()
        let record = try store.ingest(try Self.pillarboxed(1_200, 600), source: .collage)
        let full = try Self.decoded(store.paths.coverURL(sha256: record.sha256))
        #expect(full.width == 1_200 && full.height == 600)
    }
}
