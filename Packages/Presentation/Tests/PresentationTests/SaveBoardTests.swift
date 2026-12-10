import Foundation
import Synchronization
import Testing
import Core
import Downloader
import Sourcing
@testable import Presentation

/// Очередь загрузок для доски: каждый save отдаёт поток, которым управляет тест; журнал вызовов.
final class FakeDownloads: Sendable {
    private let state = Mutex<(calls: [String], streams: [String: AsyncStream<DownloadState>.Continuation])>(([], [:]))

    var calls: [String] { state.withLock { $0.calls } }

    var downloads: SaveBoard.Downloads {
        SaveBoard.Downloads(
            save: { [self] candidate, group in
                let (stream, continuation) = AsyncStream.makeStream(of: DownloadState.self)
                state.withLock {
                    $0.calls.append("save:\(candidate.providerID)" + (group.map { "@\($0)" } ?? ""))
                    $0.streams[candidate.providerID] = continuation
                }
                return stream
            },
            cancel: { [self] id in state.withLock { $0.calls.append("cancel:\(id)") } },
            cancelGroup: { [self] group in state.withLock { $0.calls.append("cancelGroup:\(group)") } },
            cancelAll: { [self] in state.withLock { $0.calls.append("cancelAll") } })
    }

    /// Состояние в поток трека (если его save уже вызван).
    func send(_ providerID: String, _ states: DownloadState..., finish: Bool = false) {
        let continuation = state.withLock { $0.streams[providerID] }
        for s in states { continuation?.yield(s) }
        if finish { continuation?.finish() }
    }

    func hasStream(_ providerID: String) -> Bool { state.withLock { $0.streams[providerID] != nil } }
}

/// Ждёт, пока условие на главном акторе не станет правдой (до 2 с).
@MainActor
func eventually(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<400 {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return condition()
}

func song(_ id: String, album: String? = "OK Computer") -> Candidate {
    Candidate(provider: .youtube, providerID: id, title: "Трек \(id)", artist: "Radiohead", album: album,
              durationSeconds: 200, thumbnailURL: nil)
}

@MainActor
struct SaveBoardTests {
    @Test func singleSaveShowsProgressThenDone() async {
        let fake = FakeDownloads()
        let board = SaveBoard(downloads: fake.downloads)
        let a = song("a")
        board.save(a)
        #expect(board.status(of: a) == .active(.queued))     // сразу, до ответа очереди
        #expect(board.active.map(\.id) == [a.id])
        #expect(await eventually { fake.hasStream("a") })
        #expect(fake.calls == ["save:a"])
        fake.send("a", .resolving, .downloading(received: 5, total: 10))
        #expect(await eventually { board.status(of: a) == .active(.downloading(received: 5, total: 10)) })
        fake.send("a", .packing, .done(trackID: "t1"), finish: true)
        #expect(await eventually { board.status(of: a) == .done })
        #expect(board.isSaved(a))
        #expect(board.active.isEmpty)
    }

    @Test func secondTapWhileActiveIsIgnored() async {
        let fake = FakeDownloads()
        let board = SaveBoard(downloads: fake.downloads)
        board.save(song("a"))
        board.save(song("a"))
        #expect(await eventually { fake.hasStream("a") })
        try? await Task.sleep(for: .milliseconds(30))
        #expect(fake.calls == ["save:a"])
    }

    @Test func failureIsRussianAndStreamWithoutAnEndIsInterrupted() async {
        let fake = FakeDownloads()
        let board = SaveBoard(downloads: fake.downloads)
        board.save(song("a"))
        board.save(song("b"))
        #expect(await eventually { fake.hasStream("a") && fake.hasStream("b") })
        fake.send("a", .resolving, .failed(.network), finish: true)
        fake.send("b", .resolving, finish: true)
        #expect(await eventually { board.status(of: song("a")) == .failed("YouTube не отвечает — проверь сеть или VPN") })
        #expect(await eventually { board.status(of: song("b")) == .failed(SaveStatus.interruptedMessage) })
        #expect(board.active.isEmpty)
    }

    /// «Скачать альбом»: всё сразу «в очереди», в очередь — по порядку треклиста; скачанные и идущие не ставятся.
    @Test func saveAllQueuesInOrderAndSkipsSavedAndRunning() async {
        let fake = FakeDownloads()
        let board = SaveBoard(downloads: fake.downloads)
        board.savedKeys = [song("saved").id]
        board.save(song("running"))
        board.saveAll([song("1"), song("saved"), song("2"), song("running"), song("3")], group: "MPREb_ok")
        #expect([song("1"), song("2"), song("3")].allSatisfy { board.status(of: $0) == .active(.queued) })
        #expect(board.status(of: song("saved")) == nil)
        #expect(await eventually { fake.calls.count == 4 })
        // Одиночный ⤓ и очередь группы стартуют параллельными задачами — между ними порядок не задан;
        // порядок треклиста внутри группы — задан.
        #expect(fake.calls.filter { $0.hasPrefix("save:running") } == ["save:running"])
        #expect(fake.calls.filter { $0.hasSuffix("@MPREb_ok") } == ["save:1@MPREb_ok", "save:2@MPREb_ok", "save:3@MPREb_ok"])
        #expect(board.isActive(group: "MPREb_ok"))
    }

    /// «Остановить» трек: сразу «Остановлено», очередь просит отмену; поздние состояния старой загрузки
    /// строку не трогают.
    @Test func stopShowsStoppedAtOnceAndIgnoresLateStates() async {
        let fake = FakeDownloads()
        let board = SaveBoard(downloads: fake.downloads)
        let a = song("a")
        board.save(a)
        #expect(await eventually { fake.hasStream("a") })
        fake.send("a", .downloading(received: 1, total: 10))
        board.stop(a)
        #expect(board.status(of: a) == .stopped)
        #expect(board.active.isEmpty)
        #expect(await eventually { fake.calls.contains("cancel:\(a.id)") })
        fake.send("a", .downloading(received: 2, total: 10), .cancelled, finish: true)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(board.status(of: a) == .stopped)
        #expect(!board.isSaved(a))
    }

    /// Повтор после остановки — новая загрузка; поздний итог старой её не перебивает.
    @Test func saveAgainAfterStop() async {
        let fake = FakeDownloads()
        let board = SaveBoard(downloads: fake.downloads)
        let a = song("a")
        board.save(a)
        #expect(await eventually { fake.hasStream("a") })
        board.stop(a)
        board.save(a)
        #expect(board.status(of: a) == .active(.queued))
        #expect(await eventually { fake.calls.filter { $0 == "save:a" }.count == 2 })
        fake.send("a", .resolving)
        #expect(await eventually { board.status(of: a) == .active(.resolving) })
    }

    /// «Остановить» альбом: все его треки, и ждущие, и идущие; чужие загрузки идут дальше; скачанные остаются.
    @Test func stopGroupStopsOnlyItsTracks() async {
        let fake = FakeDownloads()
        let board = SaveBoard(downloads: fake.downloads)
        board.save(song("single"))
        board.saveAll([song("1"), song("2")], group: "MPREb_ok")
        #expect(await eventually { fake.calls.count == 3 })
        fake.send("1", .done(trackID: "t1"), finish: true)
        #expect(await eventually { board.status(of: song("1")) == .done })
        board.stop(group: "MPREb_ok")
        #expect(board.status(of: song("1")) == .done)
        #expect(board.status(of: song("2")) == .stopped)
        #expect(board.status(of: song("single")) == .active(.queued))
        #expect(!board.isActive(group: "MPREb_ok"))
        // cancelGroup и cancel(id) уходят в очередь одной задачей, друг за другом — ждём оба.
        #expect(await eventually { fake.calls.contains("cancelGroup:MPREb_ok") && fake.calls.contains("cancel:\(song("2").id)") })
        #expect(!fake.calls.contains("cancel:\(song("single").id)"))
    }

    /// Трек остановили, пока «Скачать всё» ещё ставило очередь: он не ставится вовсе.
    @Test func stoppedBeforeEnqueueIsNotEnqueued() async {
        let fake = FakeDownloads()
        let board = SaveBoard(downloads: fake.downloads)
        board.saveAll([song("1"), song("2"), song("3")], group: "artist")
        board.stop(song("3"))
        #expect(await eventually { fake.calls.count >= 2 })
        try? await Task.sleep(for: .milliseconds(30))
        #expect(!fake.calls.contains("save:3@artist"))
    }

    @Test func stopAll() async {
        let fake = FakeDownloads()
        let board = SaveBoard(downloads: fake.downloads)
        board.save(song("a"))
        board.saveAll([song("1")], group: "g")
        board.stopAll()
        #expect(board.active.isEmpty)
        #expect(board.status(of: song("a")) == .stopped && board.status(of: song("1")) == .stopped)
        #expect(await eventually { fake.calls.contains("cancelAll") })
    }

    /// Удалили трек — отметка «скачан» от прошлого сохранения больше не правда.
    @Test func forgetClearsTheStatus() async {
        let fake = FakeDownloads()
        let board = SaveBoard(downloads: fake.downloads)
        let a = song("a")
        board.save(a)
        #expect(await eventually { fake.hasStream("a") })
        fake.send("a", .done(trackID: "t"), finish: true)
        #expect(await eventually { board.isSaved(a) })
        board.forget(a.id)
        #expect(!board.isSaved(a))
        #expect(board.status(of: a) == nil)
    }

    /// Строка подписывается только на свою запись: entry одна и та же для id.
    @Test func entryIsStablePerCandidate() {
        let board = SaveBoard(downloads: FakeDownloads().downloads)
        #expect(board.entry(for: "youtube:a") === board.entry(for: "youtube:a"))
        #expect(board.entry(for: "youtube:a") !== board.entry(for: "youtube:b"))
    }

    @Test func statusFromDownloadState() {
        #expect(SaveStatus(.cancelled) == .stopped)
        #expect(SaveStatus(.failed(.noSpace)) == .failed("Не хватает места на iPhone"))
        #expect(SaveStatus(.done(trackID: "x")) == .done)
        #expect(SaveStatus(.packing) == .active(.packing))
        #expect(Formatting.stage(.cancelled) == "остановлено")
    }
}

/// Слушать без сохранения: побеждает последнее нажатие, отмена — не ошибка, причина по-русски.
@MainActor
struct ListeningTests {
    final class Player: Sendable {
        let played = Mutex<[String]>([])
        var all: [String] { played.withLock { $0 } }
    }

    nonisolated static func stream(_ id: String) -> PlayableStream {
        PlayableStream(url: URL(string: "https://rr1.googlevideo.com/\(id)")!, durationSeconds: 200)
    }

    func listening(delays: [String: Double], errors: [String: Error] = [:], player: Player) -> Listening {
        Listening(resolve: { candidate in
            try await Task.sleep(for: .seconds(delays[candidate.providerID] ?? 0))
            if let error = errors[candidate.providerID] { throw error }
            return Self.stream(candidate.providerID)
        }, play: { candidate, _ in
            player.played.withLock { $0.append(candidate.providerID) }
            return true
        })
    }

    @Test func latestTapWins() async {
        let player = Player()
        let model = listening(delays: ["slow": 0.3, "fast": 0.01], player: player)
        model.listen(song("slow"))
        #expect(model.pending?.providerID == "slow")
        model.listen(song("fast"))
        #expect(model.pending?.providerID == "fast")
        #expect(await eventually { model.current?.providerID == "fast" })
        try? await Task.sleep(for: .milliseconds(400))
        #expect(player.all == ["fast"])
        #expect(model.pending == nil)
        #expect(model.errors.isEmpty)
    }

    @Test func secondTapOnThePendingRowDoesNothing() async {
        let player = Player()
        let counter = Mutex(0)
        let model = Listening(resolve: { candidate in
            counter.withLock { $0 += 1 }
            try await Task.sleep(for: .milliseconds(50))
            return Self.stream(candidate.providerID)
        }, play: { candidate, _ in
            player.played.withLock { $0.append(candidate.providerID) }
            return true
        })
        model.listen(song("a"))
        model.listen(song("a"))
        #expect(await eventually { player.all == ["a"] })
        #expect(counter.withLock { $0 } == 1)
    }

    @Test func failureIsShownOnItsRowAndClearedByTheNextTap() async {
        let player = Player()
        let model = listening(delays: [:], errors: ["a": URLError(.notConnectedToInternet)], player: player)
        model.listen(song("a"))
        #expect(await eventually { model.error(for: song("a")) == "Нет сети" })
        #expect(model.pending == nil)
        model.listen(song("b"))
        #expect(model.error(for: song("a")) == nil)
        #expect(await eventually { player.all == ["b"] })
    }

    /// Новый текст в поиске — новые строки: прежние причины «не включился» убираются.
    @Test func clearErrorsDropsOldReasons() async {
        let player = Player()
        let model = listening(delays: [:], errors: ["a": URLError(.notConnectedToInternet)], player: player)
        model.listen(song("a"))
        #expect(await eventually { model.error(for: song("a")) == "Нет сети" })
        model.clearErrors()
        #expect(model.errors.isEmpty)
        #expect(model.error(for: song("a")) == nil)
    }

    @Test func cancelStopsThePendingStreamSilently() async {
        let player = Player()
        let model = listening(delays: ["a": 0.2], player: player)
        model.listen(song("a"))
        model.cancel()
        #expect(model.pending == nil)
        try? await Task.sleep(for: .milliseconds(300))
        #expect(player.all.isEmpty)
        #expect(model.errors.isEmpty)
    }

    /// План 19: файл строки целиком в хранилище байтов — играет оттуда без resolve (офлайн тоже); целиком нет —
    /// обычный путь, и без сети — честная причина; запись не заиграла — тоже обычный путь.
    @Test func wholeStoredFilePlaysWithoutResolve() async {
        let resolves = Mutex<[String]>([])
        let fromStore = Mutex<[String]>([])
        let player = Player()
        let model = Listening(resolve: { candidate in
            resolves.withLock { $0.append(candidate.providerID) }
            throw URLError(.notConnectedToInternet)                 // сети нет
        }, play: { candidate, _ in
            player.played.withLock { $0.append(candidate.providerID) }
            return true
        }, stored: { candidate in
            guard candidate.providerID != "none" else { return nil }
            return {
                fromStore.withLock { $0.append(candidate.providerID) }
                return candidate.providerID == "whole"               // «broken» — запись не заиграла
            }
        })
        model.listen(song("whole"))
        #expect(await eventually { fromStore.withLock { $0 } == ["whole"] && model.pending == nil })
        #expect(model.current?.providerID == "whole" && model.errors.isEmpty)
        #expect(resolves.withLock { $0 }.isEmpty && player.all.isEmpty)

        model.listen(song("none"))
        #expect(await eventually { model.error(for: song("none")) == "Нет сети" })
        #expect(resolves.withLock { $0 } == ["none"] && model.pending == nil)

        model.listen(song("broken"))
        #expect(await eventually { model.error(for: song("broken")) == "Нет сети" })
        #expect(fromStore.withLock { $0 } == ["whole", "broken"] && resolves.withLock { $0 } == ["none", "broken"])
    }

    /// Ссылка из кэша, которая не заиграла (403 после смены IP, срок вышел): забыть и один раз добыть заново.
    final class Retry: Sendable {
        let resolves = Mutex(0)
        let forgotten = Mutex<[String]>([])
        let played = Mutex<[Int]>([])
        var playedAttempts: [Int] { played.withLock { $0 } }
    }

    /// Попытка N — ссылка `…/<id>/N`; `cached(N)` — из кэша ли она, `plays(N)` — заиграла ли.
    func retrying(cached: @escaping @Sendable (Int) -> Bool, plays: @escaping @Sendable (Int) -> Bool,
                  probe: Retry) -> Listening {
        Listening(resolve: { candidate in
            let attempt = probe.resolves.withLock { count in count += 1; return count }
            var stream = PlayableStream(url: URL(string: "https://rr1.googlevideo.com/\(candidate.providerID)/\(attempt)")!,
                                        durationSeconds: 200)
            stream.fromCache = cached(attempt)
            return stream
        }, forget: { candidate in
            probe.forgotten.withLock { $0.append(candidate.providerID) }
        }, play: { _, stream in
            let attempt = Int(stream.url.lastPathComponent)!
            probe.played.withLock { $0.append(attempt) }
            return plays(attempt)
        })
    }

    @Test func aCachedLinkThatDidNotPlayIsForgottenAndResolvedAgain() async {
        let probe = Retry()
        let model = retrying(cached: { $0 == 1 }, plays: { $0 == 2 }, probe: probe)
        model.listen(song("a"))
        #expect(await eventually { probe.playedAttempts == [1, 2] })
        #expect(probe.forgotten.withLock { $0 } == ["a"])
        #expect(probe.resolves.withLock { $0 } == 2)
        #expect(model.current?.providerID == "a")
        #expect(model.errors.isEmpty)
    }

    @Test func aFreshLinkThatDidNotPlayIsNotResolvedAgain() async {
        let probe = Retry()
        let model = retrying(cached: { _ in false }, plays: { _ in false }, probe: probe)
        model.listen(song("a"))
        #expect(await eventually { probe.playedAttempts == [1] })
        try? await Task.sleep(for: .milliseconds(100))
        #expect(probe.resolves.withLock { $0 } == 1)
        #expect(probe.forgotten.withLock { $0 }.isEmpty)
    }

    @Test func aCachedLinkIsResolvedAgainOnlyOnce() async {
        let probe = Retry()
        let model = retrying(cached: { _ in true }, plays: { _ in false }, probe: probe)
        model.listen(song("a"))
        #expect(await eventually { probe.playedAttempts == [1, 2] })
        try? await Task.sleep(for: .milliseconds(100))
        #expect(probe.playedAttempts == [1, 2])
        #expect(probe.forgotten.withLock { $0 } == ["a"])
    }

    @Test func describeUsesTheSaveWords() {
        #expect(Listening.describe(URLError(.notConnectedToInternet)) == "Нет сети")
        #expect(Listening.describe(URLError(.timedOut)) == "YouTube не отвечает — проверь сеть или VPN")
        #expect(Listening.describe(SourceError.youtubeNoAudioStream) == "У этой песни нет подходящей звуковой дорожки")
    }
}
