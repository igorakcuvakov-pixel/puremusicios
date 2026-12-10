import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Core

/// Квадратная обложка: поля срезаются, остаток — квадрат по центру, тёмный рисунок не обрезается.
struct SquareCoverTests {
    typealias RGB = (r: UInt8, g: UInt8, b: UInt8)

    /// Картинка w×h, цвет точки — из `color(x, y)` (y = 0 — верх).
    static func image(_ width: Int, _ height: Int, _ color: (Int, Int) -> RGB) throws -> CGImage {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let c = color(x, y)
                let i = (y * width + x) * 4
                bytes[i] = c.r
                bytes[i + 1] = c.g
                bytes[i + 2] = c.b
            }
        }
        let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
        return try #require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                    bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                    provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }

    /// Пёстрый светлый рисунок: обложка альбома.
    static func art(_ x: Int, _ y: Int) -> RGB {
        (UInt8(60 + (x * 7) % 180), UInt8(80 + (y * 5) % 160), UInt8(100 + ((x + y) * 3) % 150))
    }

    /// Поле видео: почти чёрное, с шумом сжатия (0…12) и редкими выбросами.
    static func bar(_ x: Int, _ y: Int) -> RGB {
        let n = UInt8((x * 31 + y * 17) % 13)
        if (x * 7 + y * 13) % 211 == 0 { return (180, 180, 180) }   // ≈ 0,5 % выбросов
        return (n, n, n / 2)
    }

    static func encode(_ image: CGImage, type: UTType, quality: Double = 0.8) throws -> Data {
        let data = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(data as CFMutableData, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        #expect(CGImageDestinationFinalize(dest))
        return data as Data
    }

    static func near(_ rect: CGRect?, _ expected: CGRect, tolerance: CGFloat = 2) -> Bool {
        guard let rect else { return false }
        return abs(rect.minX - expected.minX) <= tolerance && abs(rect.minY - expected.minY) <= tolerance
            && abs(rect.width - expected.width) <= tolerance && abs(rect.height - expected.height) <= tolerance
            && rect.width == rect.height
    }

    // MARK: - Поля

    /// Кадр 16:9, в нём квадратная обложка с чёрными полями слева и справа → ровно эта обложка.
    @Test func pillarboxedSquareBecomesThatSquare() throws {
        let frame = try Self.image(1_280, 720) { x, y in (280..<1_000).contains(x) ? Self.art(x, y) : Self.bar(x, y) }
        let rect = SquareCover.cropRect(for: frame)
        #expect(Self.near(rect, CGRect(x: 280, y: 0, width: 720, height: 720)))
    }

    /// То же после JPEG (как миниатюра YouTube): «звон» у края и шум не мешают, ±2 px.
    @Test func pillarboxedSquareSurvivesJPEG() throws {
        let frame = try Self.image(1_280, 720) { x, y in (280..<1_000).contains(x) ? Self.art(x, y) : Self.bar(x, y) }
        let jpeg = try Self.encode(frame, type: .jpeg, quality: 0.7)
        let square = try #require(SquareCover.decodeSquare(data: jpeg, maxPixels: 1_200))
        #expect(abs(square.width - 720) <= 2 && square.width == square.height)
        // Края квадрата — рисунок, а не остатки поля.
        let pixels = try #require(SquareCover.Pixels(square))
        let side = square.width
        for (x, y) in [(0, side / 2), (side - 1, side / 2), (side / 2, 0), (side / 2, side - 1)] {
            #expect(pixels.level(x, y) > 40, "край (\(x), \(y)) тёмный")
        }
    }

    /// 4:3 с полями сверху и снизу (внутри картинка 16:9) → поля срезаны, затем квадрат по центру.
    @Test func letterboxedFourByThreeIsTrimmedThenSquared() throws {
        let frame = try Self.image(640, 480) { x, y in (60..<420).contains(y) ? Self.art(x, y) : Self.bar(x, y) }
        let rect = SquareCover.cropRect(for: frame)
        #expect(Self.near(rect, CGRect(x: 140, y: 60, width: 360, height: 360)))
    }

    /// hqdefault YouTube: 480×360, сверху и снизу поля 4:3, внутри кадра 16:9 — квадрат 270 с полями по бокам.
    @Test func letterboxAndPillarboxTogether() throws {
        let frame = try Self.image(480, 360) { x, y in
            (105..<375).contains(x) && (45..<315).contains(y) ? Self.art(x, y) : Self.bar(x, y)
        }
        let rect = SquareCover.cropRect(for: frame)
        #expect(Self.near(rect, CGRect(x: 105, y: 45, width: 270, height: 270)))
    }

    /// Простой кадр 16:9 без полей → квадрат по центру.
    @Test func plainFrameBecomesCenterSquare() throws {
        let frame = try Self.image(1_280, 720, Self.art)
        #expect(SquareCover.cropRect(for: frame) == CGRect(x: 280, y: 0, width: 720, height: 720))
        let square = SquareCover.squared(frame)
        #expect(square.width == 720 && square.height == 720)
    }

    /// Квадрат в ровной чёрной рамке со всех сторон — рамка срезается.
    @Test func blackFrameAroundSquareIsTrimmed() throws {
        let framed = try Self.image(400, 400) { x, y in
            (20..<380).contains(x) && (20..<380).contains(y) ? Self.art(x, y) : Self.bar(x, y)
        }
        #expect(Self.near(SquareCover.cropRect(for: framed), CGRect(x: 20, y: 20, width: 360, height: 360)))
    }

    // MARK: - Тёмный рисунок (страховка)

    static func disk(cx: Int, cy: Int, r: Int) -> (Int, Int) -> RGB {
        { x, y in
            let (dx, dy) = (x - cx, y - cy)
            return dx * dx + dy * dy <= r * r ? (230, 210, 190) : (3, 3, 3)
        }
    }

    /// Квадратный тёмный рисунок: светлый круг на чёрном. Поля съели бы больше 60 % — картинка как есть.
    @Test func smallDiskOnBlackIsNotTrimmed() throws {
        let dark = try Self.image(1_000, 1_000, Self.disk(cx: 500, cy: 500, r: 150))
        #expect(SquareCover.cropRect(for: dark) == nil)
    }

    /// Круг побольше проходит ограничения 60/40 %, но край за «полем» — не рисунок: тоже как есть.
    @Test func largeDiskOnBlackIsNotTrimmed() throws {
        let dark = try Self.image(1_000, 1_000, Self.disk(cx: 500, cy: 500, r: 250))
        #expect(SquareCover.cropRect(for: dark) == nil)
        let image = try Self.image(1_000, 1_000, Self.disk(cx: 500, cy: 500, r: 250))
        #expect(SquareCover.squared(image) === image)
    }

    /// Тёмный кадр 16:9 с кругом в центре: квадрат по центру во всю высоту, а не по кругу.
    @Test func darkWideFrameGetsCenterSquareNotTheDisk() throws {
        let dark = try Self.image(1_280, 720, Self.disk(cx: 640, cy: 360, r: 200))
        #expect(SquareCover.cropRect(for: dark) == CGRect(x: 280, y: 0, width: 720, height: 720))
    }

    /// Тёмный рисунок не по центру: тёмная сторона шире другой — режем не больше меньшей (здесь — ничего).
    @Test func offCenterDarkArtIsNotCutOneSided() throws {
        let dark = try Self.image(800, 800) { x, y in
            (500..<790).contains(x) && (100..<700).contains(y) ? Self.art(x, y) : (2, 2, 2)
        }
        #expect(SquareCover.cropRect(for: dark) == nil)
    }

    /// Совсем чёрная картинка — не поля: квадрат по центру, без обрезки до нуля.
    @Test func allBlackIsOnlySquared() throws {
        let black = try Self.image(640, 360) { _, _ in (0, 0, 0) }
        #expect(SquareCover.cropRect(for: black) == CGRect(x: 140, y: 0, width: 360, height: 360))
        let square = try Self.image(300, 300) { _, _ in (0, 0, 0) }
        #expect(SquareCover.cropRect(for: square) == nil)
    }

    // MARK: - Квадрат уже

    /// Квадрат без полей не трогаем: та же картинка; почти квадрат (2 %) — тоже.
    @Test func squareIsUnchanged() throws {
        let square = try Self.image(544, 544, Self.art)
        #expect(SquareCover.cropRect(for: square) == nil)
        #expect(SquareCover.squared(square) === square)
        let almost = try Self.image(600, 590, Self.art)
        #expect(SquareCover.cropRect(for: almost) == nil)
    }

    // MARK: - Декод

    /// Квадрат не больше maxPixels по стороне, исходник не растягивается.
    @Test func decodeSquareNeverUpscales() throws {
        let small = try Self.encode(try Self.image(300, 200, Self.art), type: .png)
        let s = try #require(SquareCover.decodeSquare(data: small, maxPixels: 1_200))
        #expect(s.width == 200 && s.height == 200)
        let big = try Self.encode(try Self.image(2_400, 1_350, Self.art), type: .png)
        let b = try #require(SquareCover.decodeSquare(data: big, maxPixels: 1_200))
        #expect(b.width == 1_200 && b.height == 1_200)
        #expect(SquareCover.decodeSquare(data: Data("не картинка".utf8), maxPixels: 100) == nil)
    }

    @Test(.cleansTemp) func decodeSquareFromFile() throws {
        let url = TempFiles.url("square", suffix: ".png")
        try Self.encode(try Self.image(640, 360, Self.art), type: .png).write(to: url)
        let s = try #require(SquareCover.decodeSquare(url: url, maxPixels: 200))
        #expect(s.width == 200 && s.height == 200)
        #expect(SquareCover.decodeSquare(url: url.appending(path: "нет"), maxPixels: 200) == nil)
    }

    /// Декоды идут по одному, не на пуле: десять одновременных запросов — ни одного параллельного.
    @Test func coverDecodingRunsOneAtATime() async {
        final class Gauge: @unchecked Sendable {
            let lock = NSLock()
            var running = 0
            var peak = 0
            func enter() { lock.withLock { running += 1; peak = max(peak, running) } }
            func leave() { lock.withLock { running -= 1 } }
        }
        let gauge = Gauge()
        let results = await withTaskGroup(of: Int.self) { group in
            for n in 0..<10 {
                group.addTask {
                    await CoverDecoding.run {
                        gauge.enter()
                        Thread.sleep(forTimeInterval: 0.005)
                        gauge.leave()
                        return n
                    }
                }
            }
            return await group.reduce(into: []) { $0.append($1) }
        }
        #expect(results.sorted() == Array(0..<10))
        #expect(gauge.peak == 1)
    }

    @Test func fittedShrinksOnlyLarger() throws {
        let image = try Self.image(400, 400, Self.art)
        #expect(SquareCover.fitted(image, maxPixels: 1_200) === image)
        let small = SquareCover.fitted(image, maxPixels: 200)
        #expect(small.width == 200 && small.height == 200)
    }
}
