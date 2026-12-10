import Analysis
import AnalysisStore
import Core
import Foundation
import Library
import Testing
@testable import Mashup

/// Рендер в библиотеку на настоящей библиотеке во временной папке.
@Suite(.serialized, .cleansTemp)
struct ExporterTests {
    func makeStore() throws -> LibraryStore {
        try LibraryStore(paths: StoragePaths(root: TempFiles.url("mx-lib")))
    }

    func project(_ store: LibraryStore) throws -> MashupProject {
        let a = try TestAudio.addTrack(store, version: "va", title: "Альфа", bpm: 120, seconds: 12, providerID: "a")
        let b = try TestAudio.addTrack(store, version: "vb", title: "Бета", bpm: 126, seconds: 12, providerID: "b")
        var project = MashupProject(title: "Ночной миксап", bpm: 120)
        project.lanes = [MashupLane(kind: .chain, name: "Цепочка", clips: [
            MashupClip(sourceTrackID: a, sourceFileVersionID: "va", sourceTitle: "Альфа", sourceArtist: "Тест",
                       inSeconds: 2.25, outSeconds: 10.25, atBeat: 0, sourceBPM: 120),
            MashupClip(sourceTrackID: b, sourceFileVersionID: "vb", sourceTitle: "Бета", sourceArtist: "Тест",
                       inSeconds: 0.25, outSeconds: 0.25 + 16 * 60 / 126, atBeat: 0, sourceBPM: 126,
                       transition: .crossfade, transitionBeats: 4),
        ])]
        try store.saveMashupProject(project)
        return project
    }

    @Test func exportCommitsAMashupTrackWithProjectGridPlaylistAndSources() async throws {
        let store = try makeStore()
        let project = try project(store)
        let exporter = MashupExporter(workspace: MashupWorkspace(store: store,
                                                                 renderer: ClipRenderer(cacheDirectory: TempFiles.url("clips"))))
        let export = try await exporter.export(project, playlistID: nil)

        let tracks = try store.allTracks()
        let track = try #require(tracks.first { $0.id == export.trackID })
        #expect(track.title == "Ночной миксап")
        #expect(track.artistName == "Миксап")
        #expect(track.provider == Provider.mashup)
        #expect(track.providerID == "\(project.id)#1")
        // 8 с + 16 долей − 4 доли перекрытия при 120 BPM = 8 + 6 = 14 с
        #expect(abs(Double(track.durationMs) / 1_000 - 14) < 0.05)

        let version = try #require(try store.currentFileVersion(trackID: export.trackID))
        let analysis = try #require(try store.trackAnalysis(fileVersionID: version.id))
        #expect(analysis.analyzer == TrackAnalysis.projectAnalyzer)
        #expect(analysis.tempo?.bpm == 120)
        #expect(analysis.grid?.downbeats.prefix(2) == [0, 2])
        #expect(analysis.sectionStartBars == [0, 3])   // B входит на доле 12 = такт 4

        let shelf = try store.shelf()
        let playlist = try #require(shelf.playlists.first { $0.id == export.playlistID })
        #expect(playlist.name == "Мои миксапы")
        let sources = try store.mashupSources(trackID: export.trackID)
        #expect(sources.map(\.sourceTitle) == ["Бета", "Альфа"])   // по from_s
        #expect(sources.allSatisfy { $0.role == "mix" })
        let saved = try #require(try store.mashupProject(id: project.id))
        #expect(saved.renderCount == 1 && saved.lastRenderTrackID == export.trackID)

        // второй рендер — тот же плейлист, номер 2
        let again = try await exporter.export(saved, playlistID: export.playlistID)
        #expect(again.playlistID == export.playlistID)
        #expect(try store.allTracks().first { $0.id == again.trackID }?.providerID == "\(project.id)#2")
        // плейлист удалили — следующий рендер заводит новый
        _ = try store.deletePlaylist(id: export.playlistID)
        let third = try await exporter.export(try #require(try store.mashupProject(id: project.id)),
                                              playlistID: export.playlistID)
        #expect(third.playlistID != export.playlistID)
        // staging чист
        let staging = (try? FileManager.default.contentsOfDirectory(atPath: store.paths.stagingDir.path(percentEncoded: false))) ?? []
        #expect(staging.isEmpty)
    }

    @Test func exportUsesTheStepSelectedAtSaveTime() async throws {
        let store = try makeStore()
        let project = try project(store)
        let chosen = LockedStep(.compact)
        let exporter = MashupExporter(workspace: MashupWorkspace(store: store,
                                                                 renderer: ClipRenderer(cacheDirectory: TempFiles.url("clips"))),
                                      stepProvider: { chosen.value })
        let first = try await exporter.export(project, playlistID: nil)
        let v1 = try #require(try store.currentFileVersion(trackID: first.trackID))
        #expect(try store.repackCandidates().first { $0.trackID == first.trackID }?.step == .compact)
        #expect(v1.id.isEmpty == false)
        // пользователь сменил ступень — следующий рендер идёт на новой
        chosen.value = .economy
        let second = try await exporter.export(try #require(try store.mashupProject(id: project.id)),
                                               playlistID: first.playlistID)
        let candidate = try #require(try store.repackCandidates().first { $0.trackID == second.trackID })
        #expect(candidate.step == .economy)
        #expect(candidate.kbps == QualityStep.economy.nominalKbps)
    }

    @Test func defaultStepIsTheStoredSetting() {
        let defaults = UserDefaults(suiteName: "mashup-step-\(UUID().uuidString)")!
        QualityStep.compact.store(in: defaults)
        #expect(QualityStep.stored(in: defaults) == .compact)
    }

    @Test func missingSourceAndMissingStemsAreHonest() async throws {
        let store = try makeStore()
        var project = try project(store)
        let workspace = MashupWorkspace(store: store, renderer: ClipRenderer(cacheDirectory: TempFiles.url("clips")))
        project.lanes[0].clips[1].stems = ["vocals"]
        await #expect(throws: MashupError.stemsNotReady(title: "Бета")) {
            try await workspace.plan(MashupTimeline.layout(project))
        }
        project.lanes[0].clips[1].stems = nil
        project.lanes[0].clips[0].sourceFileVersionID = "gone"
        await #expect(throws: MashupError.sourceMissing(title: "Альфа")) {
            try await workspace.plan(MashupTimeline.layout(project))
        }
        await #expect(throws: MashupError.emptyProject) {
            try await workspace.plan(MashupProject(title: "Пусто", bpm: 120))
        }
    }
}

final class LockedStep: @unchecked Sendable {
    private let lock = NSLock()
    private var current: QualityStep
    init(_ step: QualityStep) { current = step }
    var value: QualityStep {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }
}
