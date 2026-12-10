import Foundation
import Synchronization
import Testing
import Core
import Library
import Recognizer
import Sourcing
@testable import Downloader

/// План 19: сохранение YouTube через хранилище байтов. Сырой файл — ffmpeg-фикстура Opus/WebM плана 01.
@Suite(.serialized, .cleansTemp)
struct ByteSaveTests {
    static let raw = try! Data(contentsOf: PackerFixture.url("opus251-10s.webm"))
    static let key = ByteKey(videoID: Candidate.kino.providerID, itag: "251")
    static var source: ByteSource {
        ByteSource(key: key, link: ByteLink(url: ResolvedStream.test(length: Int64(raw.count)).url,
                                            contentLength: Int64(raw.count)), durationSeconds: 10)
    }
    static var stream: ResolvedStream {
        var s = ResolvedStream.test(length: Int64(raw.count))
        s.bytes = source
        return s
    }

    /// Фейковый googlevideo по заголовку Range (206): пишет диапазоны и сколько байт отдал; порции по 4 КБ.
    final class Server: Sendable {
        let data: Data
        let delay: Duration
        private let state = Mutex<(ranges: [Range<Int>], served: Int)>(([], 0))
        init(_ data: Data, delay: Duration = .zero) {
            self.data = data
            self.delay = delay
        }
        var ranges: [Range<Int>] { state.withLock { $0.ranges } }
        var served: Int { state.withLock { $0.served } }
        var transport: ByteTransport {
            { [self] request in
                let b = (request.value(forHTTPHeaderField: "Range") ?? "").dropFirst(6).split(separator: "-").compactMap { Int($0) }
                let r = b[0]..<min(b[1] + 1, data.count)
                state.withLock { $0.ranges.append(r) }
                let response = HTTPURLResponse(url: request.url!, statusCode: 206, httpVersion: nil,
                                               headerFields: ["Content-Range": "bytes \(r.lowerBound)-\(r.upperBound - 1)/\(data.count)"])!
                let body = data.subdata(in: r)
                let stream = AsyncThrowingStream<Data, Error> { c in
                    let t = Task {
                        for i in stride(from: 0, to: body.count, by: 4_096) {
                            if delay > .zero { try? await Task.sleep(for: delay) }
                            if Task.isCancelled { return c.finish(throwing: CancellationError()) }
                            let part = body.subdata(in: i..<min(i + 4_096, body.count))
                            self.state.withLock { $0.served += part.count }
                            c.yield(part)
                        }
                        c.finish()
                    }
                    c.onTermination = { _ in t.cancel() }
                }
                return (stream, response)
            }
        }
    }

    func makeQueue(_ server: Server, source: (any MusicSource)? = nil) throws -> (DownloadQueue, ByteStore) {
        let root = TempFiles.url("bytesave")
        let store = try LibraryStore(paths: StoragePaths(root: root))
        let bytes = ByteStore(directory: store.paths.streamsDir, transport: server.transport, pause: { _ in })
        // Прежний загрузчик здесь звать нельзя: пустой сервер сломал бы сохранение.
        let queue = DownloadQueue(source: source ?? FakeSource(stream: Self.stream), store: store,
                                  covers: CoverStore(paths: store.paths), fetcher: StreamFetcher(transport: rangeServer(Data())),
                                  imageTransport: imageServer(redPNG()), step: .default,
                                  resolveTimeout: DownloadQueue.resolveTimeoutSeconds, maxConcurrent: 2, afterPack: {},
                                  bytes: bytes)
        return (queue, bytes)
    }

    static func isDone(_ states: [DownloadState]) -> Bool {
        if case .done? = states.last { true } else { false }
    }

    static func overlaps(_ ranges: [Range<Int>]) -> Bool {
        let s = ranges.sorted { $0.lowerBound < $1.lowerBound }
        return zip(s, s.dropFirst()).contains { $0.upperBound > $1.lowerBound }
    }

    /// Требование: послушал начало → ♥ — сохранение докачивает только остаток, каждый байт запрошен один раз,
    /// прогресс начинается со скачанного (не с 0 %).
    @Test func listenedThenSavedFetchesOnlyTheRest() async throws {
        let server = Server(Self.raw)
        let (queue, bytes) = try makeQueue(server)
        let entry = bytes.entry(Self.key)
        let player = entry.open(Self.source, priority: .playback, limit: 100_000)
        try await entry.wait(for: 0..<100_000)
        player.close()
        let states = await collect(await queue.save(.kino))
        #expect(Self.isDone(states), "\(states)")
        #expect(!Self.overlaps(server.ranges))
        #expect(server.ranges.reduce(0) { $0 + $1.count } == Self.raw.count)
        let first = states.lazy.compactMap { s -> Int64? in if case .downloading(let r, _) = s { r } else { nil } }.first
        #expect((first ?? 0) >= 100_000)
    }

    /// Требование: «Сохранить» и тут же «играть» — плеер берёт живую ссылку у хранилища (без resolve) и байты той же
    /// загрузки; лишнего — не больше одной порции.
    @Test func playDuringSaveAttaches() async throws {
        let server = Server(Self.raw, delay: .milliseconds(2))
        let (queue, bytes) = try makeQueue(server)
        let saving = Task { await collect(await queue.save(.kino)) }
        let entry = bytes.entry(Self.key)
        let deadline = ContinuousClock.now + .seconds(5)
        while entry.contiguous(from: 0) == 0, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        let live = try #require(bytes.live(videoID: Self.key.videoID))
        let player = entry.open(live, priority: .playback, focus: 150_000)
        try await entry.wait(for: 150_000..<Int64(Self.raw.count))
        player.close()
        #expect(Self.isDone(await saving.value))
        // Запрошенные диапазоны здесь пересекаются по построению: перефокус обрывает первый кусок сохранения, и его
        // остаток запрашивается заново с места обрыва. Требование — про отданные байты: каждый — не больше раза
        // (с точностью до порции в полёте), а плеер пошёл со своей точки.
        #expect(server.ranges.contains { $0.lowerBound == 150_000 }, "\(server.ranges)")
        #expect(server.served <= Self.raw.count + 4_096)
    }

    /// Запись целиком (дослушал или радио скачало) — сохранение без сети и без resolve.
    @Test func completeEntrySavesWithoutNetwork() async throws {
        let server = Server(Self.raw)
        let source = CountingSource(stream: Self.stream, delay: 0)
        let (queue, bytes) = try makeQueue(server, source: source)
        try bytes.entry(Self.key).ingest(Self.raw, at: 0, length: Int64(Self.raw.count))
        #expect(Self.isDone(await collect(await queue.save(.kino))))
        #expect(server.ranges.isEmpty)
        #expect(source.calls.all.isEmpty)
    }

    /// Сбой хранилища — честные причины по-русски, как у прежнего загрузчика.
    @Test func byteErrorsMapToFailures() {
        #expect(DownloadFailure(ByteFetchError.http(403)) == .youtubeExtraction)
        #expect(DownloadFailure(ByteFetchError.network(-1009)) == .network)
        #expect(DownloadFailure(ByteFetchError.badRange) == .corruptSource)
        #expect(DownloadFailure(ByteFetchError.disk) == .noSpace)
    }
}
