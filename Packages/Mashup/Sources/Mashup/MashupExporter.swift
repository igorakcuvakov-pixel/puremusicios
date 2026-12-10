import AVFoundation
import Analysis
import AnalysisStore
import Core
import Foundation
import Library
import Packer

/// Итог «Сохранить в библиотеку».
public struct MashupExport: Equatable, Sendable {
    public var trackID: String
    /// Плейлист «Мои миксапы» (создан, если его не было или его удалили).
    public var playlistID: String
}

/// Рендер миксапа в библиотеку (спека §3.5): тот же план и то же сведение, что у превью, — офлайн в CAF float32
/// 48 кГц (`Caches/Staging`) → `Packer` (pcm, lossless → Opus на ступени качества) с анализом на том же проходе
/// (сетка — из проекта) → коллаж-обложка из обложек источников (`MashupCover`) → `commitVersion` (исполнитель
/// «Миксап», паспорт `mashup`, `<id проекта>#<n>`) → плейлист «Мои миксапы» → `mashup_source`.
public final class MashupExporter: Sendable {
    public let workspace: MashupWorkspace
    /// Ступень читается при каждом сохранении: пользователь мог сменить её в «Качество и память».
    let stepProvider: @Sendable () -> QualityStep
    public var step: QualityStep { stepProvider() }
    static let queue = DispatchQueue(label: "plastinka.mashup.render", qos: .userInitiated)

    /// По умолчанию — выбранная в настройках ступень (`QualityStep.stored`), как у очереди загрузок.
    public init(workspace: MashupWorkspace, stepProvider: @escaping @Sendable () -> QualityStep = { .stored() }) {
        self.workspace = workspace
        self.stepProvider = stepProvider
    }

    public convenience init(workspace: MashupWorkspace, step: QualityStep) {
        self.init(workspace: workspace, stepProvider: { step })
    }

    /// На своей очереди; отмена задачи — между кусками. `progress` 0…1.
    public func export(_ project: MashupProject, styles: MashupStyles = .none, playlistID: String?,
                       progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> MashupExport {
        try await run { cancel in
            try self.exportSync(project, styles: styles, playlistID: playlistID, cancel: cancel, progress: progress)
        }
    }

    func run<T: Sendable>(_ work: @escaping @Sendable (MashupCancelFlag) throws -> T) async throws -> T {
        let cancel = MashupCancelFlag()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                Self.queue.async {
                    continuation.resume(with: Result { try work(cancel) })
                }
            }
        } onCancel: {
            cancel.cancel()
        }
    }

    /// Куда и как ложится рендер: миксап (исполнитель «Миксап», «Мои миксапы») или версия трека (план 24).
    struct Target {
        var title: String
        var artistName: String?
        var artists: [ArtistCredit] = []
        var providerID: String
        /// Плейлист «Мои миксапы»: id прежнего (nil — завести); не задан — трек ни в какой плейлист не кладётся.
        var playlist: String??
        var projectID: String?
        /// Известная сетка рендера: темп, первая доля (с), начала секций (с); темпа нет — анализ DSP как есть.
        var gridBPM: Double?
        var gridFirstBeat: Double = 0
        var sectionStarts: [Double] = []
        var cover: () throws -> CoverRecord?
        var sources: [MashupSourceRecord]
    }

    /// Синхронный: не с главного потока.
    public func exportSync(_ project: MashupProject, styles: MashupStyles = .none, playlistID: String?,
                           cancel: MashupCancelFlag = MashupCancelFlag(),
                           progress: (Double) -> Void = { _ in }) throws -> MashupExport {
        let store = workspace.store
        let laid = MashupTimeline.layout(project)
        let speed = styles.project?.params.speed ?? 1
        let title = project.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let sources = laid.lanes.filter { !$0.mute }.flatMap(\.clips).map { clip in
            MashupSourceRecord(sourceTrackID: clip.sourceTrackID, sourceTitle: clip.sourceTitle,
                               sourceArtist: clip.sourceArtist, role: clip.stems?.sorted().joined(separator: "+") ?? "mix",
                               fromSeconds: clip.inSeconds, toSeconds: clip.outSeconds)
        }
        let target = Target(title: title.isEmpty ? "Миксап" : title, artistName: MashupConstants.artistName,
                            providerID: "\(project.id)#\(project.renderCount + 1)", playlist: .some(playlistID),
                            projectID: project.id, gridBPM: StyleTiming.scaled(bpm: laid.bpm, speed: speed),
                            sectionStarts: laid.lanes.filter { $0.kind == .chain }.flatMap(\.clips)
                                .map { $0.atBeat * 60 / laid.bpm / speed },
                            cover: { try MashupCover.make(for: laid, store: store) }, sources: sources)
        return try exportSync(laid, styles: styles, target: target, cancel: cancel, progress: progress)
    }

    func exportSync(_ laid: MashupProject, styles: MashupStyles, target: Target, cancel: MashupCancelFlag,
                    progress: (Double) -> Void) throws -> MashupExport {
        let store = workspace.store
        let plan = try workspace.makePlan(laid, styles: styles, cancel: cancel) { done, total in
            progress(0.4 * Double(done) / Double(max(total, 1)))
        }
        guard plan.totalFrames > 0 else { throw MashupError.emptyProject }

        // 1. сведение в staging (со стилем мастера — через офлайн-граф стиля)
        let fm = FileManager.default
        let staging = store.paths.stagingDir.appending(path: "mx_\(UUID().uuidString.lowercased()).caf")
        defer { try? fm.removeItem(at: staging) }
        do {
            try fm.createDirectory(at: store.paths.stagingDir, withIntermediateDirectories: true)
            if let style = styles.project?.params {
                var unmastered = plan
                unmastered.masterGain = 1
                let session = MixSession(plan: unmastered, startFrame: 0, limited: false,
                                         processor: style.hasProcessor ? StyleProcessor(params: style, grid: plan.styleGrid) : nil)
                try StyleRenderer.render(source: session, contentFrames: plan.totalFrames, params: style, limited: true,
                                         masterGain: plan.masterGain, to: staging, isCancelled: { cancel.isCancelled },
                                         progress: { progress(0.4 + 0.3 * $0) })
            } else {
                let file = try AVAudioFile(forWriting: staging, settings: ClipRenderer.format.settings,
                                           commonFormat: .pcmFormatFloat32, interleaved: false)
                let session = MixSession(plan: plan, startFrame: 0)
                guard let buffer = AVAudioPCMBuffer(pcmFormat: ClipRenderer.format,
                                                    frameCapacity: AVAudioFrameCount(MashupConstants.previewBufferFrames))
                else { throw MashupError.mixFailed("нет памяти под буфер") }
                while try session.render(into: buffer) > 0 {
                    if cancel.isCancelled { throw MashupError.cancelled }
                    try file.write(from: buffer)
                    progress(0.4 + 0.3 * Double(session.position) / Double(plan.totalFrames))
                }
                file.close()
            }
        } catch let error as MashupError {
            throw error
        } catch {
            throw MashupError.mixFailed(error.localizedDescription)
        }
        if cancel.isCancelled { throw MashupError.cancelled }

        // 2. упаковка + анализ на том же проходе
        let source = SourceInfo(codec: .pcm, container: .caf, kbps: 3_072, lossless: true,
                                sampleRate: Int(MashupConstants.sampleRate))
        let step = self.step
        let versionID = UUID().uuidString.lowercased()
        let analyzer = AudioAnalyzer()
        let packed: PackedFile
        do {
            packed = try Packer().pack(raw: staging, source: source, step: step,
                                       outputBase: store.paths.musicDir.appending(path: versionID), observer: analyzer)
        } catch {
            throw MashupError.packFailed(error.localizedDescription)
        }
        progress(0.9)
        let raw = try? analyzer.finish()
        let analysis = target.gridBPM.map { bpm in
            raw?.withKnownGrid(bpm: bpm, meter: laid.meter, firstBeatSeconds: target.gridFirstBeat,
                               sectionStartSeconds: target.sectionStarts)
        } ?? raw

        // 3. библиотека
        let version = PackedVersion(id: versionID, temporaryURL: packed.url, codec: packed.codec,
                                    kbps: packed.plan.storedKbps(source: source), mode: packed.plan.mode, step: step,
                                    sizeBytes: packed.sizeBytes, loudnessLUFS: packed.loudnessLUFS,
                                    peakDB: packed.peakDBFS, gainDB: packed.gainDB)
        // Обложка не главное: не вышла — трек без обложки, причина в журнале.
        var cover: CoverRecord?
        do {
            cover = try target.cover()
        } catch {
            DebugLog.append("mashup cover \(target.providerID) error=\(String(reflecting: error))", paths: store.paths)
        }
        let track = NewTrack(title: target.title, artistName: target.artistName,
                             albumTitle: nil, durationMs: Int((packed.durationSeconds * 1_000).rounded()),
                             passport: Passport(provider: .mashup, providerID: target.providerID, source: source,
                                                fetchedAt: .now),
                             cover: cover, artists: target.artists)
        let trackID: String
        do {
            trackID = try store.commitVersion(version, newTrack: track)
        } catch {
            try? fm.removeItem(at: packed.url)
            throw MashupError.commitFailed(error.localizedDescription)
        }
        if let analysis {
            do {
                try store.save(analysis, fileVersionID: versionID, trackID: trackID)
            } catch {
                DebugLog.append("mashup analysis \(versionID) error=\(String(reflecting: error))", paths: store.paths)
            }
        }

        // 4. «Мои миксапы» (у миксапа) и источники
        var playlist = ""
        if case .some(let wanted) = target.playlist {
            playlist = try Self.placeInPlaylist(trackID: trackID, playlistID: wanted, store: store)
        }
        do {
            try store.recordMashupRender(projectID: target.projectID ?? "", trackID: trackID, sources: target.sources)
        } catch {
            DebugLog.append("mashup sources \(trackID) error=\(String(reflecting: error))", paths: store.paths)
        }
        progress(1)
        return MashupExport(trackID: trackID, playlistID: playlist)
    }

    /// В плейлист по id; его нет (удалили) или id ещё нет — новый «Мои миксапы» (решение 6).
    static func placeInPlaylist(trackID: String, playlistID: String?, store: LibraryStore) throws -> String {
        if let playlistID, (try? store.place(trackID: trackID, in: .playlist(playlistID))) != nil {
            return playlistID
        }
        do {
            let id = try store.createPlaylist(name: MashupConstants.playlistName)
            try store.place(trackID: trackID, in: .playlist(id))
            return id
        } catch {
            throw MashupError.commitFailed("трек сохранён, но не попал в плейлист: \(error.localizedDescription)")
        }
    }
}
