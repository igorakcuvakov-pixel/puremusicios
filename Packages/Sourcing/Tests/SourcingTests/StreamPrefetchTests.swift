import Foundation
import Synchronization
import Testing
import Core
@testable import Sourcing

/// Пре-резолв (разрешён автором 2026-12-06, спека §8): только ссылки через VISIONOS, без медиа и без YouTubeKit;
/// результат — в кэш ссылок, тап по треку берёт его без сети.
struct StreamPrefetchTests {
    typealias C = StreamLinkCacheTests

    final class Calls: Sendable {
        let fast = Mutex(0), slow = Mutex(0), probes = Mutex(0)
        var fastCount: Int { fast.withLock { $0 } }
        var slowCount: Int { slow.withLock { $0 } }
        var probeCount: Int { probes.withLock { $0 } }
    }

    static func source(_ calls: Calls, lines: ResolveLogTests.Lines,
                       fast: @escaping @Sendable () throws -> [URL] = { [C.aac, C.opus] }) -> YouTubeSource {
        YouTubeSource(resolver: YouTubeResolver(fast: { _ in
            calls.fast.withLock { $0 += 1 }
            return try fast()
        }, streamURLs: { _ in
            calls.slow.withLock { $0 += 1 }
            return [C.aac]
        }, probe: { _ in
            calls.probes.withLock { $0 += 1 }
            return 206
        }), cache: StreamLinkCache(now: { Date(timeIntervalSince1970: 0) }), log: lines.hook)
    }

    @Test func prefetchedLinkMakesTheTapInstant() async throws {
        let calls = Calls()
        let lines = ResolveLogTests.Lines()
        let source = Self.source(calls, lines: lines)
        await source.prefetchStream(providerID: "a")
        #expect(calls.fastCount == 1 && calls.probeCount == 0 && calls.slowCount == 0)   // никаких медиа
        let stream = try await source.playableStream(providerID: "a")
        #expect(stream.fromCache && stream.url == C.aac)
        #expect(calls.fastCount == 1)
        let logged = lines.all.withLock { $0 }
        #expect(logged.count == 2)
        #expect(logged[0].wholeMatch(of: #/resolve ok youtube:a \d+\.\ds itag=140 via=visionos-pre/#) != nil)
        #expect(logged[1].hasSuffix("via=stream path=cache"))
    }

    /// Предзагрузка читает добытое из кэша без сети; не добыто — nil (и никакого запроса).
    @Test func cachedStreamReadsWithoutNetwork() async throws {
        let calls = Calls()
        let source = Self.source(calls, lines: ResolveLogTests.Lines())
        #expect(source.cachedStream(providerID: "a") == nil)
        #expect(calls.fastCount == 0)
        await source.prefetchStream(providerID: "a")
        let cached = try #require(source.cachedStream(providerID: "a"))
        #expect(cached.fromCache && cached.url == C.aac && calls.fastCount == 1)
    }

    @Test func alreadyCachedIsNotFetchedAgain() async throws {
        let calls = Calls()
        let source = Self.source(calls, lines: ResolveLogTests.Lines())
        _ = try await source.playableStream(providerID: "a")
        await source.prefetchStream(providerID: "a")
        #expect(calls.fastCount == 1)
    }

    /// Быстрый путь не дал ссылку — без фолбэка: YouTubeKit (6–7 с CPU) ради догадки не зовём.
    @Test func failedPrefetchNeverFallsBack() async throws {
        let calls = Calls()
        let lines = ResolveLogTests.Lines()
        let source = Self.source(calls, lines: lines, fast: { throw FastPathError.status("LOGIN_REQUIRED") })
        await source.prefetchStream(providerID: "a")
        #expect(calls.slowCount == 0)
        #expect(source.cache.urls(for: "a") == nil)
        let logged = lines.all.withLock { $0 }
        #expect(logged.count == 1 && logged[0].hasSuffix("via=visionos-pre error=status-LOGIN_REQUIRED"))
    }

    /// Отмена (сменили текст поиска) — не ошибка и не строка журнала.
    @Test func cancelledPrefetchIsSilent() async throws {
        let calls = Calls()
        let lines = ResolveLogTests.Lines()
        let source = Self.source(calls, lines: lines, fast: { throw CancellationError() })
        await source.prefetchStream(providerID: "a")
        #expect(lines.all.withLock { $0 }.isEmpty)
    }

    /// План 19: первый кусок — один Range-запрос 64 КБ в хранилище; повтор той же строки — без сети.
    @Test func headIsFetchedOnce() async throws {
        let calls = Calls()
        let ranges = Mutex<[String]>([])
        let store = ByteStore(directory: FileManager.default.temporaryDirectory.appending(path: "head-\(UUID().uuidString)"),
                              transport: { request in
            ranges.withLock { $0.append(request.value(forHTTPHeaderField: "Range") ?? "нет") }
            let body = AsyncThrowingStream<Data, Error> { c in
                c.yield(Data(count: 65_536))
                c.finish()
            }
            let response = HTTPURLResponse(url: request.url!, statusCode: 206, httpVersion: nil,
                                           headerFields: ["Content-Range": "bytes 0-65535/4882214"])!
            return (body, response)
        }, pause: { _ in })
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let base = Self.source(calls, lines: ResolveLogTests.Lines())
        let source = YouTubeSource(searcher: base.searcher, resolver: base.resolver, cache: base.cache, bytes: store)
        await source.prefetchHead(providerID: "a")
        await source.prefetchHead(providerID: "a")
        #expect(calls.fastCount == 1 && calls.probeCount == 0)
        #expect(ranges.withLock { $0 } == ["bytes=0-65535"])
        #expect(store.entry(ByteKey(videoID: "a", itag: "251")).contains(0..<65_536))
    }

    /// Без хранилища «голова» — только ссылка (прежний пре-резолв), без медиа.
    @Test func headWithoutStoreIsJustTheLink() async throws {
        let calls = Calls()
        let source = Self.source(calls, lines: ResolveLogTests.Lines())
        await source.prefetchHead(providerID: "a")
        #expect(calls.fastCount == 1 && calls.probeCount == 0 && source.cache.urls(for: "a") != nil)
    }

    @Test func youTubeSourceIsAPrefetcher() {
        let prefetcher: any StreamPrefetcher = YouTubeSource()
        #expect(prefetcher is YouTubeSource)
    }
}
