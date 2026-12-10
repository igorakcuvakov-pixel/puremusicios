import Foundation
import Synchronization
import Testing
import Core
import Downloader
import Library
import Sourcing
@testable import Presentation

/// Очередь «ровно этот кандидат» для доски: записывает вызовы, ход отдаёт тест.
final class FakeExact: Sendable {
    private let state = Mutex<(calls: [String], streams: [String: AsyncStream<DownloadState>.Continuation])>(([], [:]))

    var calls: [String] { state.withLock { $0.calls } }

    var downloads: SaveBoard.Downloads {
        SaveBoard.Downloads(
            save: { [self] candidate, _ in
                state.withLock { $0.calls.append("save:\(candidate.id)") }
                return AsyncStream { $0.finish() }
            },
            cancel: { [self] id in state.withLock { $0.calls.append("cancel:\(id)") } },
            cancelGroup: { _ in }, cancelAll: {},
            exact: { [self] candidate, trackID, anchor in
                let (stream, continuation) = AsyncStream.makeStream(of: DownloadState.self)
                state.withLock {
                    $0.calls.append("exact:\(candidate.id)>\(trackID ?? "new")@\(anchor ?? "-")|\(candidate.title)")
                    $0.streams[candidate.id] = continuation
                }
                return stream
            })
    }

    func send(_ id: String, _ states: DownloadState..., finish: Bool = false) {
        let continuation = state.withLock { $0.streams[id] }
        for s in states { continuation?.yield(s) }
        if finish { continuation?.finish() }
    }

    func hasStream(_ id: String) -> Bool { state.withLock { $0.streams[id] != nil } }
}

/// Лист «Скачать из другого источника…»: поиск, строки, «Скачать этот» — замена у скачанного, закрепление у ожидающего.
@MainActor
struct AltSourceModelTests {
    static let track = LibraryTrack(id: "t1", title: "Song (Clean)", artistName: "Artist", albumTitle: "Album",
                                    durationMs: 210_000, gainDB: 0, createdAt: "2026-12-01T10:00:00Z", provider: .yandex,
                                    providerID: "100", fileRelativePath: "Music/v1.caf", codec: .opus, kbps: 160,
                                    sizeBytes: 1, coverSHA256: "c", coverTintHex: nil)

    static func row(_ provider: Provider, _ id: String, _ title: String, seconds: Int = 210,
                    quality: SourceQuality? = .youtubeExpected, current: Bool = false) -> AltCandidate {
        let candidate = Candidate(provider: provider, providerID: id, title: title, artist: "Artist", album: nil,
                                  durationSeconds: seconds, thumbnailURL: URL(string: "https://example.invalid/\(id).jpg"))
        return AltCandidate(offer: SourceOffer(candidate: candidate, saveQuality: quality, streamQuality: quality),
                            badge: CensorMarks.badge(candidate), durationDelta: seconds - 210, score: 1,
                            isCurrent: current)
    }

    func make(_ subject: AltSubject = .saved(AltSourceModelTests.track), fake: FakeExact,
               results: AltResults? = nil, error: Error? = nil, existing: String? = nil,
               settled: Recorded = Recorded()) -> (AltSourceModel, SaveBoard) {
        let board = SaveBoard(downloads: fake.downloads)
        let answer = results ?? AltResults(current: nil, rows: [], failures: [], skipped: [])
        let model = AltSourceModel(
            subject: subject, board: board,
            search: { query, _ in
                settled.append("search:\(query)")
                if let error { throw error }
                return answer
            },
            existing: { _ in existing },
            stopPending: { pending in settled.append("stop:\(pending.sourceKey)") },
            settle: { pending, trackID in
                settled.append("settle:\(pending.sourceKey)>\(trackID)")
                return nil
            })
        return (model, board)
    }

    @Test func defaultQueryDropsCensorMarksAndResultsAreShown() async {
        let fake = FakeExact()
        let calls = Recorded()
        let results = AltResults(
            current: Self.row(.yandex, "100", "Song (Clean)", current: true),
            rows: [Self.row(.youtube, "a", "Song [Explicit]", seconds: 213)],
            failures: [AltSourceFailure(provider: .soundcloud, error: SourceAccessError.unreachable(.soundcloud)),
                       AltSourceFailure(provider: .archive, error: URLError(.notConnectedToInternet))],
            skipped: [.jamendo])
        let (model, _) = make(fake: fake, results: results, settled: calls)
        #expect(model.query == "Artist Song")
        model.search()
        #expect(model.phase == .searching)
        await model.waitForSearch()
        #expect(model.phase == .done)
        #expect(calls.all == ["search:Artist Song"])
        #expect(model.rows.map(\.id) == ["youtube:a"])
        #expect(model.currentBadge == .censored)
        #expect(model.failures == ["SoundCloud не отвечает — проверь сеть", "Internet Archive: Нет сети"])
        #expect(model.skippedNote?.hasPrefix("Не искал: Jamendo") == true)
        #expect(AltSourceModel.details(model.rows[0]) == "YouTube Music · Opus ≈ 137 · 3:33 (+0:03)")
    }

    @Test func searchFailureIsHonest() async {
        let (model, _) = make(fake: FakeExact(), error: SourceAccessError.allDisabled)
        model.search()
        await model.waitForSearch()
        #expect(model.phase == .failed("Поиск не вышел: Все источники выключены — включи хотя бы один в Настройках"))
    }

    @Test func deltaTextHasSignAndMinutes() {
        #expect(AltSourceModel.deltaText(3) == "+0:03")
        #expect(AltSourceModel.deltaText(-72) == "−1:12")
        #expect(AltSourceModel.deltaText(0) == "±0:00")
        #expect(AltSourceModel.details(Self.row(.jamendo, "j", "Song", quality: nil)) == "Jamendo · только слушать · 3:30 (±0:00)")
    }

    /// Строка «Сейчас»: источник, файл, длительность; лист узнаёт трек по его id, ожидающий — по ключу.
    @Test func currentRowDescribesTheTrack() {
        let (saved, _) = make(fake: FakeExact())
        #expect(saved.currentDetails.hasPrefix("Яндекс"))
        #expect(saved.currentDetails.hasSuffix("160 · 3:30"))
        #expect(saved.currentBadge == .censored)
        #expect(saved.subject.id == "t1")
        let pending = PendingTrack(provider: .yandex, providerID: "100", title: "Song", artistName: "Artist",
                                   albumTitle: nil, durationMs: 0, thumbnailURL: nil)
        let (waiting, _) = make(.pending(pending), fake: FakeExact())
        #expect(waiting.currentDetails.hasSuffix("ещё не скачан"))
        #expect(waiting.subject.id == "pending:yandex:100")
        #expect(waiting.currentBadge == nil)
    }

    /// Скачанный трек: «Скачать этот» — ровно этот источник с заменой звука; строка — под видом трека.
    @Test func downloadReplacesTheSavedTrack() async {
        let fake = FakeExact()
        let (model, board) = make(fake: fake)
        let row = Self.row(.youtube, "a", "Song [Explicit]")
        await model.download(row)
        #expect(await eventually { fake.hasStream("youtube:a") })
        #expect(fake.calls == ["exact:youtube:a>t1@-|Song (Clean)"])
        #expect(model.isBusy)
        #expect(!model.canDownload(Self.row(.soundcloud, "s", "Song")))   // пока идёт — другие ждут
        fake.send("youtube:a", .downloading(received: 1, total: 2))
        #expect(await eventually { model.status(of: row) == .active(.downloading(received: 1, total: 2)) })
        #expect(board.active.map(\.id) == ["youtube:a"])                  // видно в «Загрузках»
        fake.send("youtube:a", .done(trackID: "t1"), finish: true)
        #expect(await eventually { model.outcome == "Готово — теперь звук из источника «YouTube Music»" })
        #expect(model.succeeded)
        #expect(!model.isBusy)
    }

    @Test func failedDownloadSaysTheTrackIsUnchanged() async {
        let fake = FakeExact()
        let (model, _) = make(fake: fake)
        let row = Self.row(.youtube, "a", "Song")
        await model.download(row)
        #expect(await eventually { fake.hasStream("youtube:a") })
        fake.send("youtube:a", .failed(.network), finish: true)
        #expect(await eventually { model.outcome == "Не вышло, трек как был: YouTube не отвечает — проверь сеть или VPN" })
        #expect(!model.succeeded)
    }

    /// Версия уже лежит отдельным треком — не начинаем; текущий источник и «только слушать» не качаются.
    @Test func refusalsDoNotStartAnything() async {
        let fake = FakeExact()
        let (model, _) = make(fake: fake, existing: "other-track")
        await model.download(Self.row(.youtube, "a", "Song"))
        #expect(model.refusal == "Эта версия уже есть в библиотеке отдельным треком — удали её или выбери другую")
        #expect(!model.canDownload(Self.row(.yandex, "100", "Song", current: true)))
        #expect(!model.canDownload(Self.row(.jamendo, "j", "Song", quality: nil)))
        try? await Task.sleep(for: .milliseconds(30))
        #expect(fake.calls.isEmpty)
    }

    /// Ожидающий: его загрузка останавливается, выбранное качается новым треком, ожидающий закрепляется за ним.
    @Test func pendingIsStoppedSavedAndSettled() async {
        let fake = FakeExact()
        let calls = Recorded()
        let pending = PendingTrack(provider: .yandex, providerID: "100", title: "Song", artistName: "Artist",
                                   albumTitle: nil, durationMs: 210_000,
                                   thumbnailURL: URL(string: "https://avatars.yandex.net/x/400x400"))
        let (model, _) = make(.pending(pending), fake: fake, settled: calls)
        await model.download(Self.row(.youtube, "a", "Song (Official Video)"))
        #expect(await eventually { fake.hasStream("youtube:a") })
        #expect(fake.calls == ["exact:youtube:a>new@yandex:100|Song"])
        fake.send("youtube:a", .done(trackID: "t9"), finish: true)
        #expect(await eventually { model.outcome != nil })
        #expect(calls.all == ["stop:yandex:100", "settle:yandex:100>t9"])
    }
}

/// Потокобезопасный журнал строк для замыканий.
final class Recorded: Sendable {
    private let items = Mutex<[String]>([])
    func append(_ item: String) { items.withLock { $0.append(item) } }
    var all: [String] { items.withLock { $0 } }
}
