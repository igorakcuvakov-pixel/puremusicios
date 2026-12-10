import Foundation
import Synchronization
import Testing
@testable import Core

/// Фоновая сессия для тестов: запоминает поставленные задачи; `running` — то, что «система» качает с прошлого раза.
final class FakeBackground: BackgroundTransport {
    struct Started: Equatable {
        let url: URL
        let range: String?
        let cookies: Bool
        let description: String
    }

    private let state: Mutex<[Started]> = Mutex([])
    let carried: [String]

    init(running: [String] = []) { carried = running }

    var started: [Started] { state.withLock { $0 } }
    var tickets: [BackgroundTicket] { started.compactMap { BackgroundTicket.decode($0.description) } }

    func start(_ request: URLRequest, description: String) {
        state.withLock {
            $0.append(Started(url: request.url!, range: request.value(forHTTPHeaderField: "Range"),
                              cookies: request.httpShouldHandleCookies, description: description))
        }
    }

    func running() async -> [String] { carried }

    private let cancelledState: Mutex<Set<String>> = Mutex([])
    var cancelled: Set<String> { cancelledState.withLock { $0 } }
    func cancel(_ descriptions: Set<String>) { cancelledState.withLock { $0.formUnion(descriptions) } }
}

/// Счётчик обновлений ссылки и сработавших `onComplete`.
final class Calls: Sendable {
    private let state = Mutex<[String]>([])
    func add(_ s: String) { state.withLock { $0.append(s) } }
    var all: [String] { state.withLock { $0 } }
}

@Suite(.serialized, .cleansTemp)
struct BackgroundFetchTests {
    static let data = ByteStoreTests.data
    static let length = Int64(data.count)
    static let key = ByteStoreTests.key()
    static let candidate = "youtube:vid"

    static func source(host: String = "rr1---sn-a.googlevideo.com", expires: Date? = nil) -> ByteSource {
        ByteSource(key: key, link: ByteLink(url: URL(string: "https://\(host)/videoplayback?itag=251")!,
                                            contentLength: length, expires: expires), durationSeconds: 10)
    }

    static func store(_ dir: URL) -> ByteStore {
        ByteStore(directory: dir, transport: { _ in throw URLError(.notConnectedToInternet) }, pause: { _ in })
    }

    static func fetcher(_ store: ByteStore, _ net: FakeBackground, refreshes: Calls = Calls(),
                        fresh: ByteSource? = source(host: "rr2---sn-b.googlevideo.com"),
                        now: Date = Date()) -> BackgroundFetcher {
        BackgroundFetcher(store: store, transport: net, refresh: { candidateID, _ in
            refreshes.add(candidateID)
            guard let fresh else { throw URLError(.badServerResponse) }
            return fresh
        }, now: { now })
    }

    /// Файл куска, как его отдаёт фоновая сессия.
    static func pieceFile(_ range: Range<Int64>) throws -> URL {
        let url = TempFiles.url("bgpiece", suffix: ".tmp")
        try data.subdata(in: Int(range.lowerBound)..<Int(range.upperBound)).write(to: url)
        return url
    }

    // MARK: - Передача файла в хранилище

    /// Недостающее — кусками не больше max; то, что уже в пути, не ставится второй раз.
    @Test func missingPiecesSplitGapsAndSkipBusy() throws {
        let entry = Self.store(TempFiles.url("bgbytes")).entry(Self.key)
        #expect(entry.missingPieces() == [])                                      // ссылки не было — длины нет
        entry.prepare(Self.source())
        try entry.ingest(Self.data.prefix(65_536), at: 0, length: Self.length)
        try entry.ingest(Self.data.subdata(in: 200_000..<210_000), at: 200_000, length: Self.length)
        #expect(entry.missingPieces(max: 100_000) == [65_536..<165_536, 165_536..<200_000, 210_000..<300_000])
        #expect(entry.missingPieces(max: 100_000, excluding: [65_536..<165_536]) == [165_536..<200_000, 210_000..<300_000])
        #expect(entry.missingPieces() == [65_536..<200_000, 210_000..<300_000])  // по умолчанию — до 4 МБ
    }

    /// Файл фона ложится в запись: куски сливаются, ждущий `.save` идёт дальше, JSON рядом — и новое хранилище
    /// на той же папке (перезапуск) видит запись целиком.
    @Test func ingestedFileFillsTheEntryAndSurvivesRelaunch() async throws {
        let dir = TempFiles.url("bgbytes")
        let entry = Self.store(dir).entry(Self.key)
        entry.prepare(Self.source())
        try entry.ingest(Self.data.prefix(65_536), at: 0, length: Self.length)
        let waiting = Task { try await entry.waitComplete() }
        try entry.ingest(file: try Self.pieceFile(65_536..<300_000), range: 65_536..<300_000, length: Self.length)
        try await waiting.value
        #expect(entry.isComplete)
        #expect(entry.ranges.ranges == [0..<300_000])
        #expect(Data(entry.read(at: 0, count: 300_000)) == Self.data)

        let relaunched = Self.store(dir).complete(videoID: "vid")
        #expect(relaunched?.ranges.ranges == [0..<300_000])
        #expect(relaunched?.durationSeconds == 10)
    }

    /// Файл не того размера или другой clen — ничего не пишется.
    @Test func ingestRejectsWrongSizeAndForeignLength() throws {
        let entry = Self.store(TempFiles.url("bgbytes")).entry(Self.key)
        entry.prepare(Self.source())
        let file = try Self.pieceFile(0..<1_000)
        #expect(throws: ByteFetchError.badRange) { try entry.ingest(file: file, range: 0..<2_000, length: Self.length) }
        #expect(throws: ByteFetchError.badRange) { try entry.ingest(file: file, range: 0..<1_000, length: 999_999) }
        #expect(entry.ranges.count == 0)
    }

    // MARK: - Постановка и состояния куска

    /// Отдача: недостающее — одним куском ≤ 4 МБ, Range с места, без cookie; на экране — «в фоне».
    @Test func enqueueStartsTheMissingPieceWithoutCookies() async throws {
        let store = Self.store(TempFiles.url("bgbytes"))
        try store.entry(Self.key).ingest(Self.data.prefix(65_536), at: 0, length: Self.length)
        let net = FakeBackground()
        let fetcher = Self.fetcher(store, net)
        #expect(await fetcher.enqueue(Self.source(), candidateID: Self.candidate) == 1)
        #expect(net.started.map(\.range) == ["bytes=65536-299999"])
        #expect(net.started.allSatisfy { !$0.cookies })
        #expect(net.tickets.first?.candidateID == Self.candidate)
        #expect(net.tickets.first?.length == Self.length)
        #expect(fetcher.snapshot.inFlight == [Self.candidate])
        // Второй раз то же — куски уже в пути.
        #expect(await fetcher.enqueue(Self.source(), candidateID: Self.candidate) == 0)
        #expect(net.started.count == 1)
    }

    /// Перезапуск: система ещё качает куски прошлого раза — они снова «в пути», дубли не ставятся.
    @Test func relaunchRestoresInFlightPiecesFromTaskDescriptions() async throws {
        let dir = TempFiles.url("bgbytes")
        let first = FakeBackground()
        await Self.fetcher(Self.store(dir), first).enqueue(Self.source(), candidateID: Self.candidate)
        #expect(first.started.count == 1)

        let carried = FakeBackground(running: first.started.map(\.description))
        let fetcher = Self.fetcher(Self.store(dir), carried)
        await fetcher.restore()
        #expect(fetcher.snapshot.inFlight == [Self.candidate])
        #expect(await fetcher.enqueue(Self.source(), candidateID: Self.candidate) == 0)
        #expect(carried.started.isEmpty)

        // Кусок прошлого раза пришёл в новом процессе — принимается по описанию.
        let ticket = try #require(first.tickets.first)
        let verdict = fetcher.accept(description: first.started[0].description, status: 206,
                                     contentRange: "bytes 0-299999/300000", file: try Self.pieceFile(ticket.range))
        #expect(verdict == .ingested(candidateID: Self.candidate, key: Self.key, complete: true))
    }

    /// 206 с нашим Content-Range — в запись; запись целиком — `onComplete`, «в фоне» пусто.
    @Test func acceptedPieceCompletesTheEntry() async throws {
        let store = Self.store(TempFiles.url("bgbytes"))
        let net = FakeBackground()
        let fetcher = Self.fetcher(store, net)
        let completed = Calls()
        fetcher.onComplete { completed.add($0) }
        await fetcher.enqueue(Self.source(), candidateID: Self.candidate)
        let piece = try #require(net.tickets.first)
        #expect(piece.range == 0..<300_000)
        let verdict = fetcher.accept(description: net.started[0].description, status: 206,
                                     contentRange: "bytes 0-299999/300000", file: try Self.pieceFile(piece.range))
        await fetcher.follow(verdict)
        #expect(completed.all == [Self.candidate])
        #expect(fetcher.snapshot.inFlight.isEmpty)
        #expect(store.complete(videoID: "vid") != nil)
        // Уже целиком — отдача ничего не ставит и сразу зовёт onComplete.
        #expect(await fetcher.enqueue(Self.source(), candidateID: Self.candidate) == 0)
        #expect(completed.all == [Self.candidate, Self.candidate])
    }

    /// Чужой Content-Range или 200 вместо 206 — сбой «битый ответ», в запись ничего.
    @Test func foreignRangeIsRejected() async throws {
        let store = Self.store(TempFiles.url("bgbytes"))
        let net = FakeBackground()
        let fetcher = Self.fetcher(store, net)
        await fetcher.enqueue(Self.source(), candidateID: Self.candidate)
        let file = try Self.pieceFile(0..<300_000)
        let verdict = fetcher.accept(description: net.started[0].description, status: 206,
                                     contentRange: "bytes 100-300099/300000", file: file)
        #expect(verdict == .failed(candidateID: Self.candidate, .badResponse))
        #expect(store.entry(Self.key).ranges.count == 0)
        await fetcher.enqueue(Self.source(), candidateID: Self.candidate)
        #expect(fetcher.accept(description: net.started[1].description, status: 200, contentRange: nil, file: file)
                == .failed(candidateID: Self.candidate, .badResponse))
    }

    // MARK: - Истёкшая ссылка

    /// 403 — одна свежая ссылка, тот же кусок заново; 410 после обновления — «ссылка истекла», куска нет.
    @Test func expiredLinkRefreshesOnceThenFails() async throws {
        let net = FakeBackground()
        let refreshes = Calls()
        let fetcher = Self.fetcher(Self.store(TempFiles.url("bgbytes")), net, refreshes: refreshes)
        await fetcher.enqueue(Self.source(), candidateID: Self.candidate)
        let file = try Self.pieceFile(0..<10)                                     // тело ответа 403 — не байты
        let first = fetcher.accept(description: net.started[0].description, status: 403, contentRange: nil, file: file)
        guard case .refresh = first else { Issue.record("ожидался refresh, а не \(first)"); return }
        await fetcher.follow(first)
        #expect(refreshes.all == [Self.candidate])
        #expect(net.started.count == 2)
        #expect(net.started[1].url.host() == "rr2---sn-b.googlevideo.com")
        #expect(net.started[1].range == "bytes=0-299999")
        #expect(net.tickets[1].refreshes == 1)
        #expect(fetcher.snapshot.inFlight == [Self.candidate])

        let second = fetcher.accept(description: net.started[1].description, status: 410, contentRange: nil, file: file)
        await fetcher.follow(second)
        #expect(refreshes.all == [Self.candidate])                                 // второго обновления нет
        #expect(net.started.count == 2)
        #expect(fetcher.snapshot == BackgroundSnapshot(failures: [Self.candidate: .linkExpired]))
        // Итог сохранения (на переднем плане) снимает причину.
        fetcher.release(candidateID: Self.candidate)
        #expect(fetcher.snapshot == BackgroundSnapshot())
    }

    /// Ссылка истекает при постановке — сначала свежая; обновить нечем — «ссылка истекла», куски не ставятся.
    @Test func linkExpiringAtEnqueueIsRefreshedFirst() async throws {
        let now = Date()
        let stale = Self.source(expires: now.addingTimeInterval(30))               // меньше минуты — уже истекла
        let net = FakeBackground()
        let fetcher = Self.fetcher(Self.store(TempFiles.url("bgbytes")), net, now: now)
        #expect(await fetcher.enqueue(stale, candidateID: Self.candidate) == 1)
        #expect(net.started.first?.url.host() == "rr2---sn-b.googlevideo.com")

        let none = FakeBackground()
        let failing = Self.fetcher(Self.store(TempFiles.url("bgbytes")), none, fresh: nil, now: now)
        #expect(await failing.enqueue(stale, candidateID: Self.candidate) == 0)
        #expect(none.started.isEmpty)
        #expect(failing.snapshot.failures == [Self.candidate: .linkExpired])
    }

    /// Сеть и 503 — повтор того же куска до двух раз; третий сбой — «сеть»; отмена — ничего.
    @Test func transientFailuresRetryTwiceThenFail() async throws {
        let net = FakeBackground()
        let fetcher = Self.fetcher(Self.store(TempFiles.url("bgbytes")), net)
        await fetcher.enqueue(Self.source(), candidateID: Self.candidate)
        await fetcher.follow(fetcher.failed(description: net.started[0].description,
                                            error: URLError(.networkConnectionLost)))
        await fetcher.follow(fetcher.accept(description: net.started[1].description, status: 503, contentRange: nil,
                                            file: try Self.pieceFile(0..<10)))
        #expect(net.started.count == 3)
        #expect(Set(net.started.map(\.range)) == ["bytes=0-299999"])
        #expect(net.tickets.map(\.retries) == [0, 1, 2])
        let last = fetcher.failed(description: net.started[2].description, error: URLError(.timedOut))
        #expect(last == .failed(candidateID: Self.candidate, .network))
        await fetcher.follow(last)
        #expect(fetcher.snapshot == BackgroundSnapshot(failures: [Self.candidate: .network]))

        await fetcher.enqueue(Self.source(), candidateID: Self.candidate)          // новая отдача снимает причину
        #expect(fetcher.snapshot.failures.isEmpty)
        #expect(fetcher.failed(description: net.started[3].description, error: URLError(.cancelled)) == .ignored)
    }

    /// Остановили, пока кусок получал 403 или сбой сети: ни обновления ссылки, ни повтора; новая отдача — снова можно.
    @Test func stoppedRowIsNeitherRefreshedNorRetried() async throws {
        let net = FakeBackground()
        let refreshes = Calls()
        let fetcher = Self.fetcher(Self.store(TempFiles.url("bgbytes")), net, refreshes: refreshes)
        await fetcher.enqueue(Self.source(), candidateID: Self.candidate)
        let expired = fetcher.accept(description: net.started[0].description, status: 403, contentRange: nil,
                                     file: try Self.pieceFile(0..<10))
        fetcher.cancel(candidateIDs: nil)                                         // «Остановить загрузки»
        await fetcher.follow(expired)
        await fetcher.follow(.retry(net.tickets[0]))
        #expect(refreshes.all.isEmpty)
        #expect(net.started.count == 1)
        #expect(fetcher.snapshot == BackgroundSnapshot())
        #expect(await fetcher.enqueue(Self.source(), candidateID: Self.candidate) == 1)
    }

    /// Два куска строки получили 403 вместе — одна свежая ссылка на обоих; `settle` ждёт, пока они снова в пути.
    @Test func piecesExpiringTogetherShareOneRefresh() async throws {
        let store = Self.store(TempFiles.url("bgbytes"))
        try store.entry(Self.key).ingest(Self.data.subdata(in: 100_000..<200_000), at: 100_000, length: Self.length)
        let net = FakeBackground()
        let refreshes = Calls()
        let fetcher = BackgroundFetcher(store: store, transport: net, refresh: { candidateID, _ in
            refreshes.add(candidateID)
            try await Task.sleep(for: .milliseconds(100))
            return Self.source(host: "rr2---sn-b.googlevideo.com")
        })
        #expect(await fetcher.enqueue(Self.source(), candidateID: Self.candidate) == 2)
        let file = try Self.pieceFile(0..<10)
        for description in net.started.map(\.description) {
            fetcher.followLater(fetcher.accept(description: description, status: 403, contentRange: nil, file: file))
        }
        await fetcher.settle()
        #expect(refreshes.all == [Self.candidate])
        #expect(net.started.count == 4)
        #expect(Set(net.started.suffix(2).map(\.range)) == ["bytes=0-99999", "bytes=200000-299999"])
        #expect(net.started.suffix(2).allSatisfy { $0.url.host() == "rr2---sn-b.googlevideo.com" })
    }

    /// Кусок кончился раньше, чем `restore` прочитал список задач сессии: «в путь» он не возвращается.
    @Test func restoreSkipsPiecesThatAlreadyFinished() async throws {
        let dir = TempFiles.url("bgbytes")
        let first = FakeBackground()
        await Self.fetcher(Self.store(dir), first).enqueue(Self.source(), candidateID: Self.candidate)
        let carried = FakeBackground(running: first.started.map(\.description))
        let fetcher = Self.fetcher(Self.store(dir), carried)
        _ = fetcher.accept(description: first.started[0].description, status: 206,
                           contentRange: "bytes 0-299999/300000", file: try Self.pieceFile(0..<300_000))
        await fetcher.restore()
        #expect(fetcher.snapshot.inFlight.isEmpty)
    }

    /// «Остановить»: куски строки отменяются у сессии, «в фоне» пусто; чужие строки качаются дальше.
    @Test func stopCancelsOnlyThatRowsPieces() async throws {
        let net = FakeBackground()
        let fetcher = Self.fetcher(Self.store(TempFiles.url("bgbytes")), net)
        await fetcher.enqueue(Self.source(), candidateID: Self.candidate)
        let other = ByteSource(key: ByteKey(videoID: "two", itag: "251"), link: Self.source().link, durationSeconds: 10)
        await fetcher.enqueue(other, candidateID: "youtube:two")
        fetcher.cancel(candidateIDs: [Self.candidate])
        #expect(net.cancelled == [net.started[0].description])
        #expect(fetcher.snapshot.inFlight == ["youtube:two"])
        fetcher.cancel(candidateIDs: nil)
        #expect(net.cancelled == Set(net.started.map(\.description)))
        #expect(fetcher.snapshot == BackgroundSnapshot())
    }
}
