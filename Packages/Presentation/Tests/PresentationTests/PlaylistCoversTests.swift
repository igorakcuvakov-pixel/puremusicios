import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import Core
@testable import Presentation

/// Своя обложка плейлиста: файл Covers/playlist-<id>.jpg — без схемы базы.
@Suite(.cleansTemp)
struct PlaylistCoversTests {
    static func png(width: Int, height: Int) throws -> Data {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(data as CFMutableData, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        #expect(CGImageDestinationFinalize(dest))
        return data as Data
    }

    static func stored(_ url: URL) throws -> (type: String, width: Int, height: Int) {
        let src = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let props = try #require(CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any])
        return (CGImageSourceGetType(src) as String? ?? "", props[kCGImagePropertyPixelWidth] as? Int ?? 0,
                props[kCGImagePropertyPixelHeight] as? Int ?? 0)
    }

    func covers() -> PlaylistCovers {
        PlaylistCovers(paths: StoragePaths(root: TempFiles.url("plcovers")))
    }

    @Test func wideImageIsCroppedToSquareJPEG() throws {
        let covers = covers()
        try covers.save(Self.png(width: 800, height: 500), for: "p1")
        let (type, width, height) = try Self.stored(covers.url("p1"))
        #expect(type == UTType.jpeg.identifier)
        #expect(width == 500 && height == 500)
        #expect(covers.exists("p1"))
    }

    @Test func bigImageIsDownscaledTo1200() throws {
        let covers = covers()
        try covers.save(Self.png(width: 2_400, height: 1_800), for: "p1")
        let (_, width, height) = try Self.stored(covers.url("p1"))
        #expect(width == 1_200 && height == 1_200)
    }

    @Test func saveReplacesAndAllListsRevisions() throws {
        let covers = covers()
        try covers.save(Self.png(width: 300, height: 300), for: "a")
        try covers.save(Self.png(width: 600, height: 600), for: "a")
        try covers.save(Self.png(width: 300, height: 300), for: "b")
        #expect(try Self.stored(covers.url("a")).width == 600)
        #expect(Set(covers.all().keys) == ["a", "b"])
    }

    @Test func removeBringsBackCollage() throws {
        let covers = covers()
        try covers.save(Self.png(width: 300, height: 300), for: "a")
        covers.remove("a")
        covers.remove("a")                                  // повторно — не ошибка
        #expect(!covers.exists("a"))
        #expect(covers.all().isEmpty)
    }

    @Test func garbageIsRejectedAndLeavesNothing() throws {
        let covers = covers()
        #expect(throws: PlaylistCoverError.unreadable) { try covers.save(Data("не картинка".utf8), for: "a") }
        #expect(!covers.exists("a"))
    }
}
