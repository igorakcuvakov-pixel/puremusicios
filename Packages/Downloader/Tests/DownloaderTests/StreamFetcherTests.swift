import Foundation
import Testing
import Sourcing
@testable import Downloader

struct StreamFetcherTests {
    static let blob = Data((0..<2_500).map { UInt8($0 % 251) })

    @Test func downloadsInRangeChunksAndChecksSize() async throws {
        let log = Recorder<URL>()
        let fetcher = StreamFetcher(chunkBytes: 1_000, transport: rangeServer(Self.blob, log: log))
        let out = try makeTempDir().appending(path: "raw.webm")
        let seen = Recorder<Int64>()
        let bytes = try await fetcher.fetch(.test(length: 2_500), to: out) { received, _ in
            seen.append(received)
        }
        #expect(bytes == 2_500)
        #expect(try Data(contentsOf: out) == Self.blob)
        #expect(log.ranges == ["0-999", "1000-1999", "2000-2499"])
        #expect(seen.all == [0, 1_000, 2_000, 2_500])
    }

    @Test func unknownLengthMeansOneRequestWithoutRange() async throws {
        let log = Recorder<URL>()
        let fetcher = StreamFetcher(chunkBytes: 1_000, transport: rangeServer(Self.blob, log: log))
        let out = try makeTempDir().appending(path: "raw.webm")
        #expect(try await fetcher.fetch(.test(length: nil), to: out) == 2_500)
        #expect(log.ranges == [nil])
        #expect(try Data(contentsOf: out) == Self.blob)
    }

    @Test func httpErrorIsReported() async throws {
        let fetcher = StreamFetcher(transport: rangeServer(Self.blob, status: 403))
        let out = try makeTempDir().appending(path: "raw.webm")
        await #expect(throws: FetchError.http(403)) {
            try await fetcher.fetch(.test(length: 2_500), to: out)
        }
    }

    @Test func cutDownloadIsNotAccepted() async throws {
        let fetcher = StreamFetcher(chunkBytes: 1_000, transport: rangeServer(Self.blob, emptyFrom: 1_000))
        let out = try makeTempDir().appending(path: "raw.webm")
        await #expect(throws: FetchError.lengthMismatch(expected: 2_500, actual: 1_000)) {
            try await fetcher.fetch(.test(length: 2_500), to: out)
        }
    }

    @Test func rangeKeepsSignatureEncoding() {
        let url = StreamFetcher.ranged(ResolvedStream.test(length: 10).url, from: 0, to: 9)
        #expect(url.absoluteString.hasSuffix("sig=AB%3DCD&range=0-9"))
    }

    @Test(arguments: [200, 206])
    func rangedChunkWithExactBodyIsAcceptedOnBothStatuses(status: Int) async throws {
        let log = Recorder<URL>()
        let fetcher = StreamFetcher(chunkBytes: 1_000, transport: rangeServer(Self.blob, log: log, rangedStatus: status))
        let out = try makeTempDir().appending(path: "raw.webm")
        #expect(try await fetcher.fetch(.test(length: 2_500), to: out) == 2_500)
        #expect(try Data(contentsOf: out) == Self.blob)
        #expect(log.ranges == ["0-999", "1000-1999", "2000-2499"])
    }

    @Test func fullFileOn200IsRejectedWhenLargerThanChunk() async throws {
        // 200 с полным файлом на запрос с range: сервер range проигнорировал, длина не сходится.
        let blob = Self.blob
        let transport: StreamFetcher.Transport = { request in
            (blob, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let fetcher = StreamFetcher(chunkBytes: 1_000, transport: transport)
        let out = try makeTempDir().appending(path: "raw.webm")
        await #expect(throws: FetchError.lengthMismatch(expected: 1_000, actual: 2_500)) {
            try await fetcher.fetch(.test(length: 2_500), to: out)
        }
    }

    @Test func rangedChunkWithOtherStatusIsHttpError() async throws {
        let fetcher = StreamFetcher(chunkBytes: 1_000, transport: rangeServer(Self.blob, rangedStatus: 416))
        let out = try makeTempDir().appending(path: "raw.webm")
        await #expect(throws: FetchError.http(416)) {
            try await fetcher.fetch(.test(length: 2_500), to: out)
        }
    }

    @Test func rangedChunkLongerThanRequestedIsRejected() async throws {
        let blob = Self.blob
        let transport: StreamFetcher.Transport = { request in
            (blob, HTTPURLResponse(url: request.url!, statusCode: 206, httpVersion: nil, headerFields: nil)!)
        }
        let fetcher = StreamFetcher(chunkBytes: 1_000, transport: transport)
        let out = try makeTempDir().appending(path: "raw.webm")
        await #expect(throws: FetchError.lengthMismatch(expected: 1_000, actual: 2_500)) {
            try await fetcher.fetch(.test(length: 2_500), to: out)
        }
    }

    @Test func requestsNeverUseCookies() async throws {
        let handled = Recorder<Bool>()
        let blob = Self.blob
        let transport: StreamFetcher.Transport = { request in
            handled.append(request.httpShouldHandleCookies)
            let isRange = request.url!.query?.contains("range=") == true
            let body = isRange ? blob.prefix(1_000) : blob
            return (Data(body), HTTPURLResponse(url: request.url!, statusCode: isRange ? 206 : 200,
                                                httpVersion: nil, headerFields: nil)!)
        }
        let out = try makeTempDir().appending(path: "raw.webm")
        _ = try await StreamFetcher(chunkBytes: 1_000, transport: transport).fetch(.test(length: 1_000), to: out)
        _ = try await StreamFetcher(transport: transport).fetch(.test(length: nil), to: out)
        #expect(handled.all == [false, false])
    }
}
