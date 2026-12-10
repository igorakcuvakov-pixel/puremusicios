import Core
import Foundation
import Library
import Testing
@testable import Mashup

/// Пресеты стилей (план 24): числа при «Силе» 0 / 0,5 / 1, длина и сетка после varispeed, файл стилей проекта.
@Suite(.cleansTemp)
struct StylePresetTests {
    func params(_ preset: StylePreset, _ intensity: Double) -> StyleParams {
        StyleSetting(preset, intensity: intensity).params
    }

    func near(_ a: Double, _ b: Double, _ tolerance: Double = 1e-9) -> Bool { abs(a - b) <= tolerance }

    @Test func nightcoreMapping() {
        let (lo, mid, hi) = (params(.nightcore, 0), params(.nightcore, 0.5), params(.nightcore, 1))
        #expect(near(lo.speed, 1.15) && near(mid.speed, 1.25) && near(hi.speed, 1.35))
        #expect(near(lo.highShelfDB, 1) && near(mid.highShelfDB, 2.5) && near(hi.highShelfDB, 4))
        #expect(mid.highShelfHz == 6_000 && mid.reverb == nil && mid.lowPassHz == nil)
        #expect(near(mid.pitchCents, 386.3137, 1e-3))   // 12 · log2(1,25) = 3,86 полутона
        #expect(near(params(.nightcore, 0.25).speed, 1.20))
    }

    @Test func spedUpAndDaycoreAreSpeedOnly() {
        #expect([0.0, 0.5, 1].map { params(.spedUp, $0).speed }.enumerated().allSatisfy { near($0.element, [1.08, 1.15, 1.25][$0.offset]) })
        #expect([0.0, 0.5, 1].map { params(.daycore, $0).speed }.enumerated().allSatisfy { near($0.element, [0.88, 0.80, 0.72][$0.offset]) })
        for p in [params(.spedUp, 0.5), params(.daycore, 0.5)] {
            #expect(!p.hasProcessor && p.reverb == nil && p.tailSeconds == 0)
        }
    }

    @Test func slowedReverbMapping() throws {
        let (lo, mid, hi) = (params(.slowedReverb, 0), params(.slowedReverb, 0.5), params(.slowedReverb, 1))
        #expect(near(lo.speed, 0.92) && near(mid.speed, 0.85) && near(hi.speed, 0.78))
        #expect(lo.lowPassHz == 12_000 && mid.lowPassHz == 9_000 && hi.lowPassHz == 6_500)
        let reverb = try #require(mid.reverb)
        #expect(reverb.room == .largeHall && reverb.wetPercent == 35 && reverb.tailSeconds == 3)
        #expect(lo.reverb?.wetPercent == 20 && hi.reverb?.wetPercent == 50)
    }

    @Test func superSlowedMapping() throws {
        let (lo, mid, hi) = (params(.superSlowed, 0), params(.superSlowed, 0.5), params(.superSlowed, 1))
        #expect(near(lo.speed, 0.78) && near(mid.speed, 0.70) && near(hi.speed, 0.62))
        let reverb = try #require(mid.reverb)
        #expect(reverb.room == .cathedral && reverb.wetPercent == 45 && reverb.tailSeconds == 5)
        #expect(lo.reverb?.wetPercent == 30 && hi.reverb?.wetPercent == 60)
    }

    @Test func lofiMapping() throws {
        let (lo, mid, hi) = (params(.lofi, 0), params(.lofi, 0.5), params(.lofi, 1))
        #expect(lo.speed == 1 && mid.speed == 1 && hi.speed == 1 && mid.reverb == nil)
        #expect(lo.lowPassHz == 6_000 && mid.lowPassHz == 4_500 && hi.lowPassHz == 3_000 && mid.lowPassStages == 1)
        #expect([lo, mid, hi].map { $0.crush?.bits } == [14, 12, 9])
        #expect([lo, mid, hi].map { $0.crush?.hold } == [1, 2, 3])
        let wow = try #require(mid.wow)
        #expect(near(wow.depthMs, 1.2) && wow.rateHz == 0.6 && near(wow.flutterMs, 0.06) && wow.flutterHz == 5.5)
        #expect(near(lo.wow!.depthMs, 0.5) && near(hi.wow!.depthMs, 2.2))
        #expect(near(lo.wow!.flutterMs, 0.03) && near(hi.wow!.flutterMs, 0.1))
        #expect([lo, mid, hi].map { $0.crackle?.levelDB } == [-46, -38, -31])
        #expect([lo, mid, hi].map { $0.crackle?.clicksPerSecond } == [3, 6, 10])
        #expect(mid.hasProcessor && mid.hasBed && !mid.hasRack)
    }

    @Test func vaporwaveMapping() throws {
        let (lo, mid, hi) = (params(.vaporwave, 0), params(.vaporwave, 0.5), params(.vaporwave, 1))
        #expect(near(lo.speed, 0.86) && near(mid.speed, 0.80) && near(hi.speed, 0.74))
        #expect(lo.lowPassHz == 8_000 && mid.lowPassHz == 6_000 && hi.lowPassHz == 4_500)
        #expect(near(lo.chorus!.mix, 0.12) && near(mid.chorus!.mix, 0.22) && near(hi.chorus!.mix, 0.35))
        #expect(near(lo.wow!.depthMs, 0.4) && near(mid.wow!.depthMs, 0.9) && near(hi.wow!.depthMs, 1.6))
        let reverb = try #require(mid.reverb)
        #expect(reverb.room == .plate && reverb.wetPercent == 30 && reverb.tailSeconds == 3)
        #expect(lo.reverb?.wetPercent == 20 && hi.reverb?.wetPercent == 45)
        #expect(mid.crackle == nil && mid.crush == nil)
    }

    @Test func eightDMapping() throws {
        let (lo, mid, hi) = (params(.eightD, 0), params(.eightD, 0.5), params(.eightD, 1))
        #expect(mid.speed == 1)
        #expect([lo, mid, hi].map { $0.pan8D?.width } == [0.55, 0.8, 0.95])
        #expect([lo, mid, hi].map { $0.pan8D?.shadowHz } == [6_000, 4_000, 2_500])
        // скорость вращения от «Силы» не зависит: оборот 10 с (0,1 Гц)
        #expect([lo, mid, hi].allSatisfy { $0.pan8D?.periodSeconds == 10 && $0.pan8D?.maxITDms == 0.66 })
        let reverb = try #require(mid.reverb)
        #expect(reverb.room == .smallRoom && reverb.wetPercent == 12)
        #expect(lo.reverb?.wetPercent == 8 && hi.reverb?.wetPercent == 18)
    }

    @Test func bassBoostedMapping() {
        let (lo, mid, hi) = (params(.bassBoosted, 0), params(.bassBoosted, 0.5), params(.bassBoosted, 1))
        #expect(mid.speed == 1 && mid.lowShelfHz == 80 && mid.reverb == nil)
        #expect([lo, mid, hi].map(\.lowShelfDB) == [5, 9, 12])
        #expect([lo, mid, hi].map(\.saturationDrive) == [1.5, 2.5, 4])
    }

    @Test func anotherRoomMapping() throws {
        let (lo, mid, hi) = (params(.anotherRoom, 0), params(.anotherRoom, 0.5), params(.anotherRoom, 1))
        #expect([lo, mid, hi].map(\.lowPassHz) == [1_200, 800, 500])
        #expect(mid.lowPassStages == 2 && mid.speed == 1)   // 24 дБ/окт
        let reverb = try #require(mid.reverb)
        #expect(reverb.room == .smallRoom && reverb.wetPercent == 25 && reverb.tailSeconds == 1.5)
        #expect(lo.reverb?.wetPercent == 15 && hi.reverb?.wetPercent == 35)
    }

    @Test func choppedScrewedMapping() {
        let (lo, mid, hi) = (params(.choppedScrewed, 0), params(.choppedScrewed, 0.5), params(.choppedScrewed, 1))
        #expect(near(lo.speed, 0.82) && near(mid.speed, 0.75) && near(hi.speed, 0.68))
        #expect([lo, mid, hi].map { $0.chop?.everyBars } == [8, 4, 2])
        #expect([lo, mid, hi].map { $0.chop?.stutter } == [false, false, true])
        // заикание — с «Силы» 0,75
        #expect(params(.choppedScrewed, 0.75).chop?.stutter == true && params(.choppedScrewed, 0.7).chop?.stutter == false)
        #expect(mid.reverb == nil && mid.hasProcessor)
        #expect(StylePreset.allCases.filter(\.needsGrid) == [.choppedScrewed])
    }

    /// Клип с рубкой: сетка источника входит в ключ кэша (правка сильной доли — другой клип); у стиля без сетки её нет.
    @Test func clipKeyCarriesTheChopGrid() {
        let clip = MashupClip(id: "c", sourceTrackID: "t", sourceFileVersionID: "v", sourceTitle: "T", sourceArtist: nil,
                              inSeconds: 0, outSeconds: 8, atBeat: 0, sourceBPM: 120)
        let grid = StyleGrid(downbeats: [0, 96_000, 192_000], meter: 4)
        let shifted = StyleGrid(downbeats: [24_000, 120_000, 216_000], meter: 4)
        let chop = StyleSetting(.choppedScrewed)
        let a = ClipAudioKey(clip: clip, style: chop, grid: grid)
        #expect(a.grid == grid)
        #expect(a.cacheFileName != ClipAudioKey(clip: clip, style: chop, grid: shifted).cacheFileName)
        #expect(a.cacheFileName != ClipAudioKey(clip: clip, style: chop).cacheFileName)
        let nightcore = ClipAudioKey(clip: clip, style: StyleSetting(.nightcore), grid: grid)
        #expect(nightcore.grid == nil && nightcore == ClipAudioKey(clip: clip, style: StyleSetting(.nightcore)))
    }

    /// Сетка мастера (версия трека) в файл стилей не пишется.
    @Test func masterGridIsNotPersisted() throws {
        let store = MashupStyleStore(paths: StoragePathsFixture.make())
        let grid = StyleGrid(downbeats: [0, 96_000], meter: 4)
        let styles = MashupStyles(project: StyleSetting(.choppedScrewed), grid: grid)
        try store.save(styles, projectID: "p")
        #expect(store.styles(projectID: "p") == MashupStyles(project: StyleSetting(.choppedScrewed)))
        #expect(MashupStyles(grid: grid).isEmpty)
    }

    /// Сетка версии — сильные доли анализа в кадрах контента; без анализа рубка версии недоступна.
    @Test func versionGridComesFromTheAnalysis() throws {
        var source = TrackVersionSource(trackID: "t", fileVersionID: "v", title: "Песня", artistName: nil, coverSHA256: nil,
                                        durationSeconds: 20,
                                        analysis: TrackAnalysisFixture.grid(bpm: 120, firstBeat: 0.5, seconds: 20))
        let grid = try #require(TrackVersion.styles(StyleSetting(.choppedScrewed), source: source).grid)
        #expect(Array(grid.downbeats.prefix(3)) == [24_000, 120_000, 216_000] && grid.meter == 4)
        #expect(TrackVersion.isAvailable(.choppedScrewed, source: source))
        source.analysis = nil
        #expect(!TrackVersion.isAvailable(.choppedScrewed, source: source))
        #expect(TrackVersion.isAvailable(.nightcore, source: source))
        #expect(TrackVersion.styles(StyleSetting(.nightcore), source: source).grid == nil)
    }

    /// У каждого пресета есть название, подпись и метка; id в файле не меняются.
    @Test func everyPresetIsNamed() {
        for preset in StylePreset.allCases {
            #expect(!preset.title.isEmpty && !preset.subtitle.isEmpty && !preset.tag.isEmpty)
        }
        #expect(StylePreset.allCases.map(\.rawValue) == ["nightcore", "sped_up", "slowed_reverb", "daycore", "super_slowed",
                                                         "lofi", "vaporwave", "8d", "bass_boosted", "another_room",
                                                         "chopped_screwed", "minus", "acapella"])
    }

    @Test func intensityIsClampedAndDefaultIsTheMiddle() {
        #expect(StyleSetting(.nightcore).intensity == 0.5)
        #expect(StyleSetting(.nightcore, intensity: 3).intensity == 1)
        #expect(StyleSetting(.nightcore, intensity: -1).intensity == 0)
        #expect(StyleSetting(.nightcore, intensity: 0.5).code == "nightcore@500")
    }

    /// 240 с при ×1,25 → 192 с; доли × 0,8; 120 BPM → 150. Хвост реверба добавляется к длине выхода.
    @Test func speedScalesDurationAndGrid() {
        let nightcore = params(.nightcore, 0.5)
        #expect(StyleTiming.outputSeconds(contentSeconds: 240, speed: nightcore.speed) == 192)
        #expect(StyleTiming.outputFrames(contentFrames: 240 * 48_000, params: nightcore) == 192 * 48_000)
        #expect(StyleTiming.scaled(bpm: 120, speed: 1.25) == 150)
        #expect(StyleTiming.scaled(beats: [0, 0.5, 1, 1.5], speed: 1.25) == [0, 0.4, 0.8, 1.2])
        let slowed = params(.slowedReverb, 0.5)
        #expect(StyleTiming.outputFrames(contentFrames: 85 * 48_000, params: slowed) == 100 * 48_000 + 3 * 48_000)
        let daycore = params(.daycore, 0.5)
        #expect(StyleTiming.outputFrames(contentFrames: 240 * 48_000, params: daycore) == 300 * 48_000)
    }

    /// Сетка версии: 120 BPM, первая сильная доля 0,5 с, ×1,25 → 150 BPM, первая доля 0,4 с.
    @Test func versionGridScales() throws {
        let analysis = TrackAnalysisFixture.grid(bpm: 120, firstBeat: 0.5, seconds: 20)
        let grid = try #require(TrackVersion.knownGrid(analysis, speed: 1.25))
        #expect(near(grid.bpm, 150) && near(grid.firstBeat, 0.4, 1e-9))
        // первая сильная доля дальше такта — сдвиг к началу на целые такты (такт 1,6 с при 150 BPM)
        let late = TrackAnalysisFixture.grid(bpm: 120, firstBeat: 4.5, seconds: 20)
        let shifted = try #require(TrackVersion.knownGrid(late, speed: 1.25))
        #expect(near(shifted.firstBeat, 3.6 - 3.2, 1e-9))
        #expect(TrackVersion.knownGrid(nil, speed: 1.25) == nil)
    }

    @Test func clipStyleTurnsSpeedIntoPitch() {
        let clip = MashupClip(id: "c", sourceTrackID: "t", sourceFileVersionID: "v", sourceTitle: "T", sourceArtist: nil,
                              inSeconds: 0, outSeconds: 4, atBeat: 0, sourceBPM: 120)
        let plain = ClipAudioKey(clip: clip)
        let styled = ClipAudioKey(clip: clip, style: StyleSetting(.nightcore))
        #expect(plain.cacheFileName != styled.cacheFileName)
        #expect(plain.outputFrames == styled.outputFrames)   // темп держит проект
        #expect(styled.isStretched && !plain.isStretched)
        #expect(abs(styled.totalCents - 386.3137) < 1e-3)
        #expect(styled.styleParams?.speed == 1 && styled.styleParams?.highShelfDB == 2.5)
        // без стиля имя кэша то же, что до стилей
        #expect(plain.cacheFileName == ClipAudioKey(fileVersionID: "v", stems: nil, inSeconds: 0, outSeconds: 4, rate: 1,
                                                    pitchSemitones: 0).cacheFileName)
    }

    @Test func stylesFileRoundTripsAndPrunes() throws {
        let store = MashupStyleStore(paths: StoragePathsFixture.make())
        var project = MashupProject(title: "T", bpm: 120)
        project.lanes = [MashupLane(id: "L", kind: .chain, name: "Ц", clips: [
            MashupClip(id: "c1", sourceTrackID: "t", sourceFileVersionID: "v", sourceTitle: "T", sourceArtist: nil,
                       inSeconds: 0, outSeconds: 4, atBeat: 0, sourceBPM: 120),
        ])]
        let styles = MashupStyles(project: StyleSetting(.slowedReverb, intensity: 0.7),
                                  lanes: ["L": StyleSetting(.daycore), "gone": StyleSetting(.nightcore)],
                                  clips: ["c1": StyleSetting(.nightcore, intensity: 0.2), "c9": StyleSetting(.spedUp)])
        let pruned = styles.pruned(to: project)
        #expect(pruned.lanes.keys.sorted() == ["L"] && pruned.clips.keys.sorted() == ["c1"])
        #expect(pruned.clipStyle("c1", lane: "L") == StyleSetting(.nightcore, intensity: 0.2))
        #expect(pruned.clipStyle("c2", lane: "L") == StyleSetting(.daycore))
        try store.save(pruned, projectID: project.id)
        #expect(store.styles(projectID: project.id) == pruned)
        let json = try String(contentsOf: store.url(project.id), encoding: .utf8)
        #expect(json.contains("\"preset\":\"slowed_reverb\""))
        try store.save(.none, projectID: project.id)
        #expect(!FileManager.default.fileExists(atPath: store.url(project.id).path(percentEncoded: false)))
        #expect(store.styles(projectID: "nope") == .none)
        // незнакомый пресет (файл из будущего) не роняет чтение: стилей просто нет
        try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        try Data(#"{"project":{"preset":"future","intensity":0.5}}"#.utf8).write(to: store.url("x"))
        #expect(store.styles(projectID: "x") == .none)
    }

    @Test func versionTitleAndProject() {
        #expect(TrackVersion.title("Песня", preset: .nightcore) == "Песня (nightcore)")
        #expect(TrackVersion.title("Песня ", preset: .slowedReverb) == "Песня (slowed + reverb)")
        let source = TrackVersionSource(trackID: "t", fileVersionID: "v", title: "Песня", artistName: "А",
                                        coverSHA256: nil, durationSeconds: 240,
                                        analysis: TrackAnalysisFixture.grid(bpm: 124, firstBeat: 0.3, seconds: 240))
        let project = MashupTimeline.layout(TrackVersion.project(source))
        #expect(project.bpm == 124)
        let clip = project.lanes[0].clips[0]
        #expect(clip.rate == 1 && !clip.rateAuto && clip.inSeconds == 0 && clip.outSeconds == 240)
        #expect(abs(MashupTimeline.lengthSeconds(of: project) - 240) < 1e-9)
    }
}

enum StoragePathsFixture {
    static func make() -> StoragePaths { StoragePaths(root: TempFiles.url("styles-root")) }
}
