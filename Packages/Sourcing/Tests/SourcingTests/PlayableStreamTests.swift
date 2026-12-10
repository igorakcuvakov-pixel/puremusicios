import Foundation
import Testing
import Synchronization
@testable import Sourcing

struct PlayableStreamTests {
    typealias U = YouTubeStreamPickerTests

    @Test func pickerTakesAAC140EvenWhenOpusIsThere() throws {
        let s = try YouTubeStreamPicker.playable(from: [U.video, U.opus, U.aac])
        #expect(s == PlayableStream(url: U.aac, durationSeconds: 225.054))
    }

    @Test func pickerWithout140IsNoAudioStream() {
        #expect(throws: SourceError.youtubeNoAudioStream) {
            try YouTubeStreamPicker.playable(from: [U.video, U.opus])
        }
        #expect(throws: SourceError.youtubeNoAudioStream) {
            try YouTubeStreamPicker.playable(from: [])
        }
    }

    @Test func pickerWithoutDurParameterHasNoDuration() throws {
        let s = try YouTubeStreamPicker.playable(from: [U.url("itag=140&mime=audio%2Fmp4")])
        #expect(s.durationSeconds == nil)
    }

    @Test func resolverGivesAAC140() async throws {
        let resolver = YouTubeResolver(streamURLs: { _ in [U.opus, U.aac] })
        #expect(try await resolver.playableStream(videoID: "xK3pQ9mZ2aB").url == U.aac)
    }

    @Test func resolverWithout140IsNoAudioStream() async {
        let resolver = YouTubeResolver(streamURLs: { _ in [U.opus] })
        await #expect(throws: SourceError.youtubeNoAudioStream) {
            try await resolver.playableStream(videoID: "xK3pQ9mZ2aB")
        }
    }

    @Test func networkFailureStaysURLError() async {
        let resolver = YouTubeResolver(streamURLs: { _ in throw URLError(.notConnectedToInternet) })
        await #expect(throws: URLError(.notConnectedToInternet)) {
            try await resolver.playableStream(videoID: "xK3pQ9mZ2aB")
        }
    }

    @Test func genuineFailureIsExtraction() async {
        let resolver = YouTubeResolver(streamURLs: { _ in
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "x"))
        })
        do {
            _ = try await resolver.playableStream(videoID: "xK3pQ9mZ2aB")
            Issue.record("ждали ошибку")
        } catch SourceError.youtubeExtraction(let detail) {
            #expect(detail.contains("dataCorrupted"))
        } catch {
            Issue.record("ждали youtubeExtraction, получили \(error)")
        }
    }

    @Test func hungExtractionTimesOutAsNetwork() async {
        // Как зависший YouTubeKit на устройстве: не отвечает и отмену не слышит.
        let resolver = YouTubeResolver(streamURLs: { _ in
            await withUnsafeContinuation { (_: UnsafeContinuation<Void, Never>) in }
            return []
        }, playableTimeout: 0.2)
        let started = ContinuousClock.now
        await #expect(throws: URLError(.timedOut)) {
            try await resolver.playableStream(videoID: "xK3pQ9mZ2aB")
        }
        #expect(ContinuousClock.now - started < .seconds(5))
    }

    @Test func defaultTimeoutIsThirtySeconds() {
        #expect(YouTubeResolver.playableTimeoutSeconds == 30)
    }

    @Test func youTubeSourceIsStreamingSource() async throws {
        let source: any StreamingSource = YouTubeSource(resolver: YouTubeResolver(streamURLs: { _ in [U.aac] }))
        #expect(try await source.playableStream(providerID: "xK3pQ9mZ2aB").url == U.aac)
    }
}

struct DeadlineTests {
    @Test func fastOperationWins() async throws {
        let started = ContinuousClock.now
        #expect(try await Deadline.run(seconds: 10) { 42 } == 42)
        #expect(ContinuousClock.now - started < .seconds(2))   // таймер погашен, не спим до срока
    }

    @Test func operationErrorPassesThrough() async {
        await #expect(throws: SourceError.youtubeNoAudioStream) {
            try await Deadline.run(seconds: 10) { () async throws -> Int in throw SourceError.youtubeNoAudioStream }
        }
    }

    @Test func callerCancellationEndsTheWaitAtOnce() async {
        let waiting = Task {
            try await Deadline.run(seconds: 30) { () async throws -> Int in
                await withUnsafeContinuation { (_: UnsafeContinuation<Void, Never>) in }
                return 1
            }
        }
        try? await Task.sleep(for: .milliseconds(50))
        let started = ContinuousClock.now
        waiting.cancel()
        let result = await waiting.result
        #expect(ContinuousClock.now - started < .seconds(5))
        #expect(throws: CancellationError.self) { try result.get() }
    }

    @Test func alreadyCancelledCallerDoesNotWait() async {
        let waiting = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await Deadline.run(seconds: 30) { () async throws -> Int in
                await withUnsafeContinuation { (_: UnsafeContinuation<Void, Never>) in }
                return 1
            }
        }
        let result = await waiting.result
        #expect(throws: CancellationError.self) { try result.get() }
    }
}

struct ResolveLogTests {
    typealias U = YouTubeStreamPickerTests

    final class Lines: Sendable {
        let all = Mutex<[String]>([])
        var hook: @Sendable (String) -> Void { { line in self.all.withLock { $0.append(line) } } }
    }

    @Test func successfulStreamResolveIsTimedWithoutURL() async throws {
        let lines = Lines()
        let source = YouTubeSource(resolver: YouTubeResolver(streamURLs: { _ in [U.opus, U.aac] }), log: lines.hook)
        _ = try await source.playableStream(providerID: "xK3pQ9mZ2aB")
        let logged = lines.all.withLock { $0 }
        #expect(logged.count == 1)
        let line = try #require(logged.first)
        #expect(line.wholeMatch(of: #/resolve ok youtube:xK3pQ9mZ2aB \d+\.\ds itag=140 via=stream path=youtubekit/#) != nil)
        #expect(!line.contains("googlevideo") && !line.contains("http"))
    }

    /// Путь и причина фолбэка видны в журнале: на телефоне по ним видно, как часто VISIONOS подводит.
    @Test func streamResolvePathIsLogged() async throws {
        let lines = Lines()
        let fast = YouTubeSource(resolver: YouTubeResolver(fast: { _ in [U.aac] }, streamURLs: { _ in [] },
                                                           probe: { _ in 206 }), log: lines.hook)
        _ = try await fast.playableStream(providerID: "a")
        let fallback = YouTubeSource(resolver: YouTubeResolver(fast: { _ in throw FastPathError.status("LOGIN_REQUIRED") },
                                                               streamURLs: { _ in [U.aac] }), log: lines.hook)
        _ = try await fallback.playableStream(providerID: "b")
        let logged = lines.all.withLock { $0 }
        #expect(logged.count == 2)
        #expect(logged[0].hasSuffix("itag=140 via=stream path=visionos"))
        #expect(logged[1].hasSuffix("itag=140 via=stream path=youtubekit fallback=status-LOGIN_REQUIRED"))
    }

    /// Сохранение: путь и причина — в самом ResolvedStream (строку пишет очередь загрузок).
    @Test func saveResolveCarriesItsPath() async throws {
        let source = YouTubeSource(resolver: YouTubeResolver(fast: { _ in throw FastPathError.probe(403) },
                                                             streamURLs: { _ in [U.opus, U.aac] }))
        let stream = try await source.resolve(providerID: "a")
        #expect(stream.formatID == "251")
        #expect(stream.resolvePath == .youtubekit && stream.fallbackReason == "probe-403")
        #expect(ResolveLog.ok(candidateID: "youtube:a", elapsed: .milliseconds(400), itag: "251", via: .save,
                              path: .visionos) == "resolve ok youtube:a 0.4s itag=251 via=save path=visionos")
    }

    @Test func failedStreamResolveIsLoggedWithCodeOnly() async {
        let lines = Lines()
        let failing = URLError(.timedOut, userInfo: [NSURLErrorFailingURLStringErrorKey: "https://rr1---sn-x.googlevideo.com/videoplayback?sig=1"])
        let source = YouTubeSource(resolver: YouTubeResolver(streamURLs: { _ in throw failing }), log: lines.hook)
        _ = try? await source.playableStream(providerID: "xK3pQ9mZ2aB")
        let logged = lines.all.withLock { $0 }
        #expect(logged.count == 1)
        #expect(logged.first?.hasPrefix("resolve failed youtube:xK3pQ9mZ2aB ") == true)
        #expect(logged.first?.hasSuffix("via=stream error=urlerror -1001") == true)
        #expect(logged.first?.contains("googlevideo") == false)
    }

    @Test func secondsHaveOneDecimalAndADot() {
        #expect(ResolveLog.seconds(.milliseconds(2_345)) == "2.3")
        #expect(ResolveLog.ok(candidateID: "youtube:a", elapsed: .seconds(30), itag: "251", via: .save)
                == "resolve ok youtube:a 30.0s itag=251 via=save")
    }
}
