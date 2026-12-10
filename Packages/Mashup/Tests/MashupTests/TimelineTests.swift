import Foundation
import Library
import Testing
@testable import Mashup

/// Раскладка по долям, авто-темп, цепочки (спека §3.7).
struct TimelineTests {
    func clip(_ title: String, in a: Double, out b: Double, bpm: Double?, at: Double = 0,
              transition: MashupClip.Transition = .cut, beats: Double = 0) -> MashupClip {
        MashupClip(sourceTrackID: title, sourceFileVersionID: "v-\(title)", sourceTitle: title, sourceArtist: nil,
                   inSeconds: a, outSeconds: b, atBeat: at, sourceBPM: bpm, transition: transition, transitionBeats: beats)
    }

    @Test func autoRatePicksTheNearestOctaveAndRespectsTheManualLimit() {
        #expect(abs(MashupTimeline.autoRate(sourceBPM: 92, projectBPM: 96) - 96.0 / 92) < 1e-12)
        #expect(MashupTimeline.autoRate(sourceBPM: 64, projectBPM: 128) == 1)          // ×2 — родной
        #expect(abs(MashupTimeline.autoRate(sourceBPM: 250, projectBPM: 128) - 128.0 / 125) < 1e-12)   // ÷2
        #expect(MashupTimeline.autoRate(sourceBPM: 100, projectBPM: 128) == 1)         // +28 % — не тянем
        #expect(MashupTimeline.autoRate(sourceBPM: nil, projectBPM: 128) == 1)
    }

    @Test func tempoFitIsHonest() {
        var c = clip("a", in: 0, out: 10, bpm: 92)
        c.rate = 96.0 / 92
        #expect(MashupTimeline.tempoFit(c, projectBPM: 96) == .matched(percent: (96.0 / 92 - 1) * 100))
        c.rate = 1.12
        #expect(MashupTimeline.tempoFit(c, projectBPM: 96) == .strong(percent: 12.000000000000011))
        c.rate = 1
        #expect(MashupTimeline.tempoFit(c, projectBPM: 128) == .unmatched(sourceBPM: 92))
        #expect(MashupTimeline.tempoFit(clip("b", in: 0, out: 10, bpm: 64), projectBPM: 128) == .native)
        #expect(MashupTimeline.tempoFit(clip("c", in: 0, out: 10, bpm: nil), projectBPM: 128) == .noGrid)
    }

    /// 120 BPM: 8 с источника = 16 долей; цепочка — встык, кроссфейд 4 доли перекрывает.
    @Test func chainPacksClipsWithTransitionOverlap() {
        var project = MashupProject(title: "Тест", bpm: 120)
        project.lanes = [MashupLane(kind: .chain, name: "Цепочка", clips: [
            clip("a", in: 10, out: 18, bpm: 120, at: 3),
            clip("b", in: 0, out: 8, bpm: 120, at: 99, transition: .crossfade, beats: 4),
            clip("c", in: 4, out: 12, bpm: 120, at: 0, transition: .cut, beats: 8),
            clip("d", in: 0, out: 2, bpm: 120, at: 0, transition: .crossfade, beats: 16),   // 4 доли: ≤ половины
        ])]
        let laid = MashupTimeline.layout(project)
        let at = laid.lanes[0].clips.map(\.atBeat)
        #expect(at == [3, 15, 31, 45])
        #expect(MashupTimeline.lengthBeats(of: laid) == 49)
        #expect(MashupTimeline.lengthSeconds(of: laid) == 24.5)
    }

    @Test func layoutAppliesAutoRateAndKeepsManualRate() {
        var project = MashupProject(title: "Тест", bpm: 96)
        var manual = clip("m", in: 0, out: 9.6, bpm: 92)
        manual.rateAuto = false
        manual.rate = 1.1
        project.lanes = [MashupLane(kind: .layer, name: "Слой", clips: [clip("a", in: 0, out: 9.2, bpm: 92, at: 8), manual])]
        let laid = MashupTimeline.layout(project)
        #expect(abs(laid.lanes[0].clips[0].rate - 96.0 / 92) < 1e-12)
        #expect(laid.lanes[0].clips[1].rate == 1.1)
        // 9,2 с при 92 BPM = 14,1 доли источника → те же доли проекта после подгонки
        #expect(abs(MashupTimeline.lengthBeats(laid.lanes[0].clips[0], bpm: 96) - 9.2 * 92 / 60) < 1e-9)
        #expect(laid.lanes[0].clips[0].atBeat == 8)
    }

    @Test func initialBPMRoundsToHalf() {
        #expect(MashupTimeline.initialBPM(123.74) == 123.5)
        #expect(MashupTimeline.initialBPM(nil) == 120)
    }
}
