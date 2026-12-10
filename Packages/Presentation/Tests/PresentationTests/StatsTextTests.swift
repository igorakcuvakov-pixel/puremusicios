import Foundation
import Testing
import Library
@testable import Presentation

/// План 21: подписи «Итогов».
struct StatsTextTests {
    @Test func durations() {
        #expect(StatsText.duration(45_600) == "12 ч 40 мин")
        #expect(StatsText.duration(2_700) == "45 мин")
        #expect(StatsText.duration(3_600) == "1 ч")
        #expect(StatsText.duration(59) == "меньше минуты")
        #expect(StatsText.headline(45_600) == "12 ч")
        #expect(StatsText.headline(3_000) == "50 мин")
    }

    @Test func pluralsAndPercent() {
        #expect([1, 2, 5, 11, 21, 22, 112].map(StatsText.days) ==
                ["1 день", "2 дня", "5 дней", "11 дней", "21 день", "22 дня", "112 дней"])
        #expect(StatsText.artists(3) == "3 исполнителя" && StatsText.tracks(21) == "21 трек")
        #expect(StatsText.times(2) == "2 раза" && StatsText.times(5) == "5 раз")
        #expect(StatsText.percent(0.234) == "23 %" && StatsText.percent(1) == "100 %")
    }

    /// Камелот — как `MusicalKey.camelot` (Analysis): C = 8B, Am = 8A, G = 9B, Em = 9A, F♯m = 11A.
    @Test func camelotCodes() {
        #expect(StatsText.camelot(pitchClass: 0, minor: false) == "8B")
        #expect(StatsText.camelot(pitchClass: 9, minor: true) == "8A")
        #expect(StatsText.camelot(pitchClass: 7, minor: false) == "9B")
        #expect(StatsText.camelot(pitchClass: 4, minor: true) == "9A")
        #expect(StatsText.camelot(pitchClass: 6, minor: true) == "11A")
    }

    @Test func routes() {
        #expect(ListeningRoute.allCases.map(StatsText.route) ==
                ["Наушники", "Bluetooth", "Машина", "AirPlay", "Динамик", "Другое"])
    }
}
