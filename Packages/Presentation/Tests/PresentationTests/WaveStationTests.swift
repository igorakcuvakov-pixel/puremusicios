import Foundation
import Testing
import Core
import Sourcing
@testable import Presentation

/// «Моя волна» (план 18): несколько семян, волны вперемешку без самих семян, «Любимое» — свои через один,
/// «Новое» — без библиотеки и журнала, честные причины.
@MainActor
struct WaveStationTests {
    static func row(_ id: String, _ title: String, _ artist: String = "Radiohead",
                    provider: Provider = .youtube) -> Candidate {
        RadioStationTests.row(id, title, artist, provider: provider)
    }

    static func page(_ rows: [Candidate], next: String? = nil) -> RadioPage {
        RadioPage(tracks: rows, continuation: next)
    }

    @Test func wavesOfSeveralSeedsAreInterleavedWithoutTheSeeds() async {
        let source = FakeRadioSource()
        let (s1, s2) = (Self.row("s1", "Liked"), Self.row("s2", "Recent"))
        let (a1, a2, b1, b2) = (Self.row("a1", "A1"), Self.row("a2", "A2"), Self.row("b1", "B1"), Self.row("b2", "B2"))
        source.state.withLock {
            $0.waves[.video("s1")] = Self.page([s1, a1, a2], next: "ta")
            $0.waves[.video("s2")] = Self.page([s2, b1, b2], next: "tb")
        }
        let station = RadioStation(source: source, continueSimilar: { false }, batchSize: 3)
        let wave = Wave(mode: .mix, seeds: [s1, s2])
        #expect(station.starting == nil)
        #expect(await station.start(.wave(wave)) == .tracks([a1, b1, a2]))
        #expect(station.starting == nil)
        #expect(station.mode == .station(title: "Моя волна"))
        #expect(station.seed == .wave(wave))
        #expect(source.calls == ["radio:v:s1", "radio:v:s2"])
        #expect(await station.refill(after: "end-1") == .tracks([b2]))      // остаток — без сети
    }

    @Test func refillTurnsPagesOfEachWaveThenOpensNextSeeds() async {
        let source = FakeRadioSource()
        let seeds = (1...4).map { Self.row("s\($0)", "Seed \($0)") }
        let rows = (1...4).map { Self.row("r\($0)", "Row \($0)") }
        source.state.withLock {
            $0.waves[.video("s1")] = Self.page([seeds[0], rows[0]], next: "t1")
            $0.waves[.video("s2")] = Self.page([seeds[1]])
            $0.waves[.video("s3")] = Self.page([seeds[2]])
            $0.pages["t1"] = Self.page([rows[1]])
            $0.waves[.video("s4")] = Self.page([seeds[3], rows[2], rows[3]])
        }
        let station = RadioStation(source: source, continueSimilar: { false }, batchSize: 5)
        #expect(await station.start(.wave(Wave(mode: .mix, seeds: seeds))) == .tracks([rows[0]]))
        #expect(source.calls == ["radio:v:s1", "radio:v:s2", "radio:v:s3"])  // три волны за раз
        #expect(await station.refill(after: "end-1") == .tracks([rows[1]]))  // продолжение волны s1
        #expect(await station.refill(after: "end-2") == .tracks([rows[2], rows[3]]))  // четвёртое семя
        #expect(source.calls.suffix(2) == ["more:t1", "radio:v:s4"])
        #expect(await station.refill(after: "end-3")
                == .failed("Радио остановилось: YouTube Music не предложил ничего нового"))
        #expect(station.seed == nil && station.mode == .queue)
    }

    @Test func favoritesPutOwnTracksEveryOtherAndNeverRepeat() async {
        let source = FakeRadioSource()
        let liked = Self.row("l1", "Liked One")
        let (a, b) = (Self.row("a", "A"), Self.row("b", "B"))
        let own = [Self.row("o1", "Own 1"), Self.row("o2", "Own 2"), Self.row("o3", "Own 3")]
        source.state.withLock { $0.waves[.video("l1")] = Self.page([liked, a, b]) }
        let station = RadioStation(source: source, continueSimilar: { false }, batchSize: 4)
        station.played(own[1])                                              // уже звучал в эту сессию
        let answer = await station.start(.wave(Wave(mode: .favorites, seeds: [liked], own: own)))
        #expect(answer == .tracks([own[0], a, own[2], b]))
        #expect(station.mode == .station(title: "Моя волна · Любимое"))
    }

    @Test func freshExcludesLibraryAndJournalByIdAndSong() async {
        let source = FakeRadioSource()
        let seed = Self.row("s", "Seed")
        let known = Self.row("k", "Karma Police")
        let sameSong = Self.row("k2", "Karma Police (Remastered)")         // та же песня другим видео
        let heard = Self.row("h", "Heard Before")
        let fresh = Self.row("f", "Fresh")
        source.state.withLock { $0.waves[.video("s")] = Self.page([seed, known, sameSong, heard, fresh]) }
        let station = RadioStation(source: source, continueSimilar: { false })
        let wave = Wave(mode: .fresh, seeds: [seed], excludedIDs: ["youtube:h"],
                        excludedSongs: [Wave.song(title: "Karma Police", artist: "Radiohead")])
        #expect(await station.start(.wave(wave)) == .tracks([fresh]))
        #expect(station.mode == .station(title: "Моя волна · Новое"))
    }

    @Test func honestReasonsAndPreviousStationStays() async {
        let source = FakeRadioSource()
        let station = RadioStation(source: source, continueSimilar: { false })
        #expect(await station.start(.wave(Wave(mode: .mix, seeds: [])))
                == .failed("Радио не включилось: не от чего оттолкнуться — поставь ♥ или послушай что-нибудь"))
        let own = Self.row("o", "Своя запись", provider: .fileImport)
        #expect(await station.start(.wave(Wave(mode: .mix, seeds: [own])))
                == .failed("Радио не включилось: лайкнутые и недавние треки не нашлись на YouTube Music"))
        #expect(source.calls == ["find:import:o"])
        #expect(station.mode == .queue && station.seed == nil)

        let seed = Self.row("seed", "Airbag")
        source.state.withLock { $0.waves[.video("seed")] = Self.page([seed, Self.row("a", "Let Down")]) }
        #expect(await station.start(.track(seed)) == .tracks([Self.row("a", "Let Down")]))
        #expect(station.seed?.badge == "радио · по «Airbag»")
        // Волна, где всё исключено, не включилась — станция по треку осталась.
        let wave = Wave(mode: .fresh, seeds: [seed], excludedIDs: ["youtube:a"])
        #expect(await station.start(.wave(wave)) == .failed("Радио не включилось: YouTube Music не предложил ничего нового"))
        #expect(station.mode == .station(title: "Радио по «Airbag»"))
    }
}
