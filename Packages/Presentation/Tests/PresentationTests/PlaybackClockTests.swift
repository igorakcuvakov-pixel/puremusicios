import Foundation
import Testing
import Core
@testable import Presentation

/// Секунда между тиками плеера (0,5 с) и подсветка чуть раньше метки (решение 5).
struct PlaybackClockTests {
    static let t0 = Date(timeIntervalSince1970: 1_796_493_700)

    @Test func runsBetweenTicksButNotTooFar() {
        var clock = PlaybackClock()
        clock.tick(10, isPlaying: true, at: Self.t0)
        #expect(clock.seconds(at: Self.t0) == 10)
        #expect(clock.seconds(at: Self.t0 + 0.25) == 10.25)
        #expect(clock.seconds(at: Self.t0 + 5) == 10.75)          // тик опоздал — не дальше maxDrift
        #expect(clock.seconds(at: Self.t0 - 1) == 10)             // часы назад — стоим
    }

    @Test func standsStillOnPauseAndJumpsOnSeek() {
        var clock = PlaybackClock()
        clock.tick(42, isPlaying: false, at: Self.t0)
        #expect(clock.seconds(at: Self.t0 + 3) == 42)
        clock.tick(90, isPlaying: true, at: Self.t0 + 3)
        #expect(clock.seconds(at: Self.t0 + 3) == 90)
    }

    @MainActor @Test func comingLineLightsUpSlightlyEarly() {
        let lines = [LyricLine(time: 1, text: "раз"), LyricLine(time: 5, text: "два")]
        #expect(lines.lineIndex(at: 4.7 + LyricsBoard.lead) == 0)
        #expect(lines.lineIndex(at: 4.85 + LyricsBoard.lead) == 1)
    }
}
