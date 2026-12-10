import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import Core
@testable import Recognizer

@Suite(.cleansTemp)
struct CoverStoreTests {
    static func png(width: Int, height: Int, red: CGFloat, green: CGFloat, blue: CGFloat) throws -> Data {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: red, green: green, blue: blue, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(data as CFMutableData, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        #expect(CGImageDestinationFinalize(dest))
        return data as Data
    }

    static func pixelSize(_ url: URL) throws -> (Int, Int) {
        let src = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let props = try #require(CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any])
        return (props[kCGImagePropertyPixelWidth] as? Int ?? 0, props[kCGImagePropertyPixelHeight] as? Int ?? 0)
    }

    static func makeStore() throws -> CoverStore {
        let root = TempFiles.url("covers")
        let paths = StoragePaths(root: root)
        try paths.createDirectories()
        return CoverStore(paths: paths)
    }

    /// Не квадрат — на диске квадрат по центру (меньше 1200 не растягиваем); в записи — форма исходника.
    @Test func smallImageIsStoredSquareWithTint() throws {
        let store = try Self.makeStore()
        let data = try Self.png(width: 400, height: 300, red: 1, green: 0, blue: 0)
        let r = try store.ingest(data, source: .youtubeFrame)
        let expectedSHA = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #expect(r.sha256 == expectedSHA)
        #expect(r.source == .youtubeFrame)
        #expect(r.width == 400 && r.height == 300)   // форма исходника: «Кадр видео» ищет по ней
        let rgb = try #require(UInt32(r.tintHex.dropFirst(), radix: 16))
        #expect(rgb >> 16 >= 250 && (rgb >> 8) & 0xFF <= 5 && rgb & 0xFF <= 5)   // красный
        #expect(try Self.pixelSize(store.paths.coverURL(sha256: r.sha256)) == (300, 300))
        let thumb = try Self.pixelSize(store.paths.coverThumbURL(sha256: r.sha256))
        #expect(thumb == (200, 200))
    }

    @Test func bigImageIsScaledTo1200And200() throws {
        let store = try Self.makeStore()
        let r = try store.ingest(Self.png(width: 1_600, height: 1_600, red: 0.4, green: 0.2, blue: 0.1), source: .web)
        #expect(r.width == 1_200 && r.height == 1_200)
        #expect(try Self.pixelSize(store.paths.coverURL(sha256: r.sha256)) == (1_200, 1_200))
        #expect(try Self.pixelSize(store.paths.coverThumbURL(sha256: r.sha256)) == (200, 200))
    }

    @Test func sameBytesGiveSameRecordAndFiles() throws {
        let store = try Self.makeStore()
        let data = try Self.png(width: 300, height: 300, red: 0, green: 0, blue: 1)
        let first = try store.ingest(data, source: .youtubeFrame)
        let second = try store.ingest(data, source: .youtubeFrame)
        #expect(first == second)
        let files = try FileManager.default.contentsOfDirectory(atPath: store.paths.coversDir.path(percentEncoded: false))
        #expect(files.sorted() == ["\(first.sha256).heic", "\(first.sha256)_t.heic"])
    }

    @Test func garbageIsRejected() throws {
        let store = try Self.makeStore()
        #expect(throws: CoverError.unreadable) {
            try store.ingest(Data("not an image".utf8), source: .web)
        }
    }

    @Test func noTemporaryFilesRemainAfterIngest() throws {
        let store = try Self.makeStore()
        _ = try store.ingest(Self.png(width: 300, height: 300, red: 0, green: 1, blue: 0), source: .web)
        let files = try FileManager.default.contentsOfDirectory(atPath: store.paths.coversDir.path(percentEncoded: false))
        #expect(files.count == 2)
        #expect(files.allSatisfy { !FileNaming.isTemporary($0) })
    }

    @Test func reingestRestoresMissingThumb() throws {
        let store = try Self.makeStore()
        let data = try Self.png(width: 300, height: 200, red: 0, green: 0, blue: 1)
        let r = try store.ingest(data, source: .web)
        let thumbURL = store.paths.coverThumbURL(sha256: r.sha256)
        try FileManager.default.removeItem(at: thumbURL)
        _ = try store.ingest(data, source: .web)
        #expect(FileManager.default.fileExists(atPath: store.paths.coverURL(sha256: r.sha256).path(percentEncoded: false)))
        #expect(try Self.pixelSize(thumbURL) == (200, 200))
    }
}
