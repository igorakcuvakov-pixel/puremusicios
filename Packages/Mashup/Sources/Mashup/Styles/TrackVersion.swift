import AVFoundation
import Analysis
import Core
import Foundation
import Library

/// Трек библиотеки, из которого делается версия.
public struct TrackVersionSource: Equatable, Sendable {
    public var trackID: String
    public var fileVersionID: String
    public var title: String
    public var artistName: String?
    public var artists: [ArtistCredit]
    public var coverSHA256: String?
    /// Длина файла версии, с (по самому файлу).
    public var durationSeconds: Double
    /// Анализ версии файла (сетка, секции); nil — нет.
    public var analysis: TrackAnalysis?

    public init(trackID: String, fileVersionID: String, title: String, artistName: String?, artists: [ArtistCredit] = [],
                coverSHA256: String?, durationSeconds: Double, analysis: TrackAnalysis?) {
        self.trackID = trackID
        self.fileVersionID = fileVersionID
        self.title = title
        self.artistName = artistName
        self.artists = artists
        self.coverSHA256 = coverSHA256
        self.durationSeconds = durationSeconds
        self.analysis = analysis
    }

    /// Длина файла, с; не читается — nil.
    public static func fileDuration(_ url: URL) -> Double? {
        guard let file = try? AVAudioFile(forReading: url), file.processingFormat.sampleRate > 0 else { return nil }
        return Double(file.length) / file.processingFormat.sampleRate
    }
}

/// «Сделать версию…» (план 24): проект из одного клипа — весь трек, без подгонки темпа — и стиль на весь миксап.
/// Превью и рендер — те же, что у миксапов.
public enum TrackVersion {
    static let clipID = "version-clip"
    static let laneID = "version-lane"

    /// «Название (nightcore)».
    public static func title(_ title: String, preset: StylePreset) -> String {
        let base = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(base.isEmpty ? "Без названия" : base) (\(preset.tag))"
    }

    /// Проект версии: темп — темп трека (нет сетки — 120), клип на всю длину, скорость 1 (растяжения нет).
    public static func project(_ source: TrackVersionSource) -> MashupProject {
        let grid = source.analysis?.grid
        let clip = MashupClip(id: clipID, sourceTrackID: source.trackID, sourceFileVersionID: source.fileVersionID,
                              sourceTitle: source.title, sourceArtist: source.artistName, inSeconds: 0,
                              outSeconds: max(0, source.durationSeconds), atBeat: 0, sourceBPM: grid?.bpm, rate: 1,
                              rateAuto: false)
        return MashupProject(id: "version-\(source.trackID)", title: source.title, bpm: grid?.bpm ?? 120,
                             meter: grid?.meter ?? 4, lanes: [MashupLane(id: laneID, kind: .chain, name: "Трек",
                                                                          clips: [clip])])
    }

    /// Стиль версии: на весь «миксап»; сетка мастера — сильные доли анализа трека (рубка и 8D — по его тактам).
    public static func styles(_ setting: StyleSetting, source: TrackVersionSource) -> MashupStyles {
        MashupStyles(project: setting, grid: grid(source))
    }

    /// Сильные доли анализа → кадры контента версии (клип с начала трека, скорость 1); nil — сетки нет.
    public static func grid(_ source: TrackVersionSource) -> StyleGrid? {
        guard let grid = source.analysis?.grid, grid.downbeats.count >= 2 else { return nil }
        return StyleGrid.track(downbeatSeconds: grid.downbeats, meter: grid.meter)
    }

    /// Можно ли сделать версию этим стилем: стилю нужна сетка, а её нет — нельзя (и честно почему).
    public static func isAvailable(_ preset: StylePreset, source: TrackVersionSource) -> Bool {
        !preset.needsGrid || grid(source) != nil
    }

    /// С какого места слушать превью: начало самой громкой секции (припев), иначе треть трека.
    public static func previewStartSeconds(_ source: TrackVersionSource) -> Double {
        if let sections = source.analysis?.sections, sections.count > 1,
           let loudest = sections.dropFirst().max(by: { $0.energyDB < $1.energyDB }) {
            return loudest.startSeconds
        }
        return source.durationSeconds / 3
    }

    /// Сетка версии после стиля: темп × скорость, первая сильная доля / скорость (сдвинутая к началу на целые такты).
    /// nil — у трека нет сетки.
    public static func knownGrid(_ analysis: TrackAnalysis?, speed: Double) -> (bpm: Double, firstBeat: Double)? {
        guard let grid = analysis?.grid, let first = grid.downbeats.first, grid.bpm > 0 else { return nil }
        let bpm = StyleTiming.scaled(bpm: grid.bpm, speed: speed)
        let bar = 60 / bpm * Double(max(1, grid.meter))
        let t = StyleTiming.scaled(beats: [first], speed: speed)[0]
        return (bpm, t - (t / bar).rounded(.down) * bar)
    }
}

extension MashupExporter {
    /// Версия трека в библиотеку: «Название (nightcore)», исполнитель — исходный, паспорт `mashup`
    /// (`<id трека>~<пресет>#n`), без плейлиста, источник — исходный трек, обложка — источника с меткой стиля.
    public func exportVersion(_ source: TrackVersionSource, setting: StyleSetting,
                              progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> MashupExport {
        try await run { cancel in try self.exportVersionSync(source, setting: setting, cancel: cancel, progress: progress) }
    }

    public func exportVersionSync(_ source: TrackVersionSource, setting: StyleSetting,
                                  cancel: MashupCancelFlag = MashupCancelFlag(),
                                  progress: (Double) -> Void = { _ in }) throws -> MashupExport {
        let store = workspace.store
        guard TrackVersion.isAvailable(setting.preset, source: source) else {
            throw MashupError.styleNeedsGrid(title: source.title, style: setting.preset.title)
        }
        let project = MashupTimeline.layout(TrackVersion.project(source))
        let params = setting.params
        let base = "\(source.trackID)~\(setting.preset.rawValue)"
        var n = 1
        while (try? store.trackID(provider: .mashup, providerID: "\(base)#\(n)")) != nil { n += 1 }
        let grid = TrackVersion.knownGrid(source.analysis, speed: params.speed)
        let sections = (source.analysis?.sections ?? []).map { $0.startSeconds / params.speed }
        let target = Target(title: TrackVersion.title(source.title, preset: setting.preset), artistName: source.artistName,
                            artists: source.artists, providerID: "\(base)#\(n)", playlist: .none, projectID: nil,
                            gridBPM: grid?.bpm, gridFirstBeat: grid?.firstBeat ?? 0, sectionStarts: sections,
                            cover: { try StyleCover.make(sourceSHA256: source.coverSHA256, preset: setting.preset, store: store) },
                            sources: [MashupSourceRecord(sourceTrackID: source.trackID, sourceTitle: source.title,
                                                         sourceArtist: source.artistName, role: "mix", fromSeconds: 0,
                                                         toSeconds: source.durationSeconds)])
        return try exportSync(project, styles: TrackVersion.styles(setting, source: source), target: target,
                              cancel: cancel, progress: progress)
    }
}
