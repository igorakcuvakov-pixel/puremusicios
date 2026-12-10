import AVFoundation
import Analysis
import AnalysisStore
import Core
import Foundation
import Library
import Recognizer
import Testing
@testable import Mashup

/// Анализ с ровной сеткой для тестов.
enum TrackAnalysisFixture {
    static func grid(bpm: Double, firstBeat: Double, seconds: Double, meter: Int = 4) -> TrackAnalysis {
        var beats: [Double] = []
        var t = firstBeat
        while t < seconds {
            beats.append(t)
            t += 60 / bpm
        }
        return TrackAnalysis(durationSeconds: seconds, tempo: .init(bpm: bpm, confidence: 1), meter: meter,
                             downbeatPhase: 0, downbeatConfidence: 1, key: nil, beats: beats)
    }
}

/// Фильтры стиля, офлайн-рендер каждого пресета, превью = файл при старте с середины, клип со стилем,
/// рендер миксапа и версии трека в библиотеку.
@Suite(.serialized, .cleansTemp)
struct StyleRenderTests {
    static let ceiling = Float(pow(10, MashupConstants.limiterCeilingDB / 20))

    /// Громкий тестовый сигнал: аккорд синусов + бас + щелчки, пик ≈ 0,99 — лимитеру есть работа.
    static func loud(seconds: Double) throws -> (url: URL, frames: Int) {
        let format = ClipRenderer.format
        let n = Int(seconds * 48_000)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n))!
        buffer.frameLength = AVAudioFrameCount(n)
        for c in 0..<2 {
            let data = buffer.floatChannelData![c]
            for i in 0..<n {
                let t = Double(i) / 48_000
                var x = 0.3 * sin(2 * .pi * 220 * t) + 0.25 * sin(2 * .pi * 554 * t + Double(c))
                    + 0.3 * sin(2 * .pi * 60 * t) + 0.12 * sin(2 * .pi * 7_000 * t)
                if i % 12_000 < 240 { x += 0.5 * sin(2 * .pi * 2_000 * t) }
                data[i] = Float(max(-0.99, min(0.99, x)))
            }
        }
        let url = TempFiles.url("loud", suffix: ".caf")
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32,
                                   interleaved: false)
        try file.write(from: buffer)
        file.close()
        return (url, n)
    }

    static func read(_ url: URL) throws -> (left: [Float], right: [Float]) {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: buffer)
        let n = Int(buffer.frameLength)
        return (Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: n)),
                Array(UnsafeBufferPointer(start: buffer.floatChannelData![1], count: n)))
    }

    // MARK: - Фильтры

    /// ФНЧ Баттерворта: −3 дБ на частоте среза, ровно внизу, 12 дБ/окт выше. Полки: +N дБ далеко за полкой, 0 — с другой стороны.
    @Test func biquadResponses() {
        let lp = Biquad(.lowPass(q: 0.7071), hz: 4_500)
        #expect(abs(lp.magnitudeDB(at: 4_500) + 3.01) < 0.1)
        #expect(abs(lp.magnitudeDB(at: 200)) < 0.05)
        #expect(lp.magnitudeDB(at: 9_000) < -10 && lp.magnitudeDB(at: 18_000) < -22)
        let shelf = Biquad(.highShelf(db: 2.5), hz: 4_800)
        #expect(abs(shelf.magnitudeDB(at: 20_000) - 2.5) < 0.3 && abs(shelf.magnitudeDB(at: 100)) < 0.05)
        #expect(abs(shelf.magnitudeDB(at: 4_800) - 1.25) < 0.1)   // половина подъёма на частоте полки
        let low = Biquad(.lowShelf(db: 9), hz: 80)
        #expect(abs(low.magnitudeDB(at: 20) - 9) < 0.5 && abs(low.magnitudeDB(at: 2_000)) < 0.1)
    }

    /// Swift-звенья стоят до varispeed: частота делится на скорость (Slowed 9 кГц при 0,85 → 10,59 кГц в контенте).
    @Test func processorCompensatesForVarispeed() {
        let processor = StyleProcessor(params: StyleSetting(.slowedReverb).params)
        #expect(abs(processor.contentHz(9_000) - 9_000 / 0.85) < 1e-6)
        let clip = StyleProcessor(params: StyleSetting(.slowedReverb).params.forClip)
        #expect(clip.contentHz(9_000) == 9_000)
        // синус 10 кГц после звена в контенте глушится не меньше, чем отклик ФНЧ на 10/0,85 … т.е. на месте
        let n = 48_000
        var l = (0..<n).map { Float(sin(2 * .pi * 15_000 * Double($0) / 48_000)) }
        var r = l
        l.withUnsafeMutableBufferPointer { lp in
            r.withUnsafeMutableBufferPointer { rp in processor.process(lp.baseAddress!, rp.baseAddress!, count: n, at: 0) }
        }
        let tail = l[24_000...].map { abs($0) }.max() ?? 1
        #expect(tail < 0.5)   // 15 кГц в контенте — выше среза 10,59 кГц
    }

    // MARK: - Офлайн-рендер каждого пресета

    /// Короткий синтетический сигнал каждым пресетом тем же путём, что рендер в файл: длина = контент / скорость
    /// + хвост, ни одного NaN, пик ≤ −1 dBFS.
    @Test(arguments: StylePreset.allCases)
    func everyPresetRendersCleanly(_ preset: StylePreset) throws {
        let (url, frames) = try Self.loud(seconds: 2)
        for intensity in [0.0, 0.5, 1.0] {
            let params = StyleSetting(preset, intensity: intensity).params
            let source = try FileContentSource(url: url, processor: params.hasProcessor ? StyleProcessor(params: params) : nil)
            let out = TempFiles.url("styled", suffix: ".caf")
            let written = try StyleRenderer.render(source: source, contentFrames: frames, params: params, limited: true,
                                                   to: out)
            let (left, right) = try Self.read(out)
            let expected = StyleTiming.outputFrames(contentFrames: frames, params: params)
            #expect(written == expected && left.count == expected, "\(preset) \(intensity)")
            #expect(left.allSatisfy(\.isFinite) && right.allSatisfy(\.isFinite), "\(preset) \(intensity)")
            let peak = max(left.map { abs($0) }.max() ?? 0, right.map { abs($0) }.max() ?? 0)
            #expect(peak <= Self.ceiling + 1e-6, "\(preset) \(intensity): \(peak)")
            #expect(peak > 0.1, "\(preset) \(intensity): тишина")
        }
    }

    /// Varispeed в рендере: щелчок на 1 с контента при ×1,25 — на 0,8 с выхода (±2 мс).
    @Test func varispeedMovesOnsetsByTheSpeed() throws {
        let src = try TestAudio.writeClicks(to: TempFiles.url("clicks", suffix: ".caf"), seconds: 3, clicks: [1, 2])
        let params = StyleSetting(.nightcore).params
        let source = try FileContentSource(url: src, processor: nil)
        let out = TempFiles.url("nc", suffix: ".caf")
        try StyleRenderer.render(source: source, contentFrames: source.frames, params: params, limited: true, to: out)
        let onsets = TestAudio.onsets(try Self.read(out).left, rate: 48_000, threshold: 0.1)
        #expect(onsets.count == 2)
        for (found, expected) in zip(onsets, [0.8, 1.6]) { #expect(abs(found - expected) < 0.002, "\(onsets)") }
    }

    // MARK: - Превью = файл

    /// Старт с середины со стилем: прогрев звеньев даёт тот же звук, что игра с начала (фильтры с памятью, линии
    /// задержки wow и хоруса, тень головы 8D, удержание бит-краша по кадру).
    @Test(arguments: [StylePreset.slowedReverb, .lofi, .vaporwave, .eightD, .bassBoosted, .anotherRoom, .choppedScrewed])
    func startingMidwayWithStyleMatchesPlayingFromTheStart(_ preset: StylePreset) throws {
        let (url, frames) = try Self.loud(seconds: 3)
        var project = MashupProject(title: "T", bpm: 120)
        project.lanes = [MashupLane(id: "L", kind: .layer, name: "1", clips: [
            MashupClip(id: "a", sourceTrackID: "a", sourceFileVersionID: "a", sourceTitle: "a", sourceArtist: nil,
                       inSeconds: 0, outSeconds: 3, atBeat: 0, sourceBPM: 120),
        ])]
        let plan = MixPlan.make(MashupTimeline.layout(project), clips: ["a": (url, frames)], live: true).lane("L")
        // рубка: «Сила» 1 — рублен такт 1 (кадры 96 000…192 000), старт внутри него, на задержке в долю
        let params = StyleSetting(preset, intensity: preset == .choppedScrewed ? 1 : 0.8).params
        func run(from start: Int) throws -> [Float] {
            let session = MixSession(plan: plan, startFrame: start, limited: false,
                                     processor: StyleProcessor(params: params, grid: plan.styleGrid))
            let buffer = AVAudioPCMBuffer(pcmFormat: ClipRenderer.format, frameCapacity: 4_096)!
            var out: [Float] = []
            while try session.render(into: buffer) > 0 {
                out += UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))
            }
            return out
        }
        let whole = try run(from: 0)
        let start = preset == .choppedScrewed ? 125_000 : 60_000
        let part = try run(from: start)
        #expect(part.count == frames - start)
        var maxDiff: Float = 0
        for i in 0..<part.count { maxDiff = max(maxDiff, abs(part[i] - whole[start + i])) }
        #expect(maxDiff < 1e-3, "\(preset): \(maxDiff)")
    }

    /// Стиль мастера на ходу: следующий кусок дорожки — уже со звеньями, позиция та же.
    @Test func masterStyleUpdatesTheNextBuffer() throws {
        let (url, frames) = try Self.loud(seconds: 2)
        var project = MashupProject(title: "T", bpm: 120)
        project.lanes = [MashupLane(id: "L", kind: .layer, name: "1", clips: [
            MashupClip(id: "a", sourceTrackID: "a", sourceFileVersionID: "a", sourceTitle: "a", sourceArtist: nil,
                       inSeconds: 0, outSeconds: 2, atBeat: 0, sourceBPM: 120),
        ])]
        let plan = MixPlan.make(MashupTimeline.layout(project), clips: ["a": (url, frames)], live: true).lane("L")
        let plain = MixSession(plan: plan, limited: false)
        let styled = MixSession(plan: plan, limited: false)
        let buffer = AVAudioPCMBuffer(pcmFormat: ClipRenderer.format, frameCapacity: 4_096)!
        _ = try plain.render(into: buffer)
        _ = try styled.render(into: buffer)
        styled.updateStyle(StyleSetting(.slowedReverb, intensity: 1).params)
        #expect(styled.position == 4_096 && styled.processor != nil)
        _ = try plain.render(into: buffer)
        let a = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: 4_096))
        _ = try styled.render(into: buffer)
        let b = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: 4_096))
        #expect(zip(a, b).contains { abs($0 - $1) > 0.01 })
        styled.updateStyle(nil)
        #expect(styled.processor == nil)
    }

    /// Граф превью: стиль мастера включает varispeed и реверб, без стиля — оба в обходе.
    @Test func liveGraphRackFollowsTheMasterStyle() {
        let graph = LiveMixGraph()
        #expect(graph.rack.varispeed.bypass && graph.rack.reverb.bypass)
        graph.rack.apply(StyleSetting(.slowedReverb).params)
        #expect(!graph.rack.varispeed.bypass && abs(graph.rack.varispeed.rate - 0.85) < 1e-6)
        #expect(!graph.rack.reverb.bypass && graph.rack.reverb.wetDryMix == 35)
        graph.rack.apply(StyleSetting(.spedUp).params)
        #expect(!graph.rack.varispeed.bypass && graph.rack.reverb.bypass)
        graph.rack.apply(nil)
        #expect(graph.rack.varispeed.bypass && graph.rack.reverb.bypass)
    }

    // MARK: - Клип со стилем

    /// Nightcore на клипе: длина та же (темп держит проект), тон 1 кГц → ≈ 1,25 кГц.
    @Test func clipStyleShiftsPitchAndKeepsLength() throws {
        let format = ClipRenderer.format
        let n = 96_000
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n))!
        buffer.frameLength = AVAudioFrameCount(n)
        for c in 0..<2 { for i in 0..<n { buffer.floatChannelData![c][i] = Float(0.4 * sin(2 * .pi * 1_000 * Double(i) / 48_000)) } }
        let src = TempFiles.url("tone", suffix: ".caf")
        let file = try AVAudioFile(forWriting: src, settings: format.settings, commonFormat: .pcmFormatFloat32,
                                   interleaved: false)
        try file.write(from: buffer)
        file.close()
        let renderer = ClipRenderer(cacheDirectory: TempFiles.url("clips"))
        let key = ClipAudioKey(fileVersionID: "v", stems: nil, inSeconds: 0, outSeconds: 2, rate: 1, pitchSemitones: 0,
                               style: StyleSetting(.nightcore))
        let out = try Self.read(try renderer.render(key, sources: [src], title: "T")).left
        #expect(out.count == n)
        // частота по переходам через ноль в середине
        let middle = Array(out[24_000..<72_000])
        var crossings = 0
        for i in 1..<middle.count where (middle[i - 1] < 0) != (middle[i] < 0) { crossings += 1 }
        let hz = Double(crossings) / 2 / 1.0
        #expect(abs(hz - 1_250) < 25, "\(hz)")
    }

    // MARK: - В библиотеку

    func makeStore() throws -> LibraryStore {
        try LibraryStore(paths: StoragePaths(root: TempFiles.url("style-lib")))
    }

    /// Миксап со стилем мастера: длина = контент / скорость (+ хвост), сетка рендера × скорость.
    @Test func mashupExportWithMasterStyle() async throws {
        let store = try makeStore()
        let a = try TestAudio.addTrack(store, version: "va", title: "Альфа", bpm: 120, seconds: 12, providerID: "a")
        var project = MashupProject(title: "Быстрый", bpm: 120)
        project.lanes = [MashupLane(kind: .chain, name: "Цепочка", clips: [
            MashupClip(sourceTrackID: a, sourceFileVersionID: "va", sourceTitle: "Альфа", sourceArtist: "Тест",
                       inSeconds: 2.25, outSeconds: 10.25, atBeat: 0, sourceBPM: 120),
        ])]
        try store.saveMashupProject(project)
        let exporter = MashupExporter(workspace: MashupWorkspace(store: store,
                                                                 renderer: ClipRenderer(cacheDirectory: TempFiles.url("clips"))))
        let export = try await exporter.export(project, styles: MashupStyles(project: StyleSetting(.nightcore)),
                                               playlistID: nil)
        let track = try #require(try store.allTracks().first { $0.id == export.trackID })
        #expect(abs(Double(track.durationMs) / 1_000 - 8 / 1.25) < 0.05)   // 8 с → 6,4 с
        let version = try #require(try store.currentFileVersion(trackID: export.trackID))
        let analysis = try #require(try store.trackAnalysis(fileVersionID: version.id))
        #expect(analysis.tempo?.bpm == 150)
        #expect(analysis.grid?.downbeats.prefix(2) == [0, 1.6])

        let slowed = try await exporter.export(project, styles: MashupStyles(project: StyleSetting(.slowedReverb)),
                                               playlistID: export.playlistID)
        let slow = try #require(try store.allTracks().first { $0.id == slowed.trackID })
        #expect(abs(Double(slow.durationMs) / 1_000 - (8 / 0.85 + 3)) < 0.05)
        #expect(slowed.playlistID == export.playlistID)
    }

    /// Версия трека: «Название (nightcore)», исполнитель исходный, паспорт mashup, без плейлиста, источник — трек,
    /// обложка — источника с меткой; длина 12 / 1,25 с.
    @Test func trackVersionExport() async throws {
        let store = try makeStore()
        let cover = try CoverStore(paths: store.paths).ingest(CoverTests.png(CoverTests.solid(CoverTests.blue)),
                                                              source: .file)
        let url = FileNaming.temporaryURL(base: store.paths.musicDir.appending(path: "vs"), ext: "caf")
        try TestAudio.writeClicks(to: url, seconds: 12, clicks: TestAudio.clickTrack(bpm: 120, seconds: 12), tone: 220)
        let packed = PackedVersion(id: "vs", temporaryURL: url, codec: .pcm, kbps: 3_072, mode: .passthrough,
                                   step: .transparent, sizeBytes: 1, loudnessLUFS: nil, peakDB: 0, gainDB: 0)
        let trackID = try store.commitVersion(packed, newTrack: NewTrack(
            title: "Песня", artistName: "Певица", albumTitle: "Альбом", durationMs: 12_000,
            passport: Passport(provider: .fileImport, providerID: "s",
                               source: SourceInfo(codec: .pcm, container: .caf, kbps: 3_072, lossless: true,
                                                  sampleRate: 48_000), fetchedAt: .now),
            cover: cover))
        let path = try #require(try store.fileVersionPath(id: "vs"))
        let duration = try #require(TrackVersionSource.fileDuration(store.paths.url(forRelativePath: path)))
        let source = TrackVersionSource(trackID: trackID, fileVersionID: "vs", title: "Песня", artistName: "Певица",
                                        coverSHA256: cover.sha256, durationSeconds: duration,
                                        analysis: TrackAnalysisFixture.grid(bpm: 120, firstBeat: 0.25, seconds: 12))
        let exporter = MashupExporter(workspace: MashupWorkspace(store: store,
                                                                 renderer: ClipRenderer(cacheDirectory: TempFiles.url("clips"))))
        let first = try await exporter.exportVersion(source, setting: StyleSetting(.nightcore))
        let track = try #require(try store.allTracks().first { $0.id == first.trackID })
        #expect(track.title == "Песня (nightcore)" && track.artistName == "Певица")
        #expect(track.provider == .mashup && track.providerID == "\(trackID)~nightcore#1")
        #expect(abs(Double(track.durationMs) / 1_000 - 12 / 1.25) < 0.05)
        #expect(first.playlistID.isEmpty)
        #expect(try store.shelf().playlists.isEmpty)
        #expect(try store.mashupSources(trackID: first.trackID).map(\.sourceTitle) == ["Песня"])
        let sha = try #require(track.coverSHA256)
        #expect(sha != cover.sha256)
        let image = try #require(CGImageSourceCreateWithURL(store.paths.coverURL(sha256: sha) as CFURL, nil)
            .flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
        // центр — синий источника с лёгким тоном, угол метки — тёмная плашка
        let center = CoverTests.pixel(image, image.width / 2, image.height / 2)
        #expect(center.b > 150 && center.r < 120)
        let badge = CoverTests.pixel(image, image.width * 8 / 100, image.height * 92 / 100)
        #expect(badge.b < center.b - 40)
        let version = try #require(try store.currentFileVersion(trackID: first.trackID))
        let analysis = try #require(try store.trackAnalysis(fileVersionID: version.id))
        #expect(analysis.tempo?.bpm == 150)
        #expect(abs((analysis.grid?.downbeats.first ?? -1) - 0.2) < 1e-9)
        // вторая версия тем же стилем — свой номер; без обложки у источника — без обложки
        var bare = source
        bare.coverSHA256 = nil
        let second = try await exporter.exportVersion(bare, setting: StyleSetting(.nightcore))
        let again = try #require(try store.allTracks().first { $0.id == second.trackID })
        #expect(again.providerID == "\(trackID)~nightcore#2" && again.coverSHA256 == nil)
        // Chopped & Screwed по сетке анализа: 12 с / 0,75 = 16 с; без анализа — честный отказ, трека нет
        let chopped = try await exporter.exportVersion(source, setting: StyleSetting(.choppedScrewed))
        let screwed = try #require(try store.allTracks().first { $0.id == chopped.trackID })
        #expect(screwed.title == "Песня (chopped & screwed)" && abs(Double(screwed.durationMs) / 1_000 - 16) < 0.05)
        var unknown = source
        unknown.analysis = nil
        let count = try store.allTracks().count
        await #expect(throws: MashupError.styleNeedsGrid(title: "Песня", style: "Chopped & Screwed")) {
            _ = try await exporter.exportVersion(unknown, setting: StyleSetting(.choppedScrewed))
        }
        #expect(try store.allTracks().count == count)
    }

    /// Рубка на клипе: сетка — из анализа источника (с начала обрезки, со скоростью клипа); анализа нет — честная
    /// ошибка, а не клип без рубки. Правка гейна того же клипа переиспользует подготовленное.
    @Test func clipChopUsesTheSourceGrid() throws {
        let store = try makeStore()
        let a = try TestAudio.addTrack(store, version: "va", title: "Альфа", bpm: 120, seconds: 12, providerID: "a")
        var project = MashupProject(title: "Рубка", bpm: 120)
        project.lanes = [MashupLane(id: "L", kind: .chain, name: "Цепочка", clips: [
            MashupClip(id: "c", sourceTrackID: a, sourceFileVersionID: "va", sourceTitle: "Альфа", sourceArtist: "Тест",
                       inSeconds: 2.25, outSeconds: 10.25, atBeat: 0, sourceBPM: 120),
        ])]
        let laid = MashupTimeline.layout(project)
        let styles = MashupStyles(clips: ["c": StyleSetting(.choppedScrewed, intensity: 1)])
        let workspace = MashupWorkspace(store: store, renderer: ClipRenderer(cacheDirectory: TempFiles.url("clips")))
        #expect(throws: MashupError.styleNeedsGrid(title: "Альфа", style: "Chopped & Screwed")) {
            _ = try workspace.makeLivePlan(laid, styles: styles)
        }
        try store.save(TrackAnalysisFixture.grid(bpm: 120, firstBeat: 0.25, seconds: 12), fileVersionID: "va", trackID: a)
        let live = try workspace.makeLivePlan(laid, styles: styles)
        let key = try #require(live.clips["c"]?.key)
        // сильные доли 0,25; 2,25; 4,25 с → кадры клипа от 2,25 с: −96 000, 0, 96 000
        #expect(Array(key.grid?.downbeats.prefix(3) ?? []) == [-96_000, 0, 96_000])
        #expect(live.plan.items.count == 1 && live.plan.items[0].frames == 8 * 48_000)
        var louder = laid
        louder.lanes[0].clips[0].gainDB = -3
        #expect(live.reusing(louder, styles: styles) != nil)
    }
}
