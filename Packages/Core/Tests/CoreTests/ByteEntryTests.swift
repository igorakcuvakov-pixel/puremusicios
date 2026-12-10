import Foundation
import Testing
@testable import Core

@Suite(.serialized, .cleansTemp)
struct ByteEntryTests {
    static let data = ByteStoreTests.data
    static let key = ByteStoreTests.key()
    static let primary = "rr1---sn-a.googlevideo.com"

    static func link(_ host: String = primary, mirror: String? = nil) -> ByteLink {
        ByteLink(url: URL(string: "https://\(host)/videoplayback?itag=251")!,
                 mirrors: mirror.map { [URL(string: "https://\($0)/videoplayback?itag=251")!] } ?? [],
                 contentLength: Int64(data.count))
    }
    static func source(_ link: ByteLink = link()) -> ByteSource { ByteSource(key: key, link: link, durationSeconds: 10) }
    static func entry(_ net: FakeNet) -> ByteEntry {
        ByteStore(directory: TempFiles.url("bytes"), transport: net.transport, pause: { _ in }).entry(key)
    }
    static func overlaps(_ ranges: [Range<Int64>]) -> Bool {
        let sorted = ranges.sorted { $0.lowerBound < $1.lowerBound }
        return zip(sorted, sorted.dropFirst()).contains { $0.upperBound > $1.lowerBound }
    }

    /// Первый кусок — 64 КБ, дальше подряд крупнее; байты те же, что у сервера.
    @Test func ladderStartsSmall() async throws {
        let net = FakeNet(Self.data)
        let entry = Self.entry(net)
        let handle = entry.open(Self.source(), priority: .playback)
        try await entry.waitComplete()
        handle.close()
        #expect(net.requests.map(\.range) == [0..<65_536, 65_536..<262_144, 262_144..<300_000])
        #expect(Data(entry.read(at: 0, count: 300_000)) == Self.data)
        #expect(entry.isComplete)
    }

    /// Первый кусок гонится с зеркалом: основной ответил 503 — байты от зеркала, дальше — основной хост.
    @Test func firstChunkRacesTheMirror() async throws {
        let net = FakeNet(Self.data, status: { host, nth in host == Self.primary && nth == 0 ? 503 : nil })
        let entry = Self.entry(net)
        let handle = entry.open(Self.source(Self.link(mirror: "rr1---sn-b.googlevideo.com")), priority: .playback)
        try await entry.waitComplete()
        handle.close()
        #expect(Set(net.requests.filter { $0.range.lowerBound == 0 }.map(\.host)) == [Self.primary, "rr1---sn-b.googlevideo.com"])
        #expect(net.requests.filter { $0.range.lowerBound > 0 }.allSatisfy { $0.host == Self.primary })
        #expect(Data(entry.read(at: 0, count: 300_000)) == Self.data)
    }

    /// Гейт S19: перемотка плеера — снова 64 КБ с гонкой основного хоста и зеркала; дальше подряд — основной, крупнее.
    @Test func playbackSeekStartsSmallAndRaces() async throws {
        let mirror = "rr1---sn-b.googlevideo.com"
        let net = FakeNet(Self.data)
        let entry = Self.entry(net)
        try entry.ingest(Self.data.prefix(65_536), at: 0, length: Int64(Self.data.count))
        let handle = entry.open(Self.source(Self.link(mirror: mirror)), priority: .playback, focus: 200_000)
        try await entry.wait(for: 200_000..<300_000)
        handle.close()
        let seek = net.requests.filter { $0.range.lowerBound == 200_000 }
        #expect(Set(seek.map(\.host)) == [Self.primary, mirror])
        #expect(seek.allSatisfy { $0.range == 200_000..<265_536 })
        #expect(net.requests.contains { $0.range.lowerBound == 265_536 && $0.host == Self.primary })
    }

    /// Сохранение после перефокуса — со 192 КБ и без гонки (лишние байты зеркала — только ради звука).
    @Test func saveJumpDoesNotRace() async throws {
        let mirror = "rr1---sn-b.googlevideo.com"
        let net = FakeNet(Self.data)
        let entry = Self.entry(net)
        try entry.ingest(Self.data.prefix(65_536), at: 0, length: Int64(Self.data.count))
        let handle = entry.open(Self.source(Self.link(mirror: mirror)), priority: .save, focus: 100_000)
        try await entry.wait(for: 100_000..<300_000)
        handle.close()
        #expect(net.requests.first == FakeNet.Request(host: Self.primary, range: 100_000..<296_608))
        #expect(!net.requests.contains { $0.host == mirror })
    }

    /// Требование «склейка»: плеер и сохранение одновременно — одна загрузка, ни один байт не запрошен дважды.
    @Test func twoClientsShareOneDownload() async throws {
        let net = FakeNet(Self.data, delay: .milliseconds(1))
        let entry = Self.entry(net)
        let play = entry.open(Self.source(), priority: .playback)
        let save = entry.open(Self.source(), priority: .save)
        async let a: Void = entry.waitComplete()
        async let b: Void = entry.waitComplete()
        _ = try await (a, b)
        play.close()
        save.close()
        #expect(!Self.overlaps(net.requests.map(\.range)))
        #expect(net.requests.reduce(0) { $0 + $1.range.count } == Self.data.count)
    }

    /// Требование «присоединение»: сохранение качает с начала; плеер встал далеко впереди — следующий запрос
    /// с его места, оборванный кусок не теряется, лишнего — не больше одной порции.
    @Test func playbackJoinsASaveInFlight() async throws {
        let net = FakeNet(Self.data, piece: 4_096, delay: .milliseconds(2))
        let entry = Self.entry(net)
        let save = entry.open(Self.source(), priority: .save)
        try await entry.wait(for: 0..<65_536)
        let play = entry.open(nil, priority: .playback, focus: 280_000)
        try await entry.wait(for: 280_000..<300_000)
        #expect(entry.contiguous(from: 0) < 280_000)
        try await entry.waitComplete()
        play.close()
        save.close()
        #expect(net.requests.contains { $0.range.lowerBound == 280_000 })
        #expect(net.served <= Self.data.count + 4_096)
    }

    /// 403 посреди загрузки — одна новая ссылка через refresh, загрузка продолжается с места.
    @Test func refreshesTheLinkOnceOn403() async throws {
        let net = FakeNet(Self.data, status: { host, nth in host == "old.googlevideo.com" && nth >= 1 ? 403 : nil })
        let refreshes = Count()
        let entry = Self.entry(net)
        let handle = entry.open(Self.source(Self.link("old.googlevideo.com")), priority: .save, refresh: {
            refreshes.bump()
            return Self.link("new.googlevideo.com")
        })
        try await entry.waitComplete()
        handle.close()
        #expect(refreshes.current == 1)
        #expect(Data(entry.read(at: 0, count: 300_000)) == Self.data)
    }

    /// Временные сбои — три повтора, потом ошибка ждущим; новый focus сбрасывает сбой и докачивает.
    @Test func retriesThenFailsThenRecovers() async throws {
        let net = FakeNet(Self.data, status: { _, nth in nth < 4 ? 503 : nil })
        let entry = Self.entry(net)
        let handle = entry.open(Self.source(), priority: .playback)
        await #expect(throws: ByteFetchError.http(503)) { try await entry.wait(for: 0..<1) }
        #expect(net.requests.count == 4)
        #expect(entry.failure == .http(503))
        handle.focus(at: 0)
        try await entry.waitComplete()
        handle.close()
        #expect(entry.failure == nil)
    }

    /// Предел клиента (первый кусок поиска): только 64 КБ; второй такой же клиент — без запросов.
    @Test func headLimitFetchesOnlyTheFirstChunk() async throws {
        let net = FakeNet(Self.data)
        let entry = Self.entry(net)
        for _ in 0..<2 {
            let handle = entry.open(Self.source(), priority: .prefetch, limit: ByteStore.headBytes)
            try await entry.wait(for: 0..<ByteStore.headBytes)
            handle.close()
        }
        #expect(net.requests.map(\.range) == [0..<65_536])
    }

    /// Ушёл единственный клиент посреди загрузки — запрос оборван, петля стоит, полученное осталось.
    @Test func closingKeepsWhatArrived() async throws {
        let net = FakeNet(Self.data, piece: 4_096, delay: .milliseconds(3))
        let entry = Self.entry(net)
        let handle = entry.open(Self.source(), priority: .prefetch)
        try await entry.wait(for: 0..<100_000)
        handle.close()
        try await waitUntil { entry.isIdle }
        let kept = entry.ranges.count
        #expect(kept >= 100_000 && kept < Int64(Self.data.count))
        let requests = net.requests.count
        try await Task.sleep(for: .milliseconds(100))
        #expect(net.requests.count == requests)
    }

    /// Истёкшая ссылка обновляется до запроса, а не после 403.
    @Test func expiredLinkIsRefreshedFirst() async throws {
        let net = FakeNet(Self.data)
        let refreshes = Count()
        let entry = Self.entry(net)
        let stale = ByteLink(url: URL(string: "https://old.googlevideo.com/v")!, contentLength: Int64(Self.data.count),
                             expires: Date(timeIntervalSinceNow: -10))
        let handle = entry.open(Self.source(stale), priority: .save, refresh: {
            refreshes.bump()
            return Self.link()
        })
        try await entry.waitComplete()
        handle.close()
        #expect(refreshes.current == 1)
        #expect(net.requests.allSatisfy { $0.host == Self.primary })
    }
}
