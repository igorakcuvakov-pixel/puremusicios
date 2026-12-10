import Foundation
import Synchronization
import Testing
import Core
import Sourcing
@testable import Downloader

/// План 30: части HLS (init.mp4 + сегменты SoundCloud) качаются по одной, подряд в один файл.
@Suite(.cleansTemp)
struct StreamFetcherPartsTests {
    static let cdn = "https://playback.media-streaming.soundcloud.cloud/FIXTURE/aac_160k/x"

    static func stream(_ names: [String]) -> ResolvedStream {
        var stream = ResolvedStream(url: URL(string: "\(cdn)/playlist.m3u8")!,
                                    source: SourceInfo(codec: .aac, container: .mp4, kbps: 160, lossless: false, sampleRate: 0),
                                    formatID: "aac_160k", contentLength: nil, durationSeconds: 10, fileExtension: "m4a")
        stream.parts = names.map { URL(string: "\(cdn)/\($0)?Policy=FIXTURE&Signature=AB%3DCD")! }
        return stream
    }

    /// Части по имени файла; `status` — ответ на часть с этим именем.
    static func server(_ bodies: [String: Data], log: Recorder<URL>, status: [String: Int] = [:]) -> StreamFetcher.Transport {
        { request in
            let url = request.url!
            log.append(url)
            let name = url.lastPathComponent
            let code = status[name] ?? (bodies[name] == nil ? 404 : 200)
            return (bodies[name] ?? Data(), HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil)!)
        }
    }

    static let bodies: [String: Data] = [
        "init.mp4": Data(repeating: 1, count: 700),
        "data000.m4s": Data(repeating: 2, count: 3_000),
        "data001.m4s": Data(repeating: 3, count: 2_500),
    ]

    @Test func partsAreConcatenatedInOrder() async throws {
        let log = Recorder<URL>()
        let fetcher = StreamFetcher(transport: Self.server(Self.bodies, log: log))
        let out = TempFiles.url("parts", suffix: ".m4a")
        let seen = Recorder<Int64>()
        let totals = Recorder<Int64?>()
        let bytes = try await fetcher.fetch(Self.stream(["init.mp4", "data000.m4s", "data001.m4s"]), to: out) {
            seen.append($0)
            totals.append($1)
        }
        #expect(bytes == 6_200)
        #expect(try Data(contentsOf: out) == Self.bodies["init.mp4"]! + Self.bodies["data000.m4s"]! + Self.bodies["data001.m4s"]!)
        // По одной, по порядку, без range; подпись CDN — байт в байт, плейлист повторно не запрошен.
        #expect(log.all.map(\.lastPathComponent) == ["init.mp4", "data000.m4s", "data001.m4s"])
        #expect(log.ranges == [nil, nil, nil])
        #expect(log.all.allSatisfy { $0.absoluteString.hasSuffix("Signature=AB%3DCD") })
        // Прогресс — суммарные байты, строго растёт; размер заранее неизвестен.
        #expect(seen.all == [0, 700, 3_700, 6_200])
        #expect(totals.all.allSatisfy { $0 == nil })
    }

    @Test func failedPartStopsWithHTTPError() async throws {
        let log = Recorder<URL>()
        let fetcher = StreamFetcher(transport: Self.server(Self.bodies, log: log, status: ["data000.m4s": 403]))
        let out = TempFiles.url("parts", suffix: ".m4a")
        await #expect(throws: FetchError.http(403)) {
            try await fetcher.fetch(Self.stream(["init.mp4", "data000.m4s", "data001.m4s"]), to: out)
        }
        #expect(log.all.map(\.lastPathComponent) == ["init.mp4", "data000.m4s"])   // дальше не пошёл
    }

    @Test func cancelBetweenParts() async throws {
        let log = Recorder<URL>()
        // (отменено, ждущий): отмена может прийти и до того, как часть встала ждать.
        let gate = Mutex<(cancelled: Bool, waiter: CheckedContinuation<Void, Never>?)>((false, nil))
        let started = AsyncStream<Void>.makeStream()
        // Первая часть отвечает сразу, на второй — ждёт отмены задачи.
        let transport: StreamFetcher.Transport = { request in
            let url = request.url!
            log.append(url)
            if url.lastPathComponent == "data000.m4s" {
                started.continuation.yield()
                await withTaskCancellationHandler {
                    await withCheckedContinuation { continuation in
                        let resumeNow = gate.withLock { state -> Bool in
                            if state.cancelled { return true }
                            state.waiter = continuation
                            return false
                        }
                        if resumeNow { continuation.resume() }
                    }
                } onCancel: {
                    let waiter = gate.withLock { state -> CheckedContinuation<Void, Never>? in
                        state.cancelled = true
                        defer { state.waiter = nil }
                        return state.waiter
                    }
                    waiter?.resume()
                }
            }
            return (Self.bodies[url.lastPathComponent] ?? Data(),
                    HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let fetcher = StreamFetcher(transport: transport)
        let out = TempFiles.url("parts", suffix: ".m4a")
        let task = Task {
            try await fetcher.fetch(Self.stream(["init.mp4", "data000.m4s", "data001.m4s"]), to: out)
        }
        for await _ in started.stream { break }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!log.all.contains { $0.lastPathComponent == "data001.m4s" })
    }

    @Test func noPartsKeepsOldPath() async throws {
        // Пустой список частей — как обычный поток без длины: один запрос по `url`.
        let log = Recorder<URL>()
        var stream = Self.stream([])
        stream.url = URL(string: "\(Self.cdn)/file.mp3")!
        let fetcher = StreamFetcher(transport: Self.server(["file.mp3": Data(repeating: 9, count: 1_000)], log: log))
        let out = TempFiles.url("parts", suffix: ".mp3")
        #expect(try await fetcher.fetch(stream, to: out) == 1_000)
        #expect(log.all.map(\.lastPathComponent) == ["file.mp3"])
    }
}
