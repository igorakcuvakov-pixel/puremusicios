import Foundation
import Synchronization
import Testing
@testable import Sourcing

/// Бот-проверка YouTube (стена по IP): отдельная ошибка, без фолбэка YouTubeKit, пауза фоновой сети.
/// Ответы — фикстуры, живых запросов нет.
struct YouTubeBlockTests {
    typealias R = FastPathResolverTests

    /// Часы, которыми двигает тест.
    final class Clock: Sendable {
        let value = Mutex(Date(timeIntervalSince1970: 1_000_000))
        var now: Date { value.withLock { $0 } }
        func advance(_ seconds: TimeInterval) { value.withLock { $0 = $0.addingTimeInterval(seconds) } }
    }

    // MARK: - Классификация ответа

    @Test(arguments: ["player-visionos-login-required", "player-visionos-bot-en"])
    func botCheckFixturesAreRecognised(_ name: String) throws {
        #expect(InnerTubePlayer.isBotCheck(try Fixture.data(name)))
    }

    /// «Подтвердите возраст» — тоже LOGIN_REQUIRED, но не стена сети: фолбэк и честный статус как раньше.
    @Test func ageGateIsNotABotCheck() async throws {
        #expect(!InnerTubePlayer.isBotCheck(try Fixture.data("player-visionos-age-gate")))
        #expect(!InnerTubePlayer.isBotCheck(try Fixture.data("player-visionos-airbag")))
        let age = try Fixture.data("player-visionos-age-gate")
        let server = InnerTubePlayerTests.PlayerServer([(age, 200), (age, 200)])
        let player = InnerTubePlayer(transport: server.transport, visitor: VisitorData())
        await #expect(throws: FastPathError.status("LOGIN_REQUIRED")) { try await player.streamURLs(videoID: "x") }
    }

    /// Первый ответ «не бот» без visitorData — норма: повтор со свежим проходит. Стена — только когда и он отказал.
    @Test func botCheckOnTheRetryIsTheBlock() async throws {
        let bot = try Fixture.data("player-visionos-bot-en")
        let server = InnerTubePlayerTests.PlayerServer([(bot, 200), (bot, 200)])
        let player = InnerTubePlayer(transport: server.transport, visitor: VisitorData())
        await #expect(throws: FastPathError.botCheck) { try await player.streamURLs(videoID: "x") }
        #expect(server.visitors.withLock { $0.count } == 2)
    }

    @Test func http429IsTheBlock() async throws {
        let player = InnerTubePlayer(transport: InnerTubePlayerTests.PlayerServer([(Data(), 429)]).transport,
                                     visitor: VisitorData())
        await #expect(throws: FastPathError.http(429)) { try await player.streamURLs(videoID: "x") }
        #expect(FastPathError.http(429).isBlock && FastPathError.botCheck.isBlock)
        #expect(!FastPathError.http(403).isBlock && !FastPathError.status("LOGIN_REQUIRED").isBlock)
    }

    @Test func sorryRedirectIsTheBlock() async throws {
        let transport: InnerTubeSearch.Transport = { request in
            let sorry = URL(string: "https://www.google.com/sorry/index?continue=x")!
            return (Data("<html>".utf8), HTTPURLResponse(url: sorry, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let player = InnerTubePlayer(transport: transport, visitor: VisitorData())
        await #expect(throws: FastPathError.botCheck) { try await player.streamURLs(videoID: "x") }
    }

    // MARK: - Без фолбэка

    @Test(arguments: [FastPathError.botCheck, FastPathError.http(429)])
    func blockFailsFastWithoutYouTubeKit(_ failure: FastPathError) async throws {
        let calls = R.Calls()
        let block = YouTubeBlock()
        let resolver = Self.resolver(calls, block: block) { throw failure }
        await #expect(throws: SourceError.youtubeBlocked) { try await resolver.playableStream(videoID: "x") }
        await #expect(throws: SourceError.youtubeBlocked) { try await resolver.resolve(videoID: "x") }
        #expect(calls.fastCount == 2 && calls.slowCount == 0)
        #expect(block.isBlocked)
    }

    @Test func realExtractionFailureStaysExtractionAndDoesNotBlock() async throws {
        let block = YouTubeBlock()
        let resolver = YouTubeResolver(fast: { _ in throw FastPathError.status("UNPLAYABLE") },
                                       streamURLs: { _ in throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "x")) },
                                       block: block)
        await #expect(throws: SourceError.self) { try await resolver.resolve(videoID: "x") }
        #expect(!block.isBlocked)
    }

    // MARK: - Пауза

    @Test func windowIsThirtyMinutesAndExpires() {
        #expect(YouTubeBlock.windowSeconds == 30 * 60)
        let clock = Clock()
        let block = YouTubeBlock(now: { clock.now })
        #expect(block.blockedUntil == nil)
        block.markBlocked()
        #expect(block.blockedUntil == clock.now.addingTimeInterval(1800))
        clock.advance(1799)
        #expect(block.isBlocked)
        clock.advance(2)
        #expect(!block.isBlocked && block.blockedUntil == nil)
    }

    @Test func successfulResolveClearsTheBlock() async throws {
        let calls = R.Calls()
        let block = YouTubeBlock()
        block.markBlocked()
        // Тап пользователя при паузе всё равно пробует один раз; удача — пауза снята.
        let resolver = Self.resolver(calls, block: block) { [R.fastAAC, R.fastOpus] }
        _ = try await resolver.playable(videoID: "x")
        #expect(calls.fastCount == 1 && !block.isBlocked)
        block.markBlocked()
        _ = try await resolver.saveStream(videoID: "x")
        #expect(!block.isBlocked)
    }

    @Test func prefetchSkipsTheNetworkWhileBlockedButTapStillTries() async throws {
        let calls = R.Calls()
        let lines = ResolveLogTests.Lines()
        let block = YouTubeBlock()
        let source = YouTubeSource(resolver: Self.resolver(calls, block: block) { [R.fastAAC, R.fastOpus] },
                                   cache: StreamLinkCache(now: { Date(timeIntervalSince1970: 0) }), log: lines.hook)
        block.markBlocked()
        await source.prefetchStream(providerID: "a")
        await source.prefetchStream(providerID: "b")
        #expect(calls.fastCount == 0 && lines.all.withLock { $0 }.isEmpty)
        _ = try await source.playableStream(providerID: "a")          // явное действие
        #expect(calls.fastCount == 1)
        #expect(!block.isBlocked)
        await source.prefetchStream(providerID: "b")                   // пауза снята — пре-резолв снова ходит
        #expect(calls.fastCount == 2)
    }

    @Test func prefetchBlockAnswerStartsThePause() async throws {
        let calls = R.Calls()
        let block = YouTubeBlock()
        let source = YouTubeSource(resolver: Self.resolver(calls, block: block) { throw FastPathError.botCheck },
                                   cache: StreamLinkCache(now: { Date(timeIntervalSince1970: 0) }))
        await source.prefetchStream(providerID: "a")
        #expect(block.isBlocked && calls.slowCount == 0)
        await source.prefetchStream(providerID: "b")
        #expect(calls.fastCount == 1)                                  // второй не пошёл в сеть
    }

    // MARK: - Журнал

    @Test func failureLinesCarryTheFastPathReason() async throws {
        let calls = R.Calls()
        let lines = ResolveLogTests.Lines()
        let source = YouTubeSource(resolver: Self.resolver(calls, block: YouTubeBlock()) { throw FastPathError.botCheck },
                                   cache: StreamLinkCache(now: { Date(timeIntervalSince1970: 0) }), log: lines.hook)
        await #expect(throws: SourceError.youtubeBlocked) { try await source.playableStream(providerID: "a") }
        await #expect(throws: SourceError.youtubeBlocked) { try await source.resolve(providerID: "a") }
        let logged = lines.all.withLock { $0 }
        #expect(logged.count == 2)
        #expect(logged[0].contains("via=stream") && logged[0].hasSuffix("fallback=bot-check"))
        #expect(logged[1].contains("via=save") && logged[1].contains("youtubeBlocked") && logged[1].hasSuffix("fallback=bot-check"))
    }

    @Test func failureLineFormat() {
        let line = ResolveLog.failed(candidateID: "youtube:a", elapsed: .milliseconds(300),
                                     error: SourceError.youtubeExtraction("x"), via: .stream,
                                     fallback: "status-LOGIN_REQUIRED")
        #expect(line.hasSuffix(" fallback=status-LOGIN_REQUIRED"))
        #expect(!ResolveLog.failed(candidateID: "youtube:a", elapsed: .zero, error: URLError(.timedOut), via: .save)
            .contains("fallback="))
    }

    static func resolver(_ calls: R.Calls, block: YouTubeBlock,
                         fast: @escaping @Sendable () throws -> [URL]) -> YouTubeResolver {
        YouTubeResolver(fast: { _ in
            calls.fast.withLock { $0 += 1 }
            return try fast()
        }, streamURLs: { _ in
            calls.slow.withLock { $0 += 1 }
            return [R.U.opus, R.U.aac]
        }, probe: { _ in 206 }, block: block)
    }
}
