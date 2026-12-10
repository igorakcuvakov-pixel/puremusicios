import Analysis
import Foundation
import Library
import Testing
@testable import Mashup

/// Правки проекта: добавление, перестановка, обрезка по сетке, отмена, сохранение.
@MainActor
struct EditorTests {
    func analysis(bpm: Double, seconds: Double = 120) -> TrackAnalysis {
        let beats = stride(from: 0.5, to: seconds, by: 60 / bpm).map { $0 }
        return TrackAnalysis(durationSeconds: seconds, tempo: .init(bpm: bpm, confidence: 0.9), downbeatConfidence: 0.5,
                             key: MusicalKey(pitchClass: 9, mode: .minor), keyConfidence: 0.2, beats: beats,
                             beatStrength: [UInt8](repeating: 1, count: beats.count),
                             energy: Array(repeatElement([200, 150, 190, 160] as [UInt8], count: Int(seconds / 0.02)).joined()),
                             sectionStartBars: [0, 8])
    }

    func source(_ id: String) -> MashupSourceTrack {
        MashupSourceTrack(trackID: id, fileVersionID: "v\(id)", title: id.uppercased(), artist: nil)
    }

    @Test func firstClipSetsTempoAndChainGrows() {
        var saved: [MashupProject] = []
        let editor = MashupEditor(project: MashupProject(title: "М", bpm: 120)) { saved.append($0) }
        let a = analysis(bpm: 123.8)
        let first = editor.addClip(source("a"), analysis: a, region: MashupRegion.phrases(of: a)[0])
        #expect(editor.project.bpm == 124)
        #expect(editor.project.lanes.count == 1 && editor.project.lanes[0].kind == .chain)
        let b = analysis(bpm: 120)
        let second = editor.addClip(source("b"), analysis: b, region: MashupRegion.phrases(of: b)[1])
        let clips = editor.project.lanes[0].clips
        #expect(clips.map(\.id) == [first, second])
        #expect(abs(clips[1].rate - 124.0 / 120) < 1e-12)
        #expect(clips[1].transition == .crossfade && clips[1].transitionBeats == 16)
        #expect(clips[1].atBeat == 32 - 16)   // 8 тактов первого клипа − 4 такта перехода
        #expect(saved.count == 2 && saved.last == editor.project)
        #expect(editor.selectedClipID == second)
    }

    @Test func reorderUndoRedo() {
        let editor = MashupEditor(project: MashupProject(title: "М", bpm: 120))
        let a = analysis(bpm: 120)
        let ids = (0..<3).map { i in editor.addClip(source("t\(i)"), analysis: a, region: MashupRegion.phrases(of: a)[i]) }
        editor.moveClip(ids[2], to: 0)
        #expect(editor.project.lanes[0].clips.map(\.id) == [ids[2], ids[0], ids[1]])
        #expect(editor.project.lanes[0].clips[0].atBeat == 0)
        editor.undo()
        #expect(editor.project.lanes[0].clips.map(\.id) == ids)
        editor.redo()
        #expect(editor.project.lanes[0].clips.first?.id == ids[2])
        editor.removeClip(ids[2])
        #expect(editor.project.lanes[0].clips.count == 2)
        #expect(editor.canUndo && !editor.canRedo)
    }

    /// Обрезка по тактам источника: 120 BPM, доли с 0,5 с → такт = 2 с; конец клипа −1 такт.
    @Test func trimSnapsToSourceBars() throws {
        let editor = MashupEditor(project: MashupProject(title: "М", bpm: 120))
        let a = analysis(bpm: 120)
        let id = editor.addClip(source("a"), analysis: a, region: MashupRegion.phrases(of: a)[0])   // 0,5 … 16,5
        editor.trim(id, edge: .end, byBeats: -3.4, snap: .bar)
        #expect(try #require(editor.clip(id)).outSeconds == 14.5)
        editor.trim(id, edge: .start, byBeats: 1.2, snap: .beat)
        #expect(try #require(editor.clip(id)).inSeconds == 1.0)
        editor.trim(id, edge: .start, byBeats: 100, snap: .off)
        let clip = try #require(editor.clip(id))
        #expect(clip.inSeconds == clip.outSeconds - 0.5)   // не короче доли
    }

    @Test func layerClipsShiftAndKeepSoundOnStartTrim() throws {
        let editor = MashupEditor(project: MashupProject(title: "М", bpm: 120))
        editor.addLane(.layer)
        let lane = editor.project.lanes[0].id
        let a = analysis(bpm: 120)
        let id = editor.addClip(source("v"), analysis: a, region: MashupRegion.phrases(of: a)[0], laneID: lane, atBeat: 8)
        editor.shiftClip(id, byBeats: 5.2, snap: .bar)
        #expect(try #require(editor.clip(id)).atBeat == 12)
        editor.trim(id, edge: .start, byBeats: 4, snap: .bar)
        let clip = try #require(editor.clip(id))
        #expect(clip.inSeconds == 2.5)
        #expect(clip.atBeat == 16)
    }
}
