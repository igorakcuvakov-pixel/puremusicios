import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Core

public enum PlaylistCoverError: Error, Equatable, Sendable {
    case unreadable
    case writeFailed
}

/// Своя обложка плейлиста: Covers/playlist-<id>.jpg, квадрат до 1200 px. Файл есть — обложка своя, нет — коллаж;
/// схема базы не меняется. Синхронный: вызывать не с главного потока.
public struct PlaylistCovers: Sendable {
    public static let pixels = 1_200
    static let quality = 0.85

    public let paths: StoragePaths

    public init(paths: StoragePaths) {
        self.paths = paths
    }

    public func url(_ playlistID: String) -> URL { paths.playlistCoverURL(id: playlistID) }

    /// Центральный квадрат картинки, не больше 1200 px, JPEG; заменяет прежнюю обложку.
    public func save(_ data: Data, for playlistID: String) throws {
        guard let image = Self.squared(data) else { throw PlaylistCoverError.unreadable }
        let fm = FileManager.default
        let target = url(playlistID)
        let tmp = FileNaming.temporaryURL(base: target.deletingPathExtension(), ext: "jpg")
        do {
            try fm.createDirectory(at: paths.coversDir, withIntermediateDirectories: true)
            try? fm.removeItem(at: tmp)
            guard let dest = CGImageDestinationCreateWithURL(tmp as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
            else { throw PlaylistCoverError.writeFailed }
            CGImageDestinationAddImage(dest, image,
                                       [kCGImageDestinationLossyCompressionQuality: Self.quality] as CFDictionary)
            guard CGImageDestinationFinalize(dest) else { throw PlaylistCoverError.writeFailed }
            if fm.fileExists(atPath: target.path(percentEncoded: false)) {
                _ = try fm.replaceItemAt(target, withItemAt: tmp)
            } else {
                try fm.moveItem(at: tmp, to: target)
            }
        } catch {
            try? fm.removeItem(at: tmp)
            throw PlaylistCoverError.writeFailed
        }
    }

    /// Своей обложки нет — это не ошибка.
    public func remove(_ playlistID: String) {
        try? FileManager.default.removeItem(at: url(playlistID))
    }

    public func exists(_ playlistID: String) -> Bool {
        FileManager.default.fileExists(atPath: url(playlistID).path(percentEncoded: false))
    }

    /// Плейлисты со своей обложкой: id → ревизия (время записи, мс) — по ней вид сбрасывает кэш картинки.
    public func all() -> [String: Int] {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: paths.coversDir, includingPropertiesForKeys: keys)) ?? []
        var result: [String: Int] = [:]
        for file in files where file.lastPathComponent.hasPrefix(Self.prefix) && file.pathExtension == "jpg"
            && !FileNaming.isTemporary(file.lastPathComponent) {
            let id = String(file.deletingPathExtension().lastPathComponent.dropFirst(Self.prefix.count))
            let date = (try? file.resourceValues(forKeys: Set(keys)))?.contentModificationDate ?? .distantPast
            result[id] = Int(date.timeIntervalSince1970 * 1_000)
        }
        return result
    }

    static let prefix = "playlist-"

    /// Центральный квадрат с учётом поворота, уменьшенный до 1200 px. Меньшие картинки не растягиваются.
    static func squared(_ data: Data) -> CGImage? {
        guard let image = ImageDownsampler.cgImage(data: data, maxPixels: 20_000) else { return nil }
        let side = min(image.width, image.height)
        let crop = CGRect(x: (image.width - side) / 2, y: (image.height - side) / 2, width: side, height: side)
        guard let square = image.cropping(to: crop) else { return nil }
        guard side > pixels else { return square }
        return resized(square, to: pixels)
    }

    private static func resized(_ image: CGImage, to side: Int) -> CGImage? {
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        return context.makeImage()
    }
}
