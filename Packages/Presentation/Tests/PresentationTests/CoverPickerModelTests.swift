import CoreGraphics
import Foundation
import Synchronization
import Testing
import Core
import Library
import Recognizer
@testable import Presentation

/// Подделка сети, CoverStore и библиотеки для шторки «Обложка».
final class FakeCoverPicking: Sendable {
    private struct State {
        var lookup = CoverLookup(options: [], failures: [:])
        var asked: [(String?, String?, String?)] = []
        var failingDownloads: [URL: Error] = [:]
        var ingestError: Error?
        var ingested: [(String, CoverSource)] = []
        var set: [(String, CoverScope)] = []
    }

    private let state = Mutex(State())

    func answer(_ lookup: CoverLookup) { state.withLock { $0.lookup = lookup } }
    func failDownload(_ url: URL, _ error: Error) { state.withLock { $0.failingDownloads[url] = error } }
    func failIngest(_ error: Error) { state.withLock { $0.ingestError = error } }

    var asked: [(String?, String?, String?)] { state.withLock { $0.asked } }
    var ingested: [(String, CoverSource)] { state.withLock { $0.ingested } }
    var set: [(String, CoverScope)] { state.withLock { $0.set } }

    var dependencies: CoverPickerModel.Dependencies {
        CoverPickerModel.Dependencies(
            options: { [self] artist, album, title in
                state.withLock {
                    $0.asked.append((artist, album, title))
                    return $0.lookup
                }
            },
            download: { [self] url in
                if let error = state.withLock({ $0.failingDownloads[url] }) { throw error }
                return Data(url.lastPathComponent.utf8)
            },
            ingest: { [self] data, source in
                try state.withLock { s in
                    if let error = s.ingestError { throw error }
                    s.ingested.append((String(decoding: data, as: UTF8.self), source))
                }
                return CoverRecord(sha256: String(decoding: data, as: UTF8.self), source: source, width: 1_200,
                                   height: 1_200, tintHex: "#000000")
            },
            setCover: { [self] cover, scope in state.withLock { $0.set.append((cover.sha256, scope)) } })
    }
}

@MainActor
struct CoverPickerModelTests {
    static let option = CoverOption(source: .itunes, previewURL: URL(string: "https://img.test/p.jpg")!,
                                     fullURL: URL(string: "https://img.test/full.jpg")!, caption: "Звезда по имени Солнце · Кино")
    static let inAlbum = LibraryTrack.sample(id: "t1", title: "Звезда по имени Солнце", artist: "Кино", ms: 225_000,
                                             album: "Звезда по имени Солнце", albumID: "al1")
    static let single = LibraryTrack.sample(id: "t2", title: "Kerala", artist: "Bonobo", ms: 240_000)

    @Test func loadsOptionsForTheAlbum() async {
        let fake = FakeCoverPicking()
        fake.answer(CoverLookup(options: [Self.option], failures: [:]))
        let model = CoverPickerModel(track: Self.inAlbum, dependencies: fake.dependencies)
        #expect(model.status == .idle && model.options.isEmpty)
        await model.load()
        #expect(model.options == [Self.option] && model.note == nil && model.status == .idle)
        #expect(fake.asked.first?.0 == "Кино" && fake.asked.first?.1 == "Звезда по имени Солнце")
        #expect(model.searchQuery == "Кино Звезда по имени Солнце")
        #expect(model.canChooseAlbum && model.scope == .track("t1"))
    }

    @Test func trackWithoutAlbumHasNoSwitchAndSearchesByTitle() async {
        let fake = FakeCoverPicking()
        let model = CoverPickerModel(track: Self.single, dependencies: fake.dependencies)
        await model.load()
        #expect(!model.canChooseAlbum)
        #expect(fake.asked.first?.1 == nil && fake.asked.first?.2 == "Kerala")
        #expect(model.searchQuery == "Bonobo Kerala")
        #expect(model.note == "Не нашлось вариантов")
    }

    @Test func noNetworkIsAnEmptyListWithANote() async {
        let fake = FakeCoverPicking()
        fake.answer(CoverLookup(options: [], failures: [.itunes: "нет сети", .musicbrainz: "нет сети", .deezer: "нет сети"]))
        let model = CoverPickerModel(track: Self.inAlbum, dependencies: fake.dependencies)
        await model.load()
        #expect(model.options.isEmpty && model.note == "Не нашлось: нет сети")
    }

    @Test func wholeAlbumSwitchSetsTheAlbumCover() async {
        let fake = FakeCoverPicking()
        let model = CoverPickerModel(track: Self.inAlbum, dependencies: fake.dependencies)
        model.wholeAlbum = true
        #expect(model.scope == .album("al1"))
        await model.choose(Self.option)
        #expect(fake.ingested.first?.0 == "full.jpg" && fake.ingested.first?.1 == .itunes)
        #expect(fake.set.first?.0 == "full.jpg" && fake.set.first?.1 == .album("al1"))
        #expect(model.isDone && model.status == .idle)
    }

    @Test func ownPictureGoesToTheTrackByDefault() async {
        let fake = FakeCoverPicking()
        let model = CoverPickerModel(track: Self.inAlbum, dependencies: fake.dependencies)
        await model.apply(data: Data("crop".utf8), source: .photos)
        #expect(fake.set.first?.0 == "crop" && fake.set.first?.1 == .track("t1"))
        #expect(model.isDone)
    }

    @Test func downloadFailureKeepsTheOldCover() async {
        let fake = FakeCoverPicking()
        fake.failDownload(Self.option.fullURL, LookupError.http(403))
        let model = CoverPickerModel(track: Self.inAlbum, dependencies: fake.dependencies)
        await model.choose(Self.option)
        #expect(model.status == .failed("Не удалось скачать обложку: HTTP 403"))
        #expect(fake.set.isEmpty && !model.isDone)
    }

    @Test func unreadablePictureIsSaidSo() async {
        let fake = FakeCoverPicking()
        fake.failIngest(CoverError.unreadable)
        let model = CoverPickerModel(track: Self.inAlbum, dependencies: fake.dependencies)
        await model.apply(data: Data("junk".utf8), source: .file)
        #expect(model.status == .failed("Картинка не читается"))
        #expect(fake.set.isEmpty)
    }
}

struct CropGeometryTests {
    @Test func wideImageCropsTheCentre() {
        let r = CropGeometry.cropRect(imageSize: CGSize(width: 2_000, height: 1_000), viewport: 300, scale: 1, offset: .zero)
        #expect(r == CGRect(x: 500, y: 0, width: 1_000, height: 1_000))
    }

    @Test func tallImageCropsTheCentre() {
        let r = CropGeometry.cropRect(imageSize: CGSize(width: 1_000, height: 2_000), viewport: 300, scale: 1, offset: .zero)
        #expect(r == CGRect(x: 0, y: 500, width: 1_000, height: 1_000))
    }

    @Test func doubleScaleWithAShift() {
        // 1000 px в рамке 300 pt: 0,3 px→pt, ×2 — 0,6; сдвиг на 75 pt вправо показывает левее на 125 px
        let centred = CropGeometry.cropRect(imageSize: CGSize(width: 1_000, height: 1_000), viewport: 300, scale: 2,
                                            offset: .zero)
        #expect(centred == CGRect(x: 250, y: 250, width: 500, height: 500))
        let shifted = CropGeometry.cropRect(imageSize: CGSize(width: 1_000, height: 1_000), viewport: 300, scale: 2,
                                            offset: CGSize(width: 75, height: 0))
        #expect(shifted == CGRect(x: 125, y: 250, width: 500, height: 500))
    }

    @Test func offsetIsClampedSoTheFrameStaysOnThePicture() {
        let size = CGSize(width: 2_000, height: 1_000)
        let clamped = CropGeometry.clampedOffset(imageSize: size, viewport: 300, scale: 1, offset: CGSize(width: 900, height: 40))
        #expect(clamped == CGSize(width: 150, height: 0))
        let r = CropGeometry.cropRect(imageSize: size, viewport: 300, scale: 1, offset: CGSize(width: 900, height: 40))
        #expect(r == CGRect(x: 0, y: 0, width: 1_000, height: 1_000))
        #expect(CropGeometry.clampedScale(0.5) == 1 && CropGeometry.clampedScale(9) == CropGeometry.maxScale)
    }
}
