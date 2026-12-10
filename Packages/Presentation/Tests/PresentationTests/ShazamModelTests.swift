import Foundation
import Synchronization
import Testing
import Core
import Library
import Shazam
import Sourcing
@testable import Presentation

/// «Распознать»: микрофон → попытки → карточка и «Распознанное»; звук возвращается ровно один раз на каждое
/// «Распознать» (совпадение, ошибка, отмена); строка YouTube Music — по названию и исполнителю.
@MainActor @Suite(.serialized, .cleansTemp)
struct ShazamModelTests {
    /// Подставной мир: разрешение, аудиосессия, микрофон (поток, который держит Rig), сервис, поиск, обложки.
    final class Rig: Sendable {
        struct State {
            var log: [String] = []
            var answered = 0
            var queries: [String] = []
            var continuation: AsyncThrowingStream<[Int16], Error>.Continuation?
        }

        let state = Mutex(State())
        let allowed: Bool
        let permissionDelay: Duration
        let beginError: ShazamError?
        /// Сколько секунд звука микрофон отдаёт сразу; дальше молчит, пока не остановят.
        let upFront: Double
        let answers: [Result<ShazamOutcome, ShazamError>]
        /// Ответ сервиса ждёт столько (для отмены «пока спрашиваем»).
        let answerDelay: Duration
        let songs: [Candidate]?
        let cover: URL?

        init(allowed: Bool = true, permissionDelay: Duration = .zero, beginError: ShazamError? = nil,
             upFront: Double = 12, answers: [Result<ShazamOutcome, ShazamError>] = [],
             answerDelay: Duration = .zero, songs: [Candidate]? = [], cover: URL? = nil) {
            self.allowed = allowed
            self.permissionDelay = permissionDelay
            self.beginError = beginError
            self.upFront = upFront
            self.answers = answers
            self.answerDelay = answerDelay
            self.songs = songs
            self.cover = cover
        }

        var log: [String] { state.withLock { $0.log } }
        var queries: [String] { state.withLock { $0.queries } }
        func count(_ step: String) -> Int { log.filter { $0 == step }.count }
        private func note(_ step: String) { state.withLock { $0.log.append(step) } }

        var dependencies: ShazamModel.Dependencies {
            ShazamModel.Dependencies(
                permission: {
                    self.note("permission")
                    if self.permissionDelay > .zero { try? await Task.sleep(for: self.permissionDelay) }
                    return self.allowed
                },
                begin: {
                    self.note("begin")
                    if let error = self.beginError { throw error }
                },
                end: { self.note("end") },
                capture: { maxSeconds in
                    self.note("capture")
                    let (stream, continuation) = AsyncThrowingStream<[Int16], Error>.makeStream()
                    self.state.withLock { $0.continuation = continuation }
                    for _ in 0..<Int(min(self.upFront, maxSeconds) * 10) {
                        continuation.yield([Int16](repeating: 1, count: 1600))
                    }
                    return stream
                },
                stopCapture: {
                    self.note("stop")
                    self.state.withLock { $0.continuation?.finish() }
                },
                level: { 0.5 },
                recognize: { _ in
                    let index = self.state.withLock { state in
                        state.log.append("ask")
                        defer { state.answered += 1 }
                        return state.answered
                    }
                    if self.answerDelay > .zero { try await Task.sleep(for: self.answerDelay) }
                    guard index < self.answers.count else { return .noMatch(retryMs: nil) }
                    return try self.answers[index].get()
                },
                searchSongs: { query in
                    self.state.withLock { $0.queries.append(query) }
                    return self.songs
                },
                findCover: { _, _ in self.cover },
                sign: { samples in ShazamSignature(sampleCount: samples.count) })
        }
    }

    static let cover = URL(string: "https://is1-ssl.mzstatic.com/image/thumb/cover/400x400cc.jpg")!

    static func luckyMatch(cover: URL? = cover) -> ShazamMatch {
        ShazamMatch(title: "Get Lucky (feat. Pharrell Williams & Nile Rodgers)", artist: "Daft Punk",
                    album: "Random Access Memories", year: 2013, coverURL: cover, isrc: "USQX91300108",
                    key: "123", offsetSeconds: 40)
    }

    static func track(_ id: String, _ title: String, _ artist: String, credits: [ArtistCredit] = []) -> Candidate {
        Candidate(provider: .youtube, providerID: id, title: title, artist: artist, album: nil, durationSeconds: 248,
                  thumbnailURL: nil, artists: credits)
    }

    static let lucky = track("lucky", "Get Lucky (feat. Pharrell Williams and Nile Rodgers)", "Daft Punk",
                             credits: [ArtistCredit(name: "Daft Punk", browseID: "UC_daft")])

    static func model(_ rig: Rig) throws -> (ShazamModel, LibraryStore) {
        let store = try LibraryStore(paths: StoragePaths(root: TempFiles.url("shazam-model")))
        return (ShazamModel(store: store, dependencies: rig.dependencies), store)
    }

    static func result(_ model: ShazamModel) -> ShazamModel.Result? {
        if case .result(let result) = model.phase { result } else { nil }
    }

    // MARK: - Распознать

    @Test func matchGoesToHistoryAndFindsItsTrack() async throws {
        let rig = Rig(answers: [.success(.noMatch(retryMs: nil)), .success(.match(Self.luckyMatch()))],
                      songs: [Self.track("other", "Lose Yourself to Dance", "Daft Punk"), Self.lucky])
        let (model, store) = try Self.model(rig)
        model.start()
        #expect(model.phase == .listening)
        #expect(model.isBusy)
        await model.settle()

        let result = try #require(Self.result(model))
        #expect(result.song.title == "Get Lucky (feat. Pharrell Williams & Nile Rodgers)")
        #expect(result.song.id > 0)
        #expect(!model.isBusy)
        #expect(rig.log == ["permission", "begin", "capture", "ask", "ask", "stop", "end"])
        #expect(await eventually { Self.result(model)?.lookup == .found(Self.lucky) })
        #expect(rig.queries == ["Daft Punk Get Lucky (feat. Pharrell Williams & Nile Rodgers)"])

        let saved = try #require(try store.recognizedSongs().first)
        #expect(saved.isrc == "USQX91300108")
        #expect(saved.coverURL == Self.cover)
        for _ in 0..<200 where try store.recognizedSongs().first?.itemID == nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(try store.recognizedSongs().first?.itemID == "youtube:lucky")
    }

    @Test func nothingHeardShowsTheReasonAndRestoresSoundOnce() async throws {
        let rig = Rig()
        let (model, store) = try Self.model(rig)
        model.start()
        await model.settle()
        #expect(model.phase == .failed("Не узнал — попробуй ближе к звуку"))
        #expect(rig.count("ask") == 3)
        #expect(rig.count("end") == 1)
        #expect(try store.recognizedSongs().isEmpty)
    }

    @Test func offlineStopsAtTheFirstAttempt() async throws {
        let rig = Rig(answers: [.failure(.offline)])
        let (model, _) = try Self.model(rig)
        model.start()
        await model.settle()
        #expect(model.phase == .failed("Нет сети"))
        #expect(rig.count("ask") == 1)
        #expect(rig.log.suffix(2) == ["stop", "end"])
    }

    @Test func deniedMicrophoneNeverTouchesTheSession() async throws {
        let rig = Rig(allowed: false)
        let (model, _) = try Self.model(rig)
        model.start()
        await model.settle()
        #expect(model.phase == .failed(ShazamError.micDenied.message))
        #expect(model.micDenied)
        #expect(rig.log == ["permission"])

        // Новое «Распознать» снимает «Открыть Настройки», пока ответ не выяснится заново.
        model.start()
        #expect(!model.micDenied)
        await model.settle()
        #expect(model.micDenied)
    }

    @Test func failedBeginStillRestoresWhatItTouched() async throws {
        let rig = Rig(beginError: .micFailed("сессия"))
        let (model, _) = try Self.model(rig)
        model.start()
        await model.settle()
        #expect(model.phase == .failed(ShazamError.micFailed("сессия").message))
        #expect(rig.log == ["permission", "begin", "stop", "end"])
    }

    @Test func cancelWhileListeningClosesAtOnceAndRestoresOnce() async throws {
        let rig = Rig(upFront: 2)
        let (model, store) = try Self.model(rig)
        model.start()
        #expect(await eventually { model.heardSeconds >= 2 })
        model.cancel()
        #expect(model.phase == .idle)
        await model.settle()
        #expect(model.phase == .idle)
        #expect(rig.count("ask") == 0)
        #expect(rig.count("end") == 1)
        #expect(try store.recognizedSongs().isEmpty)
    }

    @Test func cancelWhileAskingDropsTheAnswer() async throws {
        let rig = Rig(answers: [.success(.match(Self.luckyMatch()))], answerDelay: .seconds(30))
        let (model, store) = try Self.model(rig)
        model.start()
        #expect(await eventually { model.attempt == 1 })
        model.cancel()
        await model.settle()
        #expect(model.phase == .idle)
        #expect(rig.count("end") == 1)
        #expect(try store.recognizedSongs().isEmpty)
    }

    @Test func cancelBeforePermissionAnswerSkipsTheSession() async throws {
        let rig = Rig(permissionDelay: .milliseconds(200))
        let (model, _) = try Self.model(rig)
        model.start()
        #expect(await eventually { rig.count("permission") == 1 })
        model.cancel()
        await model.settle()
        #expect(model.phase == .idle)
        #expect(rig.log == ["permission"])
    }

    @Test func restartRightAfterCancelWaitsForTheSoundToReturn() async throws {
        let rig = Rig(upFront: 1)
        let (model, _) = try Self.model(rig)
        model.start()
        #expect(await eventually { model.heardSeconds >= 1 })
        model.cancel()
        model.start()                                       // прошлое ещё возвращает звук
        #expect(model.phase == .listening)
        #expect(await eventually { rig.count("begin") == 2 })
        let log = rig.log
        let firstEnd = try #require(log.firstIndex(of: "end"))
        let secondBegin = try #require(log.lastIndex(of: "begin"))
        #expect(firstEnd < secondBegin)
        #expect(model.phase == .listening)                  // итог первого не тронул экран второго
        model.cancel()
        await model.settle()
        #expect(rig.count("begin") == 2)
        #expect(rig.count("end") == 2)
    }

    @Test func startWhileListeningIsIgnored() async throws {
        let rig = Rig(upFront: 1)
        let (model, _) = try Self.model(rig)
        model.start()
        model.start()
        #expect(await eventually { rig.count("capture") == 1 })
        model.cancel()
        await model.settle()
        #expect(rig.count("permission") == 1)
        #expect(rig.count("end") == 1)
    }

    // MARK: - Карточка

    @Test func closedCardStillRemembersItsTrackAndCover() async throws {
        let found = URL(string: "https://e-cdns-images.dzcdn.net/images/cover/lucky/500x500.jpg")!
        let rig = Rig(answers: [.success(.match(Self.luckyMatch(cover: nil)))], songs: [Self.lucky], cover: found)
        let (model, store) = try Self.model(rig)
        model.start()
        await model.settle()
        model.dismiss()                                     // «Готово» сразу, поиск ещё идёт
        #expect(model.phase == .idle)
        for _ in 0..<400 where try store.recognizedSongs().first.map({ $0.itemID == nil || $0.coverURL == nil }) ?? true {
            try await Task.sleep(for: .milliseconds(5))
        }
        let saved = try #require(try store.recognizedSongs().first)
        #expect(saved.itemID == "youtube:lucky")
        #expect(saved.coverURL == found)
        #expect(model.phase == .idle)                       // закрытая карточка не открылась снова
    }

    @Test func youTubeOffSaysSoAndKeepsNoTrack() async throws {
        let rig = Rig(answers: [.success(.match(Self.luckyMatch()))], songs: nil)
        let (model, store) = try Self.model(rig)
        model.start()
        await model.settle()
        #expect(await eventually { Self.result(model)?.lookup == .failed("YouTube Music выключен в «Источниках»") })
        #expect(try store.recognizedSongs().first?.itemID == nil)
    }

    @Test func notInTheResultsIsNotFoundNotAStranger() async throws {
        let rig = Rig(answers: [.success(.match(Self.luckyMatch()))],
                      songs: [Self.track("cover", "Get Lucky", "Some Cover Band")])
        let (model, _) = try Self.model(rig)
        model.start()
        await model.settle()
        #expect(await eventually { Self.result(model)?.lookup == .notFound })
    }

    @Test func missingCoverIsLookedUp() async throws {
        let found = URL(string: "https://e-cdns-images.dzcdn.net/images/cover/lucky/500x500.jpg")!
        let rig = Rig(answers: [.success(.match(Self.luckyMatch(cover: nil)))], cover: found)
        let (model, store) = try Self.model(rig)
        model.start()
        await model.settle()
        #expect(await eventually { Self.result(model)?.song.coverURL == found })
        for _ in 0..<200 where try store.recognizedSongs().first?.coverURL == nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(try store.recognizedSongs().first?.coverURL == found)
    }

    @Test func historyShowsDeletesAndIsIgnoredWhileListening() async throws {
        let rig = Rig(upFront: 1, songs: [Self.lucky])
        let (model, store) = try Self.model(rig)
        let observing = Task { await model.observeHistory() }
        defer { observing.cancel() }
        let old = try store.addRecognized(NewRecognizedSong(title: "Get Lucky", artist: "Daft Punk"))
        #expect(await eventually { model.history.map(\.id) == [old.id] })

        model.show(old)
        #expect(Self.result(model)?.song == old)
        #expect(await eventually { Self.result(model)?.lookup == .found(Self.lucky) })
        model.dismiss()
        #expect(model.phase == .idle)

        model.start()
        model.show(old)                                     // пока слушает — карточка не открывается
        #expect(model.phase == .listening)
        model.cancel()
        await model.settle()

        model.delete(old)
        #expect(model.history.isEmpty)
        for _ in 0..<200 where try !store.recognizedSongs().isEmpty {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(try store.recognizedSongs().isEmpty)
    }

    // MARK: - Строка YouTube Music

    @Test func bestTrackIgnoresFeaturingAndRemasterMarks() {
        let plain = Self.track("a", "Get Lucky", "Daft Punk")
        #expect(ShazamModel.bestTrack(title: "Get Lucky (feat. Pharrell Williams)", artist: "Daft Punk",
                                      among: [plain]) == plain)
        #expect(ShazamModel.bestTrack(title: "Get Lucky", artist: "Daft Punk", among: [Self.lucky]) == Self.lucky)
        let remaster = Self.track("r", "Never Gonna Give You Up", "Rick Astley")
        #expect(ShazamModel.bestTrack(title: "Never Gonna Give You Up (2022 Remaster)", artist: "Rick Astley",
                                      among: [remaster]) == remaster)
        #expect(ShazamModel.bestTrack(title: "Bohemian Rhapsody - Remastered 2011", artist: "Queen",
                                      among: [Self.track("q", "Bohemian Rhapsody", "Queen")])?.providerID == "q")
    }

    @Test func bestTrackPrefersExactTitleAndKeepsResultOrder() {
        let live = Self.track("live", "Get Lucky Live", "Daft Punk")
        let exact = Self.track("exact", "Get Lucky", "Daft Punk")
        #expect(ShazamModel.bestTrack(title: "Get Lucky", artist: "Daft Punk", among: [live, exact]) == exact)
        #expect(ShazamModel.bestTrack(title: "Get Lucky", artist: "Daft Punk", among: [live]) == live)
        let first = Self.track("1", "Кукушка", "Кино")
        let second = Self.track("2", "Кукушка", "Кино")
        #expect(ShazamModel.bestTrack(title: "Кукушка", artist: "Кино", among: [first, second]) == first)
    }

    @Test func bestTrackMatchesAnyOfSeveralArtists() {
        let credited = Self.track("c", "Stay", "The Kid LAROI",
                                  credits: [ArtistCredit(name: "The Kid LAROI"), ArtistCredit(name: "Justin Bieber")])
        #expect(ShazamModel.bestTrack(title: "Stay", artist: "The Kid LAROI & Justin Bieber",
                                      among: [credited]) == credited)
        #expect(ShazamModel.bestTrack(title: "Stay", artist: "Justin Bieber", among: [credited]) == credited)
        let joined = Self.track("j", "Ёлка", "Звери и Друзья")
        #expect(ShazamModel.bestTrack(title: "Елка", artist: "Звери", among: [joined]) == joined)
    }

    @Test func sameSongForCatalogCovers() {
        #expect(ShazamModel.isSameSong(title: "Get Lucky (feat. Pharrell Williams)", artist: "Daft Punk",
                                       as: "Get Lucky", by: "Daft Punk, Pharrell Williams & Nile Rodgers"))
        #expect(ShazamModel.isSameSong(title: "Get Lucky", artist: "Daft Punk", as: "Get Lucky (Radio Edit)",
                                       by: "Daft Punk"))
        #expect(!ShazamModel.isSameSong(title: "Get Lucky", artist: "Daft Punk", as: "Get Lucky", by: "Cover Band"))
        #expect(!ShazamModel.isSameSong(title: "Get Lucky", artist: "Daft Punk", as: "One More Time", by: "Daft Punk"))
    }

    @Test func bestTrackRefusesStrangers() {
        #expect(ShazamModel.bestTrack(title: "Get Lucky", artist: "Daft Punk",
                                      among: [Self.track("x", "Get Lucky", "Cover Band")]) == nil)
        #expect(ShazamModel.bestTrack(title: "Get Lucky", artist: "Daft Punk",
                                      among: [Self.track("y", "Lose Yourself to Dance", "Daft Punk")]) == nil)
        #expect(ShazamModel.bestTrack(title: "Get Lucky", artist: "Daft Punk", among: []) == nil)
        #expect(ShazamModel.bestTrack(title: "", artist: "Daft Punk", among: [Self.lucky]) == nil)
    }
}
