import Foundation
import Synchronization
import Testing
import Core
import Library
import Recognizer
import Sourcing
@testable import Downloader

/// Остановка загрузок и очередь: не больше maxConcurrent сразу, отмена до старта, во время resolve, fetch и pack,
/// отмена группы и всех, повторная постановка после отмены.
struct DownloadCancelTests {
    static let raw = try! Data(contentsOf: PackerFixture.url("opus251-10s.webm"))

    static func candidate(_ id: String) -> Candidate {
        Candidate(provider: .youtube, providerID: id, title: "Трек \(id)", artist: "Кино", album: nil,
                  durationSeconds: 10, thumbnailURL: nil)
    }

    /// Ждёт, пока поток не пришлёт состояние, подходящее под условие; возвращает всё, что пришло, и итератор.
    static func states(until match: (DownloadState) -> Bool,
                       in iterator: inout AsyncStream<DownloadState>.Iterator) async -> [DownloadState] {
        var seen: [DownloadState] = []
        while let state = await iterator.next() {
            seen.append(state)
            if match(state) { break }
        }
        return seen
    }

    static func rest(_ iterator: inout AsyncStream<DownloadState>.Iterator) async -> [DownloadState] {
        var seen: [DownloadState] = []
        while let state = await iterator.next() { seen.append(state) }
        return seen
    }

    // MARK: - Очередь

    @Test func atMostTwoSavesRunAtOnce() async throws {
        let source = ProbeSource(stream: .test(length: Int64(Self.raw.count)), delay: 0.15)
        let (queue, store) = try makeQueue(raw: Self.raw, source: source)
        let ids = ["a1", "a2", "a3", "a4"]
        var streams: [AsyncStream<DownloadState>] = []
        for id in ids { streams.append(await queue.save(Self.candidate(id), group: "album")) }
        var results: [[DownloadState]] = []
        for stream in streams { results.append(await collect(stream)) }
        #expect(source.peak == 2)
        #expect(results[0].first == .resolving)            // свободный слот — сразу в работу
        #expect(results[2].first == .queued)               // третий ждёт
        #expect(results.allSatisfy { if case .done = $0.last { true } else { false } })
        #expect(try store.allTracks().count == 4)
    }

    /// Одиночный ⤓ не ждёт за целым альбомом: встаёт перед треками групп, но в общий потолок.
    @Test func singleSaveGoesAheadOfGroups() async throws {
        let source = ProbeSource(stream: .test(length: Int64(Self.raw.count)), delay: 0.1)
        let (queue, _) = try makeQueue(raw: Self.raw, source: source, maxConcurrent: 1)
        let g1 = await queue.save(Self.candidate("g1"), group: "album")
        let g2 = await queue.save(Self.candidate("g2"), group: "album")
        let g3 = await queue.save(Self.candidate("g3"), group: "album")
        let single = await queue.save(Self.candidate("single"))
        for stream in [g1, g2, g3, single] { _ = await collect(stream) }
        #expect(source.order == ["g1", "single", "g2", "g3"])
    }

    @Test func alreadySavedIsDoneEvenWhenTheQueueIsFull() async throws {
        let source = ProbeSource(stream: .test(length: Int64(Self.raw.count)), delay: 0.3)
        let (queue, store) = try makeQueue(raw: Self.raw, source: source, maxConcurrent: 1)
        _ = await collect(await queue.save(.kino))
        let id = try #require(try store.trackID(provider: .youtube, providerID: Candidate.kino.providerID))
        let busy = await queue.save(Self.candidate("busy"))
        #expect(await collect(await queue.save(.kino)) == [.done(trackID: id)])
        _ = await collect(busy)
    }

    // MARK: - Отмена

    @Test func cancelBeforeStartNeverResolves() async throws {
        let source = ProbeSource(stream: .test(length: Int64(Self.raw.count)), delay: 0.2)
        let (queue, store) = try makeQueue(raw: Self.raw, source: source, maxConcurrent: 1)
        let first = await queue.save(Self.candidate("first"), group: "album")
        let second = await queue.save(Self.candidate("second"), group: "album")
        await queue.cancel(candidateID: Self.candidate("second").id)
        #expect(await collect(second) == [.queued, .cancelled])
        guard case .done = await collect(first).last else {
            Issue.record("первый должен скачаться")
            return
        }
        #expect(source.order == ["first"])
        #expect(try store.allTracks().count == 1)
    }

    @Test func cancelDuringResolveEndsAtOnceEvenIfResolveHangs() async throws {
        let (queue, store) = try makeQueue(raw: Self.raw, source: HangingSource())
        var iterator = await queue.save(.kino).makeAsyncIterator()
        #expect(await Self.states(until: { $0 == .resolving }, in: &iterator) == [.resolving])
        let started = ContinuousClock.now
        await queue.cancel(candidateID: Candidate.kino.id)
        #expect(await Self.rest(&iterator) == [.cancelled])
        #expect(ContinuousClock.now - started < .seconds(2))
        #expect(try store.allTracks().isEmpty)
    }

    /// Обрыв посреди куска: запрос гасится, сырой файл в Staging удалён, в базе и в Music пусто.
    @Test func cancelDuringFetchDropsTheRequestAndTheRawFile() async throws {
        // Прогресс внутри куска приходит не чаще, чем раз в progressStepBytes: первая порция — ровно столько.
        let stall = StallingServer(data: Self.raw, firstPiece: Int(StreamFetcher.progressStepBytes))
        let (queue, store) = try makeQueue(raw: Self.raw, fetcher: StreamFetcher(streamingTransport: stall.transport))
        var iterator = await queue.save(.kino).makeAsyncIterator()
        let before = await Self.states(until: {
            if case .downloading(let received, _) = $0 { received > 0 } else { false }
        }, in: &iterator)
        #expect(before.first == .resolving)
        #expect(try files(in: store.paths.stagingDir).count == 1)    // сырой файл качается
        await queue.cancel(candidateID: Candidate.kino.id)
        #expect(await Self.rest(&iterator) == [.cancelled])
        #expect(stall.terminated)                                    // тело запроса больше не читается
        #expect(try store.allTracks().isEmpty)
        #expect(try files(in: store.paths.stagingDir).isEmpty)
        #expect(try files(in: store.paths.musicDir).isEmpty)
    }

    /// Отмена во время упаковки (план 05 в плане 19): упаковка обрывается между кусками PCM, а успевшая кончиться —
    /// выбрасывается; «<id>.tmp.caf» удалён, commitVersion не вызывается.
    @Test func cancelDuringPackDiscardsThePackedFile() async throws {
        let gate = Gate()
        let (queue, store) = try makeQueue(raw: Self.raw, afterPack: { await gate.wait() })
        var iterator = await queue.save(.kino).makeAsyncIterator()
        _ = await Self.states(until: { $0 == .packing }, in: &iterator)
        await queue.cancel(candidateID: Candidate.kino.id)
        gate.open()
        #expect(await Self.rest(&iterator) == [.cancelled])
        #expect(try store.allTracks().isEmpty)
        #expect(try files(in: store.paths.musicDir).isEmpty)
        #expect(try files(in: store.paths.stagingDir).isEmpty)
    }

    @Test func saveAgainAfterCancelStartsAFreshJob() async throws {
        let gate = Gate()
        let (queue, store) = try makeQueue(raw: Self.raw, afterPack: { await gate.wait() })
        var iterator = await queue.save(.kino).makeAsyncIterator()
        _ = await Self.states(until: { $0 == .packing }, in: &iterator)
        await queue.cancel(candidateID: Candidate.kino.id)
        let again = await queue.save(.kino)       // старая задача ещё упаковывает — новая не присоединяется к ней
        gate.open()
        #expect(await Self.rest(&iterator) == [.cancelled])
        let states = await collect(again)
        guard case .done(let id) = states.last else {
            Issue.record("повтор после отмены: \(states)")
            return
        }
        #expect(try store.allTracks().map(\.id) == [id])
        #expect(try files(in: store.paths.musicDir).count == 1)
    }

    @Test func cancelGroupStopsOnlyThatGroup() async throws {
        let source = ProbeSource(stream: .test(length: Int64(Self.raw.count)), delay: 0.2)
        let (queue, store) = try makeQueue(raw: Self.raw, source: source, maxConcurrent: 1)
        let a1 = await queue.save(Self.candidate("a1"), group: "album-a")
        let b1 = await queue.save(Self.candidate("b1"), group: "album-b")
        let a2 = await queue.save(Self.candidate("a2"), group: "album-a")
        await queue.cancel(group: "album-a")
        #expect(await collect(a1).last == .cancelled)
        #expect(await collect(a2) == [.queued, .cancelled])
        guard case .done = await collect(b1).last else {
            Issue.record("чужая группа не должна останавливаться")
            return
        }
        #expect(try store.allTracks().map(\.title) == ["Трек b1"])
    }

    /// Трек, который уже качается одиночно, добавили в группу (альбом целиком): «Остановить» группы гасит и его.
    @Test func joiningAGroupMakesTheJobCancellableByTheGroup() async throws {
        let source = ProbeSource(stream: .test(length: Int64(Self.raw.count)), delay: 0.3)
        let (queue, _) = try makeQueue(raw: Self.raw, source: source)
        let single = await queue.save(Self.candidate("x"))
        let joined = await queue.save(Self.candidate("x"), group: "album")
        await queue.cancel(group: "album")
        #expect(await collect(single).last == .cancelled)
        #expect(await collect(joined) == [.queued, .cancelled])
    }

    @Test func cancelAllStopsRunningAndWaiting() async throws {
        let source = ProbeSource(stream: .test(length: Int64(Self.raw.count)), delay: 0.2)
        let (queue, store) = try makeQueue(raw: Self.raw, source: source, maxConcurrent: 1)
        let streams = [await queue.save(Self.candidate("1"), group: "g"), await queue.save(Self.candidate("2")),
                       await queue.save(Self.candidate("3"), group: "h")]
        await queue.cancelAll()
        for stream in streams { #expect(await collect(stream).last == .cancelled) }
        #expect(try store.allTracks().isEmpty)
    }

    @Test func cancelledIsNotActiveAndIsNotAFailure() {
        #expect(!DownloadState.cancelled.isActive)
    }
}

/// Источник для очереди: помнит порядок resolve и пик одновременных resolve.
final class ProbeSource: MusicSource, Sendable {
    let stream: ResolvedStream
    let delay: Double
    private let state = Mutex<(order: [String], now: Int, peak: Int)>(([], 0, 0))

    init(stream: ResolvedStream, delay: Double) {
        self.stream = stream
        self.delay = delay
    }

    var order: [String] { state.withLock { $0.order } }
    var peak: Int { state.withLock { $0.peak } }
    var provider: Provider { .youtube }
    func search(_ query: String) async throws -> [Candidate] { [] }

    func resolve(providerID: String) async throws -> ResolvedStream {
        state.withLock {
            $0.order.append(providerID)
            $0.now += 1
            $0.peak = max($0.peak, $0.now)
        }
        defer { state.withLock { $0.now -= 1 } }
        try await Task.sleep(for: .seconds(delay))
        return stream
    }
}

/// googlevideo, который отдаёт первую порцию куска и замолкает; помнит, что запрос погасили.
final class StallingServer: Sendable {
    let data: Data
    let firstPiece: Int
    private let ended = Mutex(false)

    init(data: Data, firstPiece: Int) {
        self.data = data
        self.firstPiece = firstPiece
    }

    var terminated: Bool { ended.withLock { $0 } }

    var transport: StreamFetcher.StreamingTransport {
        { [self] request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 206, httpVersion: "HTTP/1.1", headerFields: nil)!
            let piece = data.prefix(firstPiece)
            let body = AsyncThrowingStream<Data, Error> { continuation in
                continuation.yield(piece)
                continuation.onTermination = { [self] _ in ended.withLock { $0 = true } }
            }
            return (body, response)
        }
    }
}

/// Одноразовые ворота: wait() ждёт open().
final class Gate: Sendable {
    private let state = Mutex<(open: Bool, waiters: [CheckedContinuation<Void, Never>])>((false, []))

    func wait() async {
        await withCheckedContinuation { continuation in
            let now = state.withLock { s -> Bool in
                if s.open { return true }
                s.waiters.append(continuation)
                return false
            }
            if now { continuation.resume() }
        }
    }

    func open() {
        let waiters = state.withLock { s -> [CheckedContinuation<Void, Never>] in
            s.open = true
            defer { s.waiters = [] }
            return s.waiters
        }
        for waiter in waiters { waiter.resume() }
    }
}
