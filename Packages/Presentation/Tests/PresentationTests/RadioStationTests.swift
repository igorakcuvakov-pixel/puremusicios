import Foundation
import Synchronization
import Testing
import Core
import Sourcing
@testable import Presentation

/// Радио без сети: волны по семени, следующие страницы по токену, «тот же трек на YouTube» по id; журнал вызовов.
/// Строки YouTube «находятся» сами, без вызова, — как у YouTubeSource. delay — ответ ждёт (проверка `leave`).
final class FakeRadioSource: RadioSource {
    struct State {
        var waves: [RadioStart: RadioPage] = [:]
        var pages: [String: RadioPage] = [:]
        var twins: [String: Candidate] = [:]
        var failure: (any Error)?
        var delay: Duration?
        var calls: [String] = []
    }

    let state = Mutex(State())

    var calls: [String] { state.withLock { $0.calls } }

    func radio(_ start: RadioStart) async throws -> RadioPage {
        let label = switch start {
        case .video(let id): "radio:v:\(id)"
        case .playlist(let id): "radio:p:\(id)"
        }
        return try await answer(label) { $0.waves[start] }
    }

    func radioMore(_ continuation: String) async throws -> RadioPage {
        try await answer("more:\(continuation)") { $0.pages[continuation] }
    }

    func findTrack(like candidate: Candidate) async throws -> Candidate? {
        if candidate.provider == .youtube { return candidate }
        let delay = state.withLock { s in
            s.calls.append("find:\(candidate.id)")
            return s.delay
        }
        if let delay { try await Task.sleep(for: delay) }
        return try state.withLock { s in
            if let failure = s.failure { throw failure }
            return s.twins[candidate.id]
        }
    }

    private func answer(_ label: String, _ pick: (State) -> RadioPage?) async throws -> RadioPage {
        let delay = state.withLock { s in
            s.calls.append(label)
            return s.delay
        }
        if let delay { try await Task.sleep(for: delay) }
        return try state.withLock { s in
            if let failure = s.failure { throw failure }
            return pick(s) ?? RadioPage(tracks: [], continuation: nil)
        }
    }
}

/// Радио (план 14): станция от трека и исполнителя, «Продолжать похожим» по трём последним, без повторов за сессию,
/// честные причины по-русски.
@MainActor
struct RadioStationTests {
    static func row(_ id: String, _ title: String, _ artist: String = "Radiohead",
                    provider: Provider = .youtube) -> Candidate {
        Candidate(provider: provider, providerID: id, title: title, artist: artist, album: nil, durationSeconds: 240,
                  thumbnailURL: nil)
    }

    static func page(_ rows: [Candidate], next: String? = nil) -> RadioPage {
        RadioPage(tracks: rows, continuation: next)
    }

    @Test func trackStationSkipsTheSeedAndHandsOutBatches() async {
        let source = FakeRadioSource()
        let seed = Self.row("seed", "Airbag")
        let (a, b, c) = (Self.row("a", "Let Down"), Self.row("b", "Karma Police"), Self.row("c", "No Surprises"))
        source.state.withLock { $0.waves[.video("seed")] = Self.page([seed, a, b, c], next: "t1") }
        // «Продолжать похожим» выключено — явная станция всё равно продолжается (решение 6).
        let station = RadioStation(source: source, continueSimilar: { false }, batchSize: 2)
        #expect(await station.start(.track(seed)) == .tracks([a, b]))
        #expect(station.mode == .station(title: "Радио по «Airbag»"))
        #expect(source.calls == ["radio:v:seed"])
        #expect(!station.isLoading && station.failure == nil)
        #expect(await station.refill(after: "end-1") == .tracks([c]))     // остаток страницы — без сети
        #expect(await station.refill(after: "end-1") == .nothing)         // тот же конец — второй раз нет
        #expect(source.calls == ["radio:v:seed"])
    }

    @Test func stationTurnsPagesSkipsRepeatsAndEndsHonestly() async {
        let source = FakeRadioSource()
        let seed = Self.row("seed", "Airbag")
        let (a, b, d) = (Self.row("a", "Let Down"), Self.row("b", "Karma Police"), Self.row("d", "505", "Arctic Monkeys"))
        source.state.withLock {
            $0.waves[.video("seed")] = Self.page([seed, a], next: "t1")
            $0.pages["t1"] = Self.page([a, seed], next: "t2")                // одни повторы — следующая страница
            $0.pages["t2"] = Self.page([b, d])
        }
        let station = RadioStation(source: source, continueSimilar: { true })
        #expect(await station.start(.track(seed)) == .tracks([a]))
        #expect(await station.refill(after: "end-1") == .tracks([b, d]))
        #expect(source.calls == ["radio:v:seed", "more:t1", "more:t2"])
        let ended = "Радио остановилось: YouTube Music не предложил ничего нового"
        #expect(await station.refill(after: "end-2") == .failed(ended))
        #expect(station.mode == .queue)                                    // станция кончилась, очередь доиграет
        #expect(station.failure == ended)
        #expect(await station.refill(after: "end-2") == .nothing)          // этот конец не подхватывается
    }

    @Test func continueSimilarBlendsTheLastThreePlayed() async {
        let source = FakeRadioSource()
        let (x, y, z, w) = (Self.row("x", "X"), Self.row("y", "Y"), Self.row("z", "Z"), Self.row("w", "W"))
        let (a1, a2, b1, c1) = (Self.row("a1", "A1"), Self.row("a2", "A2"), Self.row("b1", "B1"), Self.row("c1", "C1"))
        source.state.withLock {
            $0.waves[.video("w")] = Self.page([w, a1, a2])
            $0.waves[.video("z")] = Self.page([z, b1])
            $0.waves[.video("y")] = Self.page([y, c1, a1])
        }
        let station = RadioStation(source: source, continueSimilar: { true })
        for played in [x, y, z, w] { station.played(played) }
        #expect(await station.refill(after: "end-1") == .tracks([a1, b1, c1, a2]))
        #expect(source.calls == ["radio:v:w", "radio:v:z", "radio:v:y"])   // новые первыми; x — четвёртый
        #expect(station.mode == .queue)
    }

    @Test func continueSimilarOffLeavesTheQueueAlone() async {
        let source = FakeRadioSource()
        let station = RadioStation(source: source, continueSimilar: { false })
        station.played(Self.row("x", "X"))
        #expect(await station.refill(after: "end-1") == .nothing)
        #expect(source.calls.isEmpty)
    }

    @Test func continueSimilarWaitsUntilSomethingPlayed() async {
        let source = FakeRadioSource()
        let (x, a) = (Self.row("x", "X"), Self.row("a", "A"))
        source.state.withLock { $0.waves[.video("x")] = Self.page([x, a]) }
        let station = RadioStation(source: source, continueSimilar: { true })
        #expect(await station.refill(after: "end-1") == .nothing)          // семян нет — ждём, конец не отмечен
        station.played(x)
        #expect(await station.refill(after: "end-1") == .tracks([a]))
        // Последние — не с YouTube и там не нашлись: честная причина.
        let fresh = RadioStation(source: source, continueSimilar: { true })
        fresh.played(Self.row("f1", "Своя запись", provider: .fileImport))
        #expect(await fresh.refill(after: "end-1")
                == .failed("Продолжить похожим не вышло: последние треки не нашлись на YouTube Music"))
    }

    @Test func heldEndIsNotContinued() async {
        let source = FakeRadioSource()
        let (x, a) = (Self.row("x", "X"), Self.row("a", "A"))
        source.state.withLock { $0.waves[.video("x")] = Self.page([x, a]) }
        let station = RadioStation(source: source, continueSimilar: { true })
        station.played(x)
        station.hold(endKey: "end-1")                                      // «Выключить радио» на этом конце
        #expect(await station.refill(after: "end-1") == .nothing)
        #expect(source.calls.isEmpty)
        #expect(await station.refill(after: "end-2") == .tracks([a]))
    }

    @Test func nothingPlayedComesBackInASession() async {
        let source = FakeRadioSource()
        let seed = Self.row("seed", "Airbag")
        let letDown = Self.row("ld1", "Let Down")
        let remaster = Self.row("ld2", "Let Down (Remastered 2009)")       // та же песня другим видео
        let other = Self.row("ld3", "Let Down", "Letdown.")                 // другой исполнитель — другая песня
        source.state.withLock { $0.waves[.video("seed")] = Self.page([seed, letDown, remaster, other]) }
        let station = RadioStation(source: source, continueSimilar: { true })
        station.played(letDown)
        #expect(await station.start(.track(seed)) == .tracks([other]))
    }

    @Test func seedFromAnotherSourceIsFoundOnYouTube() async {
        let source = FakeRadioSource()
        let jamendo = Self.row("1234", "Let Down", provider: .jamendo)
        let twin = Self.row("ZVgHPSyEIqk", "Let Down")
        let next = Self.row("n", "Exit Music")
        source.state.withLock {
            $0.twins[jamendo.id] = twin
            $0.waves[.video("ZVgHPSyEIqk")] = Self.page([twin, next])
        }
        let station = RadioStation(source: source, continueSimilar: { true })
        #expect(await station.start(.track(jamendo)) == .tracks([next]))
        #expect(source.calls == ["find:jamendo:1234", "radio:v:ZVgHPSyEIqk"])
        let missing = Self.row("999", "Своя запись", provider: .fileImport)
        #expect(await station.start(.track(missing)) == .failed("Радио не включилось: этого трека нет на YouTube Music"))
        #expect(station.mode == .station(title: "Радио по «Let Down»"))     // прежняя станция осталась
    }

    @Test func artistStationUsesTheRadioPlaylistOrTheTopTrack() async {
        let source = FakeRadioSource()
        let top = Self.row("top", "Группа крови", "Кино")
        let other = Self.row("o", "Кукушка", "Кино")
        source.state.withLock {
            $0.waves[.playlist("RDEMkino")] = Self.page([other, top])
            $0.waves[.video("top")] = Self.page([top, other])
        }
        var kino = ArtistPage(browseID: "UCL9NQ06h7I0CRUcGxPWMtkQ", name: "Кино", audience: nil, photoURL: nil,
                              topTracks: [top], albums: [], singles: [], radioPlaylistID: "RDEMkino")
        let station = RadioStation(source: source, continueSimilar: { true })
        #expect(await station.start(.artist(kino)) == .tracks([other, top]))  // первая строка волны тоже играет
        #expect(station.mode == .station(title: "Радио исполнителя «Кино»"))
        kino.radioPlaylistID = nil
        let fresh = RadioStation(source: source, continueSimilar: { true })
        #expect(await fresh.start(.artist(kino)) == .tracks([top, other]))
        kino.topTracks = []
        #expect(await fresh.start(.artist(kino))
                == .failed("Радио не включилось: у исполнителя нет радио на YouTube Music"))
        #expect(source.calls == ["radio:p:RDEMkino", "radio:v:top"])
    }

    @Test func networkFailuresReadInRussian() async {
        let source = FakeRadioSource()
        let (seed, a) = (Self.row("seed", "Airbag"), Self.row("a", "Let Down"))
        source.state.withLock { $0.waves[.video("seed")] = Self.page([seed, a], next: "t1") }
        let station = RadioStation(source: source, continueSimilar: { true })
        #expect(await station.start(.track(seed)) == .tracks([a]))
        station.played(seed)                                               // семя заиграло (connectRadio): оно же семя «похожего»
        source.state.withLock { $0.failure = URLError(.notConnectedToInternet) }
        #expect(await station.start(.track(Self.row("s2", "Creep"))) == .failed("Радио не включилось: нет сети"))
        #expect(station.mode == .station(title: "Радио по «Airbag»"))       // не включилось — прежняя осталась
        source.state.withLock { $0.failure = URLError(.timedOut) }
        #expect(await station.refill(after: "end-1")
                == .failed("Радио остановилось: YouTube не отвечает — проверь сеть или VPN"))
        #expect(station.mode == .queue && !station.isLoading)
        #expect(await station.refill(after: "end-2")
                == .failed("Продолжить похожим не вышло: YouTube не отвечает — проверь сеть или VPN"))
    }

    @Test func youTubeOffIsAnHonestReason() async {
        let source = FakeRadioSource()
        let station = RadioStation(source: source, continueSimilar: { true }, youtubeEnabled: { false })
        #expect(await station.start(.track(Self.row("seed", "Airbag")))
                == .failed("Радио не включилось: YouTube Music выключен — включи его в Настройках"))
        #expect(source.calls.isEmpty)
    }

    @Test func leaveDropsTheAnswerInFlight() async {
        let source = FakeRadioSource()
        let seed = Self.row("seed", "Airbag")
        source.state.withLock {
            $0.waves[.video("seed")] = Self.page([seed, Self.row("a", "Let Down")])
            $0.delay = .milliseconds(200)
        }
        let station = RadioStation(source: source, continueSimilar: { true })
        let pending = Task { await station.start(.track(seed)) }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(station.isLoading)
        #expect(station.starting == .track(seed))
        station.leave()                                                    // выбрали другое, пока волна грузилась
        #expect(await pending.value == .nothing)
        #expect(station.mode == .queue && station.failure == nil && !station.isLoading)
        #expect(station.starting == nil && station.seed == nil)
    }
}
