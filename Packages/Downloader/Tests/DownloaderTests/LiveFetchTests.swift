import Foundation
import Testing
import Sourcing
@testable import Downloader

/// Живая сеть: `PLASTINKA_LIVE=1 swift test --filter Live`.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["PLASTINKA_LIVE"] == "1", "нужна сеть: PLASTINKA_LIVE=1"))
struct LiveFetchTests {
    @Test func downloadsRealAudioStream() async throws {
        let stream = try await YouTubeResolver().resolve(videoID: "dQw4w9WgXcQ")
        let out = try makeTempDir().appending(path: "raw.\(stream.fileExtension)")
        let started = ContinuousClock.now
        let seen = Recorder<Int64>()
        let bytes = try await StreamFetcher().fetch(stream, to: out) { received, _ in seen.append(received) }
        print("LIVE fetch: itag \(stream.formatID), \(bytes) Б за \(ContinuousClock.now - started), прогресс \(seen.all.count) раз")
        #expect(bytes == stream.contentLength)
        #expect(seen.all.count > Int(bytes / StreamFetcher.progressStepBytes))   // внутри куска, не только в конце
        #expect(zip(seen.all, seen.all.dropFirst()).allSatisfy { $0 < $1 })
        let head = [UInt8](try Data(contentsOf: out).prefix(8))
        if stream.fileExtension == "webm" {
            #expect(Array(head.prefix(4)) == [0x1A, 0x45, 0xDF, 0xA3])   // EBML
        } else {
            #expect(Array(head[4..<8]) == Array("ftyp".utf8))
        }
    }
}
