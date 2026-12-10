import Foundation
import Testing
import Core
import Library
import Recognizer
import Sourcing
@testable import Downloader

struct StreamFetcherProgressTests {
    static let megabyte = Data((0..<1_000_000).map { UInt8($0 % 253) })

    @Test func oneMegabyteReportsProgressInsideTheChunk() async throws {
        let log = Recorder<URL>()
        let fetcher = StreamFetcher(streamingTransport: streamingRangeServer(Self.megabyte, pieceBytes: 16_384, log: log))
        let out = try makeTempDir().appending(path: "raw.webm")
        let seen = Recorder<Int64>()
        let bytes = try await fetcher.fetch(.test(length: 1_000_000), to: out) { received, total in
            #expect(total == 1_000_000)
            seen.append(received)
        }
        #expect(bytes == 1_000_000)
        #expect(try Data(contentsOf: out) == Self.megabyte)
        #expect(log.ranges == ["0-999999"])                       // один кусок: 1 МБ меньше 10 МиБ
        let steps = seen.all
        #expect(steps.first == 0 && steps.last == 1_000_000)
        #expect(steps.count >= 8)                                 // 0, семь промежуточных по ~128 КБ, конец
        #expect(zip(steps, steps.dropFirst()).allSatisfy { $0 < $1 })
        #expect(zip(steps, steps.dropFirst()).allSatisfy { $1 - $0 <= StreamFetcher.progressStepBytes + 16_384 })
    }

    @Test func progressIsMonotonicAcrossChunks() async throws {
        let log = Recorder<URL>()
        let fetcher = StreamFetcher(chunkBytes: 300_000,
                                    streamingTransport: streamingRangeServer(Self.megabyte, pieceBytes: 10_000, log: log))
        let out = try makeTempDir().appending(path: "raw.webm")
        let seen = Recorder<Int64>()
        _ = try await fetcher.fetch(.test(length: 1_000_000), to: out) { received, _ in seen.append(received) }
        #expect(try Data(contentsOf: out) == Self.megabyte)
        #expect(log.ranges == ["0-299999", "300000-599999", "600000-899999", "900000-999999"])
        let steps = seen.all
        #expect(steps.first == 0 && steps.last == 1_000_000)
        #expect(zip(steps, steps.dropFirst()).allSatisfy { $0 < $1 })
        #expect(steps.contains(300_000) && steps.contains(600_000) && steps.contains(900_000))   // конец каждого куска
        #expect(steps.count >= 9)
    }

    @Test func unknownLengthAlsoReportsProgress() async throws {
        let fetcher = StreamFetcher(streamingTransport: streamingRangeServer(Self.megabyte, pieceBytes: 16_384))
        let out = try makeTempDir().appending(path: "raw.webm")
        let seen = Recorder<Int64>()
        let totals = Recorder<Int64?>()
        let bytes = try await fetcher.fetch(.test(length: nil), to: out) { received, total in
            seen.append(received)
            totals.append(total)
        }
        #expect(bytes == 1_000_000)
        #expect(seen.all.count >= 8 && seen.all.last == 1_000_000)
        #expect(totals.all.allSatisfy { $0 == nil })
    }

    @Test(arguments: [200, 206])
    func streamedChunkStillNeedsAcceptedStatus(status: Int) async throws {
        let fetcher = StreamFetcher(chunkBytes: 400_000, streamingTransport: streamingRangeServer(
            Self.megabyte, pieceBytes: 50_000, rangedStatus: status))
        let out = try makeTempDir().appending(path: "raw.webm")
        #expect(try await fetcher.fetch(.test(length: 1_000_000), to: out) == 1_000_000)
    }

    @Test func streamedChunkWithOtherStatusIsHttpError() async throws {
        let fetcher = StreamFetcher(streamingTransport: streamingRangeServer(Self.megabyte, pieceBytes: 50_000,
                                                                             rangedStatus: 403))
        let out = try makeTempDir().appending(path: "raw.webm")
        await #expect(throws: FetchError.http(403)) {
            try await fetcher.fetch(.test(length: 1_000_000), to: out)
        }
    }

    @Test func streamedChunkLongerThanRequestedStopsWithoutWritingTheExtra() async throws {
        let whole = Self.megabyte
        let fetcher = StreamFetcher(chunkBytes: 100_000, streamingTransport: streamingRangeServer(
            whole, pieceBytes: 30_000, body: { _ in whole }))   // сервер проигнорировал range
        let out = try makeTempDir().appending(path: "raw.webm")
        await #expect(throws: FetchError.lengthMismatch(expected: 100_000, actual: 120_000)) {
            try await fetcher.fetch(.test(length: 1_000_000), to: out)
        }
        #expect(try Data(contentsOf: out).count <= 100_000)
    }

    @Test func streamedChunkShorterThanRequestedIsMismatch() async throws {
        let fetcher = StreamFetcher(chunkBytes: 100_000, streamingTransport: streamingRangeServer(
            Self.megabyte, pieceBytes: 30_000, body: { $0.prefix(70_000) }))
        let out = try makeTempDir().appending(path: "raw.webm")
        await #expect(throws: FetchError.lengthMismatch(expected: 100_000, actual: 70_000)) {
            try await fetcher.fetch(.test(length: 1_000_000), to: out)
        }
    }

    @Test func urlSessionBytesArriveInBoundedPieces() async throws {
        // Тот же адаптер, что в работе, на file:// — без сети.
        let file = try makeTempDir().appending(path: "blob.bin")
        try Self.megabyte.write(to: file)
        let (body, _) = try await StreamFetcher.urlSessionStreaming(URLRequest(url: file))
        var joined = Data()
        var pieces = 0
        for try await piece in body {
            #expect(piece.count <= StreamFetcher.pieceBytes)
            joined.append(piece)
            pieces += 1
        }
        #expect(joined == Self.megabyte)
        #expect(pieces >= 1_000_000 / StreamFetcher.pieceBytes)
    }

    @Test func defaultsKeepTenMebibyteChunksAnd128KBSteps() {
        #expect(StreamFetcher.defaultChunkBytes == 10 * 1024 * 1024)
        #expect(StreamFetcher.progressStepBytes == 128 * 1024)
    }
}

struct DownloadQueueProgressTests {
    @Test func savingOneMegabyteShowsGrowingProgress() async throws {
        let raw = StreamFetcherProgressTests.megabyte   // не аудио: упаковка честно упадёт, нам важна загрузка
        let root = FileManager.default.temporaryDirectory.appending(path: "queue-\(UUID().uuidString)", directoryHint: .isDirectory)
        let store = try LibraryStore(paths: StoragePaths(root: root))
        let queue = DownloadQueue(source: FakeSource(stream: .test(length: Int64(raw.count))), store: store,
                                  covers: CoverStore(paths: store.paths),
                                  fetcher: StreamFetcher(streamingTransport: streamingRangeServer(raw, pieceBytes: 16_384)),
                                  imageTransport: imageServer(redPNG()))
        let states = await collect(await queue.save(.kino))
        let received: [Int64] = states.compactMap {
            if case .downloading(let received, let total) = $0, total == 1_000_000 { return received }
            return nil
        }
        #expect(received.first == 0 && received.last == 1_000_000)
        #expect(received.count >= 8)
        #expect(zip(received, received.dropFirst()).allSatisfy { $0 < $1 })
        #expect(states.last == .failed(.corruptSource))
    }

    @Test func successfulResolveIsTimedInTheLog() async throws {
        let raw = try Data(contentsOf: PackerFixture.url("opus251-10s.webm"))
        let (queue, store) = try makeQueue(raw: raw)
        _ = await collect(await queue.save(.kino))
        let text = try String(contentsOf: DebugLog.fileURL(paths: store.paths), encoding: .utf8)
        let lines = text.split(separator: "\n").map(String.init)
        #expect(lines.count == 1)
        let line = try #require(lines.first)
        #expect(line.firstMatch(of: #/ resolve ok youtube:xK3pQ9mZ2aB \d+\.\ds itag=251 via=save$/#) != nil)
        #expect(!line.contains("googlevideo") && !line.contains("sig="))
    }
}
