import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import Core
import Library
@testable import Player

/// Экран блокировки: квадрат обложки готовится вне главного потока; поля кадра YouTube срезаны; переписанный файл
/// перечитывается.
@MainActor
@Suite(.cleansTemp, .serialized)
struct LockScreenArtworkTests {
    let helper = ShuffleRepeatRemoveTests()

    /// Кадр 1280×720: квадратная «обложка» 720 по центру, по бокам чёрные поля.
    static func pillarboxed(_ type: UTType, art: (UInt8, UInt8, UInt8) = (230, 140, 40)) throws -> Data {
        let (width, height) = (1_280, 720)
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 0.01, green: 0.01, blue: 0.01, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(red: CGFloat(art.0) / 255, green: CGFloat(art.1) / 255, blue: CGFloat(art.2) / 255, alpha: 1)
        context.fill(CGRect(x: 280, y: 0, width: 720, height: 720))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(data as CFMutableData, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        #expect(CGImageDestinationFinalize(dest))
        return data as Data
    }

    func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    /// Обложка трека (HEIC 16:9 с полями): сразу nil, декод в фоне, затем — квадрат 720 без полей и повторная публикация.
    @Test func libraryCoverIsSquaredOffTheMainThread() async throws {
        let paths = StoragePaths(root: TempFiles.url("lockscreen"))
        try paths.createDirectories()
        try Self.pillarboxed(.heic).write(to: paths.coverURL(sha256: "abc"))
        let artwork = LockScreenArtwork()
        var ready = 0
        artwork.onReady = { ready += 1 }
        let remote = RemoteArtwork()
        #expect(artwork.image(for: .library(sha256: "abc"), paths: paths, remote: remote) == nil)
        #expect(artwork.image(for: .library(sha256: "abc"), paths: paths, remote: remote) == nil)   // одна загрузка
        try await waitUntil { ready == 1 }
        let image = try #require(artwork.image(for: .library(sha256: "abc"), paths: paths, remote: remote))
        #expect(abs(image.width - 720) <= 2 && image.width == image.height)
        #expect(ready == 1)
    }

    /// Миниатюра потока: пока байтов нет — ничего не готовим; пришли — квадрат.
    @Test func streamThumbnailIsSquaredOnceBytesArrive() async throws {
        let paths = StoragePaths(root: TempFiles.url("lockscreen"))
        let url = URL(string: "https://i.ytimg.com/vi/x/hq720.jpg")!
        let artwork = LockScreenArtwork()
        var ready = 0
        artwork.onReady = { ready += 1 }
        let remote = RemoteArtwork()
        #expect(artwork.image(for: .remote(url), paths: paths, remote: remote) == nil)
        try await Task.sleep(for: .milliseconds(50))
        #expect(ready == 0)
        remote.begin(url)
        remote.finish(url, data: try Self.pillarboxed(.jpeg))
        #expect(artwork.image(for: .remote(url), paths: paths, remote: remote) == nil)
        try await waitUntil { ready == 1 }
        let image = try #require(artwork.image(for: .remote(url), paths: paths, remote: remote))
        #expect(abs(image.width - 720) <= 2 && image.width == image.height)
    }

    /// Битый файл — без картинки и без бесконечных повторов.
    @Test func unreadableCoverGivesNoPicture() async throws {
        let paths = StoragePaths(root: TempFiles.url("lockscreen"))
        try paths.createDirectories()
        try Data("не картинка".utf8).write(to: paths.coverURL(sha256: "bad"))
        let artwork = LockScreenArtwork()
        let remote = RemoteArtwork()
        #expect(artwork.image(for: .library(sha256: "bad"), paths: paths, remote: remote) == nil)
        try await Task.sleep(for: .milliseconds(200))
        #expect(artwork.image(for: .library(sha256: "bad"), paths: paths, remote: remote) == nil)
        #expect(artwork.image(for: .none, paths: paths, remote: remote) == nil)
    }

    /// Файл переписан: старая картинка забыта, новая читается заново.
    @Test func rewrittenCoverIsReadAgain() async throws {
        let paths = StoragePaths(root: TempFiles.url("lockscreen"))
        try paths.createDirectories()
        let file = paths.coverURL(sha256: "abc")
        try Self.pillarboxed(.png).write(to: file)
        let artwork = LockScreenArtwork()
        var ready = 0
        artwork.onReady = { ready += 1 }
        let remote = RemoteArtwork()
        _ = artwork.image(for: .library(sha256: "abc"), paths: paths, remote: remote)
        try await waitUntil { ready == 1 }
        #expect(!artwork.invalidate(sha256s: ["other"]))
        #expect(artwork.image(for: .library(sha256: "abc"), paths: paths, remote: remote) != nil)
        try Self.pillarboxed(.png, art: (20, 200, 90)).write(to: file)
        #expect(artwork.invalidate(sha256s: ["abc"]))
        #expect(artwork.image(for: .library(sha256: "abc"), paths: paths, remote: remote) == nil)
        try await waitUntil { ready == 2 }
        let image = try #require(artwork.image(for: .library(sha256: "abc"), paths: paths, remote: remote))
        let pixels = try #require(SquareCoverProbe.green(image))
        #expect(pixels > 150)
    }

    /// Движок: переписали обложку того, что играет, — публикация заново; чужую — тишина.
    @Test func engineRepublishesWhenCurrentCoverIsRewritten() async throws {
        let (paths, tracks) = try helper.makeLibrary(2)
        var withCover = tracks
        withCover[0].coverSHA256 = "abc"
        let engine = PlayerEngine(paths: paths)
        var published: [NowPlayingInfo?] = []
        engine.nowPlayingSink = { info, _, _ in published.append(info) }
        await engine.play(withCover, startAt: 0)
        let before = published.count
        engine.coverFilesRewritten(["other"])
        #expect(published.count == before)
        engine.coverFilesRewritten(["abc"])
        #expect(published.count == before + 1)
        #expect(published.last??.artwork == .library(sha256: "abc"))
        engine.pause()
    }
}

/// Зелёный канал центральной точки.
enum SquareCoverProbe {
    static func green(_ image: CGImage) -> Int? {
        var pixel = [UInt8](repeating: 0, count: 4)
        let drawn = pixel.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: -CGFloat(image.width) / 2, y: -CGFloat(image.height) / 2,
                                           width: CGFloat(image.width), height: CGFloat(image.height)))
            return true
        }
        return drawn ? Int(pixel[1]) : nil
    }
}
