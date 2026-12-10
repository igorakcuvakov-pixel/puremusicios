import AVFoundation
import Core
import Foundation
import Library
import Separation
import Testing
@testable import Mashup

/// «Минус» и «Акапелла» (план 24, срез 4): гейны стемов в клипе, отдельное от «запекаемого» стиля измерение,
/// без стемов — просьба разделить (а не весь трек вместо минуса), закрепление стемов, версия трека.
@Suite(.serialized, .cleansTemp)
struct StyleStemsTests {
    static let vocalHz = 880.0, musicHz = 220.0

    /// Стемы float32 48 кГц, 6 с: вокал — синус 880 Гц, ударные/бас/прочее — 220 Гц (по 0,15).
    static func stems(_ id: String) throws -> Stems {
        let directory = TempFiles.url("style-stems").appending(path: id, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let n = 6 * 48_000
        for stem in Stem.allCases {
            let buffer = AVAudioPCMBuffer(pcmFormat: ClipRenderer.format, frameCapacity: AVAudioFrameCount(n))!
            buffer.frameLength = AVAudioFrameCount(n)
            let hz = stem == .vocals ? vocalHz : musicHz
            let amplitude = stem == .vocals ? 0.4 : 0.15
            for c in 0..<2 {
                let data = buffer.floatChannelData![c]
                for i in 0..<n { data[i] = Float(amplitude * sin(2 * .pi * hz * Double(i) / 48_000)) }
            }
            let file = try AVAudioFile(forWriting: directory.appending(path: "\(stem.rawValue).caf"),
                                       settings: ClipRenderer.format.settings, commonFormat: .pcmFormatFloat32,
                                       interleaved: false)
            try file.write(from: buffer)
        }
        return Stems(fileVersionID: id, directory: directory, sampleRate: 48_000, frames: Int64(n))
    }

    static func amplitude(_ hz: Double, _ url: URL) throws -> Double {
        let (samples, _) = try TestAudio.readLeft(url)
        return StemStorageTests.amplitude(of: hz, in: samples[24_000..<120_000], rate: 48_000)
    }

    func project(_ trackID: String) -> MashupProject {
        var project = MashupProject(title: "Стемы", bpm: 120)
        project.lanes = [MashupLane(id: "L", kind: .chain, name: "Цепочка", clips: [
            MashupClip(id: "c", sourceTrackID: trackID, sourceFileVersionID: "va", sourceTitle: "Альфа",
                       sourceArtist: "Тест", inSeconds: 1, outSeconds: 5, atBeat: 0, sourceBPM: 120),
        ])]
        return project
    }

    @Test func stemPresetsMapping() {
        #expect(StyleSetting(.minus).intensity == 1 && StyleSetting(.acapella).intensity == 1)
        #expect([0.0, 0.5, 1].map { StyleSetting(.minus, intensity: $0).params.stemMix?.vocals } == [1, 0.5, 0])
        #expect([0.0, 0.5, 1].map { StyleSetting(.minus, intensity: $0).params.stemMix?.music } == [1, 1, 1])
        #expect([0.0, 0.5, 1].map { StyleSetting(.acapella, intensity: $0).params.stemMix?.music } == [1, 0.5, 0])
        #expect([0.0, 0.5, 1].map { StyleSetting(.acapella, intensity: $0).params.stemMix?.vocals } == [1, 1, 1])
        let minus = StyleSetting(.minus).params
        #expect(!minus.hasProcessor && !minus.hasRack && !minus.hasBed && minus.speed == 1)
        #expect(StylePreset.allCases.filter(\.needsStems) == [.minus, .acapella])
        #expect(TrackVersion.title("Песня", preset: .minus) == "Песня (минус)")
    }

    /// Стемовый пресет — своё измерение: «Минус» всего миксапа ложится в каждый клип вместе со «запекаемым» стилем
    /// дорожки; свой стемовый пресет клипа главнее.
    @Test func stemStyleIsItsOwnDimension() {
        let styles = MashupStyles(project: StyleSetting(.minus), lanes: ["L": StyleSetting(.nightcore)],
                                  clips: ["c2": StyleSetting(.acapella)])
        #expect(styles.clipStyle("c1", lane: "L") == StyleSetting(.nightcore))
        #expect(styles.stemStyle("c1", lane: "L") == StyleSetting(.minus))
        #expect(styles.clipStyle("c2", lane: "L") == StyleSetting(.nightcore))
        #expect(styles.stemStyle("c2", lane: "L") == StyleSetting(.acapella))
        #expect(MashupStyles(project: StyleSetting(.nightcore)).stemStyle("c1", lane: "L") == nil)

        let clip = MashupClip(id: "c", sourceTrackID: "t", sourceFileVersionID: "v", sourceTitle: "T", sourceArtist: nil,
                              inSeconds: 0, outSeconds: 4, atBeat: 0, sourceBPM: 120)
        let plain = ClipAudioKey(clip: clip)
        let minus = ClipAudioKey(clip: clip, style: StyleSetting(.nightcore), stemStyle: StyleSetting(.minus))
        #expect(plain.stemNames == nil && minus.stemNames == ["bass", "drums", "other", "vocals"])
        #expect(minus.style == StyleSetting(.nightcore) && minus.stemMix?.vocals == 0)
        #expect(minus.cacheFileName != ClipAudioKey(clip: clip, style: StyleSetting(.nightcore)).cacheFileName)
        // стемовый пресет, переданный как стиль клипа, — не «запекаемый» стиль, а гейны стемов
        let asStyle = ClipAudioKey(clip: clip, style: StyleSetting(.acapella))
        #expect(asStyle.style == nil && asStyle.stemStyle == StyleSetting(.acapella))
        // выбранные в клипе стемы остаются выбором клипа
        var vocalsOnly = clip
        vocalsOnly.stems = ["vocals"]
        #expect(ClipAudioKey(clip: vocalsOnly, stemStyle: StyleSetting(.minus)).stemNames == ["vocals"])
    }

    /// «Минус» убирает вокальный стем, «Акапелла» — музыку, «Сила» 0,5 — наполовину (−6 дБ).
    @Test func minusAndAcapellaMixTheStems() throws {
        let store = try LibraryStore(paths: StoragePaths(root: TempFiles.url("stems-lib")))
        let trackID = try TestAudio.addTrack(store, version: "va", title: "Альфа", bpm: 120, seconds: 6, providerID: "a")
        let stems = try Self.stems("va")
        let workspace = MashupWorkspace(store: store, renderer: ClipRenderer(cacheDirectory: TempFiles.url("clips")),
                                        stemCache: { $0 == "va" ? stems : nil })
        let laid = MashupTimeline.layout(project(trackID))
        func clip(_ setting: StyleSetting) throws -> URL {
            let plan = try workspace.makePlan(laid, styles: MashupStyles(project: setting))
            return try #require(plan.items.first).url
        }
        let minus = try clip(StyleSetting(.minus))
        #expect(try Self.amplitude(Self.vocalHz, minus) < 0.001)
        #expect(abs(try Self.amplitude(Self.musicHz, minus) - 0.45) < 0.02)   // три стема по 0,15
        let acapella = try clip(StyleSetting(.acapella))
        #expect(try Self.amplitude(Self.musicHz, acapella) < 0.001)
        #expect(abs(try Self.amplitude(Self.vocalHz, acapella) - 0.4) < 0.02)
        let half = try clip(StyleSetting(.minus, intensity: 0.5))
        #expect(abs(try Self.amplitude(Self.vocalHz, half) - 0.2) < 0.01)
    }

    /// Нет стемов — превью и рендер просят разделить трек (честная ошибка), а не играют весь трек вместо минуса;
    /// `stemsNeeded` называет, какие треки разделить.
    @Test func stemPresetWithoutStemsAsksForSeparation() throws {
        let store = try LibraryStore(paths: StoragePaths(root: TempFiles.url("stems-lib")))
        let trackID = try TestAudio.addTrack(store, version: "va", title: "Альфа", bpm: 120, seconds: 6, providerID: "a")
        let workspace = MashupWorkspace(store: store, renderer: ClipRenderer(cacheDirectory: TempFiles.url("clips")))
        let project = project(trackID)
        let styles = MashupStyles(lanes: ["L": StyleSetting(.acapella)])
        #expect(styles.stemsNeeded(in: project).map(\.sourceFileVersionID) == ["va"])
        #expect(MashupStyles(project: StyleSetting(.nightcore)).stemsNeeded(in: project).isEmpty)
        #expect(throws: MashupError.stemsNotReady(title: "Альфа")) {
            _ = try workspace.makeLivePlan(MashupTimeline.layout(project), styles: styles)
        }
    }

    /// Стемы клипов под стемовым пресетом стиля закреплены от LRU, как стемы клипов со своим набором.
    @Test func stemStylePinsTheStems() throws {
        let store = try LibraryStore(paths: StoragePaths(root: TempFiles.url("stems-lib")))
        let trackID = try TestAudio.addTrack(store, version: "va", title: "Альфа", bpm: 120, seconds: 6, providerID: "a")
        let project = project(trackID)
        try store.saveMashupProject(project)
        #expect(try MashupStems.pinnedFileVersionIDs(store: store).isEmpty)
        try MashupStyleStore(paths: store.paths).save(MashupStyles(project: StyleSetting(.minus)), projectID: project.id)
        #expect(try MashupStems.pinnedFileVersionIDs(store: store) == ["va"])
    }

    /// Версия «Минус»: из стемов, «Название (минус)»; стемов нет — просьба разделить, трека нет.
    @Test func minusVersionExport() async throws {
        let store = try LibraryStore(paths: StoragePaths(root: TempFiles.url("stems-lib")))
        let trackID = try TestAudio.addTrack(store, version: "va", title: "Альфа", bpm: 120, seconds: 6, providerID: "a")
        let path = try #require(try store.fileVersionPath(id: "va"))
        let duration = try #require(TrackVersionSource.fileDuration(store.paths.url(forRelativePath: path)))
        let source = TrackVersionSource(trackID: trackID, fileVersionID: "va", title: "Альфа", artistName: "Тест",
                                        coverSHA256: nil, durationSeconds: duration, analysis: nil)
        let bare = MashupExporter(workspace: MashupWorkspace(store: store,
                                                             renderer: ClipRenderer(cacheDirectory: TempFiles.url("clips"))))
        let before = try store.allTracks().count
        await #expect(throws: MashupError.stemsNotReady(title: "Альфа")) {
            _ = try await bare.exportVersion(source, setting: StyleSetting(.minus))
        }
        #expect(try store.allTracks().count == before)
        let stems = try Self.stems("va")
        let exporter = MashupExporter(workspace: MashupWorkspace(store: store,
                                                                 renderer: ClipRenderer(cacheDirectory: TempFiles.url("clips")),
                                                                 stemCache: { $0 == "va" ? stems : nil }))
        let export = try await exporter.exportVersion(source, setting: StyleSetting(.minus))
        let track = try #require(try store.allTracks().first { $0.id == export.trackID })
        #expect(track.title == "Альфа (минус)" && track.providerID == "\(trackID)~minus#1")
        #expect(abs(Double(track.durationMs) / 1_000 - 6) < 0.05)
    }
}
