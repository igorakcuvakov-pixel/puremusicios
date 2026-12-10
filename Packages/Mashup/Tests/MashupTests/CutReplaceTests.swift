import Analysis
import Foundation
import Library
import Testing
@testable import Mashup

/// «С момента T — другой трек»: разрез клипа по курсору (прилипание к сетке источника), замена трека клипа,
/// свой кусок трека с любой секунды.
@MainActor
struct CutReplaceTests {
    let base = EditorTests()

    /// 120 BPM, доли с 0,5 с, такт = 2 с: клип 0,5…16,5 с (8 тактов = 32 доли проекта) первым в цепочке.
    func chainWithOneClip() -> (MashupEditor, String) {
        let editor = MashupEditor(project: MashupProject(title: "М", bpm: 120))
        let a = base.analysis(bpm: 120)
        let id = editor.addClip(base.source("a"), analysis: a, region: MashupRegion.phrases(of: a)[0])
        return (editor, id)
    }

    @Test func splitAtCursorSnapsToSourceBarAndKeepsTheChainSeamless() throws {
        let (editor, id) = chainWithOneClip()
        editor.updateClip(id) { clip in
            clip.fadeInBeats = 4
            clip.fadeOutBeats = 8
            clip.gainDB = -3
        }
        // курсор на доле 10,3 → источник 0,5 + 10,3 × 0,5 = 5,65 с → ближайшая сильная доля 6,5 с
        #expect(editor.splitPoint(id, atBeat: 10.3, snap: .bar) == 6.5)
        let right = try #require(editor.split(id, atBeat: 10.3, snap: .bar))
        let clips = editor.project.lanes[0].clips
        #expect(clips.map(\.id) == [id, right])
        #expect(clips[0].inSeconds == 0.5 && clips[0].outSeconds == 6.5)
        #expect(clips[1].inSeconds == 6.5 && clips[1].outSeconds == 16.5)
        #expect(clips[1].atBeat == 12)   // встык: 6 с источника = 12 долей проекта
        #expect(clips[1].transition == .cut && clips[1].transitionBeats == 0)
        #expect(clips[0].fadeInBeats == 4 && clips[0].fadeOutBeats == 0)
        #expect(clips[1].fadeInBeats == 0 && clips[1].fadeOutBeats == 8)
        #expect(clips[1].gainDB == -3 && clips[1].sourceFileVersionID == "va" && clips[1].rate == clips[0].rate)
        #expect(editor.lengthBeats == 32)   // длина проекта та же
        #expect(editor.selectedClipID == right)
        editor.undo()
        #expect(editor.project.lanes[0].clips.map(\.id) == [id])
        #expect(editor.project.lanes[0].clips[0].outSeconds == 16.5)
    }

    @Test func splitRespectsBeatAndOffSnap() throws {
        let (editor, id) = chainWithOneClip()
        #expect(editor.splitPoint(id, atBeat: 10.3, snap: .beat) == 5.5)
        #expect(abs(try #require(editor.splitPoint(id, atBeat: 10.3, snap: .off)) - 5.65) < 1e-9)
    }

    @Test func splitOutsideTheClipOrAtItsEdgeDoesNothing() {
        let (editor, id) = chainWithOneClip()
        #expect(editor.splitPoint(id, atBeat: 40, snap: .off) == nil)    // за концом клипа
        #expect(editor.splitPoint(id, atBeat: 0.5, snap: .bar) == nil)   // прилипает к самому началу
        #expect(editor.splitPoint(id, atBeat: 0.5, snap: .off) == nil)   // кусок короче доли источника
        #expect(editor.split(id, atBeat: 40, snap: .off) == nil)
        #expect(editor.project.lanes[0].clips.count == 1)
    }

    @Test func splitInALayerKeepsBothPiecesWhereTheySounded() throws {
        let editor = MashupEditor(project: MashupProject(title: "М", bpm: 120))
        editor.addLane(.layer)
        let lane = editor.project.lanes[0].id
        let a = base.analysis(bpm: 120)
        let id = editor.addClip(base.source("v"), analysis: a, region: MashupRegion.phrases(of: a)[0], laneID: lane,
                                atBeat: 8)
        // доля 24 = 16 долей от начала клипа → источник 0,5 + 8 = 8,5 с (сильная доля)
        let right = try #require(editor.split(id, atBeat: 24, snap: .bar))
        #expect(try #require(editor.clip(id)).outSeconds == 8.5)
        let piece = try #require(editor.clip(right))
        #expect(piece.inSeconds == 8.5 && piece.atBeat == 24)
    }

    /// Разрез, затем правая часть получает трек B с его 30-й секунды: место в цепочке и стык остаются.
    @Test func replaceTheRestAfterTheCursorWithAnotherTrack() throws {
        let (editor, id) = chainWithOneClip()
        let right = try #require(editor.split(id, atBeat: 12, snap: .bar))
        editor.updateClip(right) { clip in
            clip.transition = .crossfade
            clip.transitionBeats = 4
            clip.pitchSemitones = 2
            clip.stems = ["vocals"]
            clip.gainDB = -2
        }
        let b = base.analysis(bpm: 124, seconds: 90)
        let region = MashupRegion.custom(of: b, from: 30.2, to: 90, snap: .bar)
        editor.replaceSource(right, with: base.source("b"), analysis: b, region: region)
        let clips = editor.project.lanes[0].clips
        #expect(clips.map(\.id) == [id, right])
        let piece = clips[1]
        #expect(piece.sourceFileVersionID == "vb" && piece.sourceTrackID == "b" && piece.sourceTitle == "B")
        #expect(piece.inSeconds == b.grid?.nearestDownbeat(to: 30.2) && piece.outSeconds == 90)
        #expect(piece.sourceBPM == 124 && piece.rateAuto && abs(piece.rate - 120.0 / 124) < 1e-12)
        #expect(piece.pitchSemitones == 0 && piece.stems == nil)
        #expect(piece.transition == .crossfade && piece.transitionBeats == 4 && piece.gainDB == -2)
        #expect(piece.atBeat == 12 - 4)   // переход из предыдущего — те же 4 доли
        #expect(editor.analyses["vb"] == b)
        #expect(editor.selectedClipID == right)
        editor.undo()
        #expect(editor.clip(right)?.sourceFileVersionID == "va")
    }

    @Test func customPieceSnapsItsEdgesButKeepsTrackStartAndEnd() {
        let a = base.analysis(bpm: 120, seconds: 60)
        let tail = MashupRegion.custom(of: a, from: 37.3, to: 60, snap: .bar)
        #expect(tail.startSeconds == 36.5 && tail.endSeconds == 60)   // конец трека — как есть
        let beats = MashupRegion.custom(of: a, from: 37.3, to: 41.2, snap: .beat)
        #expect(beats.startSeconds == 37.5 && beats.endSeconds == 41.0)
        let whole = MashupRegion.custom(of: a, from: 0, to: 60, snap: .bar)
        #expect(whole.startSeconds == 0 && whole.endSeconds == 60)
        let short = MashupRegion.custom(of: a, from: 12.34, to: 12.4, snap: .off)
        #expect(short.startSeconds == 12.34 && abs(short.endSeconds - 12.84) < 1e-9)   // не короче доли
        let late = MashupRegion.custom(of: a, from: 70, to: 80, snap: .off)
        #expect(late.endSeconds == 60 && abs(late.startSeconds - 59.5) < 1e-9)
        #expect(tail.title == "Свой кусок")
    }
}
