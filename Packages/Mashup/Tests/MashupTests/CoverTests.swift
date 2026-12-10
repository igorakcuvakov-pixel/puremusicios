import Core
import CoreGraphics
import Foundation
import ImageIO
import Library
import Recognizer
import Testing
import UniformTypeIdentifiers
@testable import Mashup

/// Коллаж-обложка рендера: раскладка клеток, обрезка по центру, порядок звучания, обложка трека-миксапа.
@Suite(.serialized, .cleansTemp)
struct CoverTests {
    typealias RGB = (r: Int, g: Int, b: Int)

    static func solid(_ color: RGB, width: Int = 300, height: Int = 300) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(srgbRed: CGFloat(color.r) / 255, green: CGFloat(color.g) / 255,
                                     blue: CGFloat(color.b) / 255, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }

    static func png(_ image: CGImage) -> Data {
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    /// Цвет пикселя (x, y от верхнего левого угла).
    static func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> RGB {
        let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
        let i = (y * image.width + x) * 4   // буфер контекста — сверху вниз
        return (Int(bytes[i]), Int(bytes[i + 1]), Int(bytes[i + 2]))
    }

    static func near(_ a: RGB, _ b: RGB, _ tolerance: Int = 12) -> Bool {
        abs(a.r - b.r) <= tolerance && abs(a.g - b.g) <= tolerance && abs(a.b - b.b) <= tolerance
    }

    static let red: RGB = (220, 30, 30), green: RGB = (30, 200, 60), blue: RGB = (30, 60, 220), yellow: RGB = (230, 210, 40)

    @Test func layoutsForOneToFiveCovers() throws {
        let images = [Self.red, Self.green, Self.blue, Self.yellow, (0, 0, 0)].map { Self.solid($0) }
        let side = 400
        let one = try #require(MashupCover.collage(Array(images.prefix(1)), side: side))
        #expect(one.width == side && one.height == side)
        #expect(Self.near(Self.pixel(one, 10, 10), Self.red) && Self.near(Self.pixel(one, 390, 390), Self.red))

        let two = try #require(MashupCover.collage(Array(images.prefix(2)), side: side))
        #expect(Self.near(Self.pixel(two, 100, 200), Self.red) && Self.near(Self.pixel(two, 300, 200), Self.green))

        let three = try #require(MashupCover.collage(Array(images.prefix(3)), side: side))
        #expect(Self.near(Self.pixel(three, 100, 50), Self.red) && Self.near(Self.pixel(three, 100, 350), Self.red))
        #expect(Self.near(Self.pixel(three, 300, 100), Self.green) && Self.near(Self.pixel(three, 300, 300), Self.blue))

        let four = try #require(MashupCover.collage(Array(images.prefix(4)), side: side))
        let five = try #require(MashupCover.collage(images, side: side))
        for image in [four, five] {
            #expect(Self.near(Self.pixel(image, 100, 100), Self.red) && Self.near(Self.pixel(image, 300, 100), Self.green))
            #expect(Self.near(Self.pixel(image, 100, 300), Self.blue) && Self.near(Self.pixel(image, 300, 300), Self.yellow))
        }
        #expect(MashupCover.collage([]) == nil)
    }

    /// Широкая картинка в квадратной клетке — середина: края (красный и зелёный) срезаны, синий в центре.
    @Test func wideCoverIsCroppedToItsCenter() throws {
        let context = CGContext(data: nil, width: 600, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        for (i, c) in [Self.red, Self.blue, Self.green].enumerated() {
            context.setFillColor(CGColor(srgbRed: CGFloat(c.r) / 255, green: CGFloat(c.g) / 255, blue: CGFloat(c.b) / 255,
                                         alpha: 1))
            context.fill(CGRect(x: i * 200, y: 0, width: 200, height: 200))
        }
        let wide = context.makeImage()!
        let collage = try #require(MashupCover.collage([wide], side: 300))
        #expect(Self.near(Self.pixel(collage, 5, 150), Self.blue) && Self.near(Self.pixel(collage, 295, 150), Self.blue))
    }

    /// Трек в библиотеке с обложкой заданного цвета.
    func addTrack(_ store: LibraryStore, version: String, title: String, color: RGB?) throws -> String {
        let cover = try color.map { try CoverStore(paths: store.paths).ingest(Self.png(Self.solid($0)), source: .file) }
        let url = FileNaming.temporaryURL(base: store.paths.musicDir.appending(path: version), ext: "caf")
        try TestAudio.writeClicks(to: url, seconds: 12, clicks: TestAudio.clickTrack(bpm: 120, seconds: 12), tone: 220)
        let packed = PackedVersion(id: version, temporaryURL: url, codec: .pcm, kbps: 3_072, mode: .passthrough,
                                   step: .transparent, sizeBytes: 1, loudnessLUFS: nil, peakDB: 0, gainDB: 0)
        let track = NewTrack(title: title, artistName: "Тест", albumTitle: nil, durationMs: 12_000,
                             passport: Passport(provider: .fileImport, providerID: version,
                                                source: SourceInfo(codec: .pcm, container: .caf, kbps: 3_072,
                                                                   lossless: true, sampleRate: 48_000),
                                                fetchedAt: .now),
                             cover: cover)
        return try store.commitVersion(packed, newTrack: track)
    }

    func project(_ store: LibraryStore, _ sources: [(id: String, version: String, title: String)]) -> MashupProject {
        var project = MashupProject(title: "Обложка", bpm: 120)
        project.lanes = [MashupLane(kind: .chain, name: "Цепочка", clips: sources.map { s in
            MashupClip(sourceTrackID: s.id, sourceFileVersionID: s.version, sourceTitle: s.title, sourceArtist: nil,
                       inSeconds: 0.25, outSeconds: 4.25, atBeat: 0, sourceBPM: 120)
        })]
        return MashupTimeline.layout(project)
    }

    @Test func sourceCoversFollowPlaybackOrderOncePerTrack() throws {
        let store = try LibraryStore(paths: StoragePaths(root: TempFiles.url("mx-lib")))
        let a = try addTrack(store, version: "va", title: "А", color: Self.red)
        let b = try addTrack(store, version: "vb", title: "Б", color: Self.blue)
        let c = try addTrack(store, version: "vc", title: "В", color: nil)
        let laid = project(store, [(b, "vb", "Б"), (c, "vc", "В"), (a, "va", "А"), (b, "vb", "Б")])
        let tracks = try store.allTracks()
        let sha = { (id: String) in tracks.first { $0.id == id }!.coverSHA256! }
        #expect(try MashupCover.sourceCovers(laid, store: store) == [sha(b), sha(a)])
    }

    /// Рендер в библиотеку: у трека-миксапа — коллаж «пополам» из обложек двух источников (в порядке звучания).
    @Test func exportedMashupGetsACollageCover() async throws {
        let store = try LibraryStore(paths: StoragePaths(root: TempFiles.url("mx-lib")))
        let a = try addTrack(store, version: "va", title: "А", color: Self.red)
        let b = try addTrack(store, version: "vb", title: "Б", color: Self.blue)
        var laid = project(store, [(a, "va", "А"), (b, "vb", "Б")])
        laid.lanes[0].clips[1].transition = .crossfade
        laid.lanes[0].clips[1].transitionBeats = 4
        try store.saveMashupProject(laid)
        let exporter = MashupExporter(workspace: MashupWorkspace(store: store,
                                                                 renderer: ClipRenderer(cacheDirectory: TempFiles.url("clips"))))
        let export = try await exporter.export(laid, playlistID: nil)
        let track = try #require(try store.allTracks().first { $0.id == export.trackID })
        let sha = try #require(track.coverSHA256)
        let url = store.paths.coverURL(sha256: sha)
        #expect(FileManager.default.fileExists(atPath: store.paths.coverThumbURL(sha256: sha).path(percentEncoded: false)))
        let image = try #require(CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
        #expect(image.width == MashupCover.side && image.height == MashupCover.side)
        #expect(Self.near(Self.pixel(image, 300, 600), Self.red, 20))
        #expect(Self.near(Self.pixel(image, 900, 600), Self.blue, 20))
    }

    @Test func noSourceCoversMeansNoCover() async throws {
        let store = try LibraryStore(paths: StoragePaths(root: TempFiles.url("mx-lib")))
        let a = try addTrack(store, version: "va", title: "А", color: nil)
        let laid = project(store, [(a, "va", "А")])
        try store.saveMashupProject(laid)
        #expect(try MashupCover.make(for: laid, store: store) == nil)
        let exporter = MashupExporter(workspace: MashupWorkspace(store: store,
                                                                 renderer: ClipRenderer(cacheDirectory: TempFiles.url("clips"))))
        let export = try await exporter.export(laid, playlistID: nil)
        let track = try #require(try store.allTracks().first { $0.id == export.trackID })
        #expect(track.coverSHA256 == nil)
    }
}
