import Foundation
import Synchronization
import Testing
@testable import Sourcing

/// Кэш ссылок потока по videoId: только память, до expire − (dur + 5 мин), сброс при смене сети.
struct StreamLinkCacheTests {
    typealias U = YouTubeStreamPickerTests

    /// Часы, которые двигает тест.
    final class Clock: Sendable {
        let value = Mutex(Date(timeIntervalSince1970: 0))
        var now: @Sendable () -> Date { { self.value.withLock { $0 } } }
        func set(_ seconds: TimeInterval) { value.withLock { $0 = Date(timeIntervalSince1970: seconds) } }
    }

    static func link(_ query: String) -> URL {
        URL(string: "https://rr3---sn-fixture.googlevideo.com/videoplayback?\(query)&c=VISIONOS&sig=AB%3DCD")!
    }

    static let aac = link("expire=1000&itag=140&mime=audio%2Fmp4&clen=4662030&dur=100.000")
    static let opus = link("expire=1000&itag=251&mime=audio%2Fwebm&clen=4882214&dur=100.000")

    @Test func linksLiveUntilExpiryMinusSongAndMargin() {
        let clock = Clock()
        let cache = StreamLinkCache(now: clock.now)
        cache.store([Self.aac, Self.opus], for: "a")
        // 1000 − 100 (песня) − 300 (запас) = 600.
        clock.set(599)
        #expect(cache.urls(for: "a") == [Self.aac, Self.opus])
        clock.set(600)
        #expect(cache.urls(for: "a") == nil)
        clock.set(0)
        #expect(cache.urls(for: "a") == nil)   // просроченная запись удалена, а не спрятана
    }

    @Test func linksWithoutExpiryOrAlreadyStaleAreNotKept() {
        let clock = Clock()
        let cache = StreamLinkCache(now: clock.now)
        cache.store([Self.link("itag=140&dur=100")], for: "no-expire")
        #expect(cache.urls(for: "no-expire") == nil)
        clock.set(700)
        cache.store([Self.aac], for: "stale")
        #expect(cache.urls(for: "stale") == nil)
    }

    /// Ссылки привязаны к IP (ip=): другая сеть — всё сбрасывается. Первый отчёт монитора — только точка отсчёта.
    @Test func networkChangeFlushesEverything() {
        let cache = StreamLinkCache(now: Clock().now)
        cache.store([Self.aac], for: "a")
        cache.networkChanged(to: "satisfied en0 192.168.1.1")
        #expect(cache.urls(for: "a") != nil)
        cache.networkChanged(to: "satisfied en0 192.168.1.1")
        #expect(cache.urls(for: "a") != nil)
        cache.networkChanged(to: "satisfied en0,utun4 10.8.0.1")   // включили VPN
        #expect(cache.urls(for: "a") == nil)
    }

    @Test func forgetDropsOneVideo() {
        let cache = StreamLinkCache(now: Clock().now)
        cache.store([Self.aac], for: "a")
        cache.store([Self.aac], for: "b")
        cache.forget("a")
        #expect(cache.urls(for: "a") == nil)
        #expect(cache.urls(for: "b") != nil)
    }

    // MARK: - В источнике

    final class Calls: Sendable {
        let resolves = Mutex(0)
        let probes = Mutex<[Int]>([])
        var count: Int { resolves.withLock { $0 } }
    }

    static func source(_ calls: Calls, clock: Clock, probeStatus: Int = 206,
                       lines: ResolveLogTests.Lines? = nil) -> YouTubeSource {
        YouTubeSource(resolver: YouTubeResolver(fast: { _ in
            calls.resolves.withLock { $0 += 1 }
            return [Self.aac, Self.opus]
        }, streamURLs: { _ in [] }, probe: { _ in
            calls.probes.withLock { $0.append(probeStatus) }
            return probeStatus
        }), cache: StreamLinkCache(now: clock.now), log: lines?.hook)
    }

    /// Повторный тап — из кэша, без сети; в журнале path=cache.
    @Test func secondTapIsServedFromTheCache() async throws {
        let calls = Calls()
        let lines = ResolveLogTests.Lines()
        let source = Self.source(calls, clock: Clock(), lines: lines)
        let first = try await source.playableStream(providerID: "a")
        let second = try await source.playableStream(providerID: "a")
        #expect(calls.count == 1)
        #expect(!first.fromCache && second.fromCache)
        #expect(second.url == Self.aac && second.durationSeconds == 100)
        let logged = lines.all.withLock { $0 }
        #expect(logged.count == 2 && logged[1].hasSuffix("itag=140 via=stream path=cache"))
    }

    /// Ссылка из кэша не сыграла (403 после смены IP, истекла): забыть и добыть заново.
    @Test func forgottenStreamIsResolvedAgain() async throws {
        let calls = Calls()
        let source = Self.source(calls, clock: Clock())
        _ = try await source.playableStream(providerID: "a")
        source.forgetStream(providerID: "a")
        let again = try await source.playableStream(providerID: "a")
        #expect(calls.count == 2 && !again.fromCache)
    }

    /// Сохранение после прослушки — те же ссылки (251), но хвост выбранной проверяется: в кэше бывают
    /// непроверенные ссылки пре-резолва.
    @Test func saveAfterListenReusesTheLinksWithAProbe() async throws {
        let calls = Calls()
        let source = Self.source(calls, clock: Clock())
        _ = try await source.playableStream(providerID: "a")
        let saved = try await source.resolve(providerID: "a")
        #expect(saved.formatID == "251" && saved.resolvePath == .cache)
        #expect(calls.count == 1)
        #expect(calls.probes.withLock { $0.count } == 2)   // 140 при прослушке, 251 перед сохранением
    }

    @Test func staleCachedLinkForSaveIsResolvedAgain() async throws {
        let calls = Calls()
        let source = Self.source(calls, clock: Clock(), probeStatus: 403)
        // Быстрый путь не пройдёт проверку (403) → фолбэк пуст → ошибка; но сначала кладём в кэш вручную.
        source.cache.store([Self.aac, Self.opus], for: "a")
        await #expect(throws: SourceError.youtubeNoAudioStream) { try await source.resolve(providerID: "a") }
        #expect(source.cache.urls(for: "a") == nil)
        #expect(calls.count == 1)
    }
}
