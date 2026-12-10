import Foundation
import GRDB
import Testing
import Core
@testable import Library

/// track_analysis: запись, правки пользователя переживают повторный анализ и перепаковку, догон, удаление трека.
struct AnalysisRecordTests {
    func record(_ version: String, track: String, tempo: Double? = 100, fix: String? = nil,
                shift: Int = 0) -> AnalysisRecord {
        AnalysisRecord(fileVersionID: version, trackID: track, analyzer: "dsp-1", analyzerVersion: 1, tempoBPM: tempo,
                       tempoConfidence: 0.72, firstDownbeatSeconds: 0.18, meter: 4, downbeatConfidence: 0.31,
                       keyPitchClass: 0, keyMode: "major", keyConfidence: 0.15, userTempoFix: fix,
                       userDownbeatShift: shift, features: Data([1, 2, 3]))
    }

    @Test func saveAndReadBack() throws {
        let store = try makeStore()
        let id = try store.commitVersion(.sample(id: "v1", temporaryURL: makeTemporaryFile(store, name: "v1")),
                                         newTrack: .kino())
        #expect(try store.filesNeedingAnalysis(limit: 5).map(\.fileVersionID) == ["v1"])
        #expect(try store.analysisBacklogCount() == 1)
        try store.saveAnalysis(record("v1", track: id))
        let back = try #require(try store.analysis(fileVersionID: "v1"))
        #expect(back.tempoBPM == 100 && back.keyPitchClass == 0 && back.features == Data([1, 2, 3]))
        #expect(try store.currentAnalysis(trackID: id)?.fileVersionID == "v1")
        #expect(try store.filesNeedingAnalysis(limit: 5).isEmpty)
        #expect(try store.analysisBacklogCount() == 0)
        let summaries = try store.analysisSummaries()
        #expect(summaries.map(\.title) == ["Звезда по имени Солнце"])
        #expect(try store.currentFileVersion(trackID: id)?.id == "v1")
    }

    @Test func userFixSurvivesReanalysis() throws {
        let store = try makeStore()
        let id = try store.commitVersion(.sample(id: "v1", temporaryURL: makeTemporaryFile(store, name: "v1")),
                                         newTrack: .kino())
        try store.saveAnalysis(record("v1", track: id))
        try store.setAnalysisUserFix(fileVersionID: "v1", tempoFix: "x2", downbeatShift: 1)
        try store.saveAnalysis(record("v1", track: id, tempo: 101))
        let again = try #require(try store.analysis(fileVersionID: "v1"))
        #expect(again.tempoBPM == 101)
        #expect(again.userTempoFix == "x2" && again.userDownbeatShift == 1)
    }

    @Test func analysisOfVanishedVersionIsRefused() throws {
        let store = try makeStore()
        #expect(throws: LibraryError.trackNotFound("t")) { try store.saveAnalysis(record("nope", track: "t")) }
    }

    @Test func unreadableVersionsAreSkippedByBackfill() throws {
        let store = try makeStore()
        try store.commitVersion(.sample(id: "v1", temporaryURL: makeTemporaryFile(store, name: "v1")),
                                newTrack: .kino(videoID: "aaaaaaaaaaa"))
        try store.commitVersion(.sample(id: "v2", temporaryURL: makeTemporaryFile(store, name: "v2")),
                                newTrack: .kino(videoID: "bbbbbbbbbbb"))
        #expect(Set(try store.filesNeedingAnalysis(limit: 5).map(\.fileVersionID)) == ["v1", "v2"])
        #expect(try store.filesNeedingAnalysis(limit: 5, excluding: ["v2"]).map(\.fileVersionID) == ["v1"])
    }

    @Test func deletingTrackRemovesItsAnalysisAndMashupSources() throws {
        let store = try makeStore()
        let id = try store.commitVersion(.sample(id: "v1", temporaryURL: makeTemporaryFile(store, name: "v1")),
                                         newTrack: .kino())
        try store.saveAnalysis(record("v1", track: id))
        let project = MashupProject(title: "A × B", bpm: 96)
        try store.saveMashupProject(project)
        try store.recordMashupRender(projectID: project.id, trackID: id, sources: [
            MashupSourceRecord(sourceTrackID: "src", sourceTitle: "A", sourceArtist: nil, role: "mix", fromSeconds: 1,
                               toSeconds: 2),
        ])
        #expect(try store.mashupSources(trackID: id).count == 1)
        try store.deleteTrack(id: id)
        #expect(try store.db.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM track_analysis") } == 0)
        #expect(try store.mashupSources(trackID: id).isEmpty)
    }
}

/// Проекты миксапов: туда-обратно, сводки, каскадное удаление, учёт рендера.
struct MashupRecordTests {
    static func project() -> MashupProject {
        let clipA = MashupClip(id: "c1", sourceTrackID: "ta", sourceFileVersionID: "fa", sourceTitle: "A",
                               sourceArtist: "Исполнитель", inSeconds: 0.18, outSeconds: 76.98, atBeat: 0, gainDB: -1.5,
                               fadeInBeats: 0, fadeOutBeats: 4, stems: nil, sourceBPM: 100, rate: 0.96, rateAuto: true)
        let clipB = MashupClip(id: "c2", sourceTrackID: "tb", sourceFileVersionID: "fb", sourceTitle: "B",
                               sourceArtist: nil, inSeconds: 20.629, outSeconds: 63.021, atBeat: 124, gainDB: 4.4,
                               stems: ["vocals"], sourceBPM: 92, rate: 1.043478, rateAuto: false, pitchSemitones: 2,
                               transition: .crossfade, transitionBeats: 4)
        return MashupProject(id: "mx1", title: "A × B", bpm: 96,
                             createdAt: Date(timeIntervalSince1970: 1_796_000_000.25),
                             updatedAt: Date(timeIntervalSince1970: 1_796_000_100.5),
                             lanes: [MashupLane(id: "l1", kind: .chain, name: "Цепочка", clips: [clipA, clipB]),
                                     MashupLane(id: "l2", kind: .layer, name: "Слой 1", gainDB: -3, mute: true)])
    }

    @Test func projectRoundTrip() throws {
        let store = try makeStore()
        let project = Self.project()
        try store.saveMashupProject(project)
        #expect(try store.mashupProject(id: "mx1") == project)
        var edited = project
        edited.lanes[0].clips.removeLast()
        edited.title = "Только A"
        try store.saveMashupProject(edited)
        #expect(try store.mashupProject(id: "mx1") == edited)
        #expect(try store.mashupProject(id: "nope") == nil)
    }

    @Test func summariesCountLanesClipsAndLength() throws {
        let store = try makeStore()
        try store.saveMashupProject(Self.project())
        let summary = try #require(try store.mashupProjects().first)
        #expect(summary.laneCount == 2 && summary.clipCount == 2)
        // Конец клипа 2: 124 + 42,392 с / 1,043478 × 96 / 60 = 124 + 65,0 = 189 долей.
        #expect(abs(summary.lengthBeats - 189) < 0.01)
        #expect(abs(summary.lengthSeconds - 118.125) < 0.01)
    }

    @Test func deleteCascadesToLanesAndClips() throws {
        let store = try makeStore()
        try store.saveMashupProject(Self.project())
        try store.deleteMashupProject(id: "mx1")
        #expect(try store.mashupProjects().isEmpty)
        #expect(try store.db.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM mashup_clip") } == 0)
        #expect(try store.db.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM mashup_lane") } == 0)
    }

    @Test func renderIsCounted() throws {
        let store = try makeStore()
        let id = try store.commitVersion(.sample(id: "v1", temporaryURL: makeTemporaryFile(store, name: "v1")),
                                         newTrack: .kino())
        try store.saveMashupProject(Self.project())
        try store.recordMashupRender(projectID: "mx1", trackID: id, sources: [])
        let summary = try #require(try store.mashupProjects().first)
        #expect(summary.renderCount == 1 && summary.lastRenderTrackID == id)
    }
}
