import Foundation
import Synchronization
import Testing
import Core
@testable import Player

/// Предзагрузка (план 19 → 2026-12-08): порядок полос, перестановка при переходе, гигабайт с вытеснением, пауза
/// и предел в час к YouTube, сеть и энергосбережение, попадание в кэш, срок ссылки. Сеть — только фейки.
@MainActor @Suite(.serialized, .cleansTemp)
struct StreamPrefetchTests {
    /// Подменные часы: двигает тест (и пауза пейсера).
    final class Clock: Sendable {
        private let date = Mutex(Date(timeIntervalSince1970: 1_800_000_000))
        var now: Date { date.withLock { $0 } }
        func advance(_ seconds: TimeInterval) { date.withLock { $0 = $0.addingTimeInterval(seconds) } }
        func advance(_ duration: Duration) {
            advance(Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18)
        }
    }

    /// Что просили у «сети»: порядок, сколько одновременно.
    final class Calls: Sendable {
        let order = Mutex<[String]>([])
        let inFlight = Mutex(0)
        let peak = Mutex(0)
        var all: [String] { order.withLock { $0 } }
        func begin(_ id: String) {
            order.withLock { $0.append(id) }
            let now = inFlight.withLock { $0 += 1; return $0 }
            peak.withLock { $0 = max($0, now) }
        }
        func end() { inFlight.withLock { $0 -= 1 } }
    }

    static let data = StreamFixtures.ffmpeg
    static let wifi = PrefetchConditions(network: .unmetered, active: true)
    static let cellular = PrefetchConditions(network: .metered, active: true)
    /// Таймер простоя не будит — только `poke` (тест сам двигает часы).
    static let neverWake: @Sendable (Duration) async throws -> Void = { _ in try await Task.sleep(for: .seconds(3_600)) }

    static func request(_ v: String, duration: Double = 10) -> StreamRequest {
        StreamRequest(id: "youtube:\(v)", title: v, artist: nil, durationSeconds: duration, artworkURL: nil)
    }

    static func link(_ request: StreamRequest, expires: Date? = nil, opus: Bool = true) -> StreamLink {
        let id = String(request.id.dropFirst("youtube:".count))
        let source = ByteSource(key: ByteKey(videoID: id, itag: "251"),
                                link: ByteLink(url: URL(string: "https://rr1---sn-a.googlevideo.com/videoplayback?id=\(id)")!,
                                               contentLength: Int64(data.count), expires: expires),
                                durationSeconds: 10)
        return StreamLink(url: StreamPlaybackTests.fixture, durationSeconds: request.durationSeconds,
                          bytes: opus ? source : nil)
    }

    /// Ссылки из «сети»: считает вызовы, держит каждую `hold` мс.
    static func links(_ calls: Calls, clock: Clock? = nil, expiresIn: TimeInterval? = nil, hold: Int = 0,
                      fail: Set<String> = []) -> PrefetchLinks {
        PrefetchLinks(resolve: { request in
            calls.begin(request.id)
            if hold > 0 { try? await Task.sleep(for: .milliseconds(hold)) }
            calls.end()
            guard !fail.contains(request.id) else { return nil }
            return link(request, expires: expiresIn.map { (clock?.now ?? Date()).addingTimeInterval($0) })
        })
    }

    static func make(store: ByteStore, links: PrefetchLinks, clock: Clock = Clock(),
                     conditions: PrefetchConditions = wifi, budget: Int64 = StreamPrefetch.defaultBudget,
                     gap: TimeInterval = 0, cap: Int = 1_000, ledgerURL: URL? = nil,
                     held: @escaping @MainActor () -> Bool = { false }) -> StreamPrefetch {
        let pacer = PrefetchPacer(gap: gap, hourlyCap: cap, now: { clock.now }, sleep: { clock.advance($0) })
        return StreamPrefetch(store: store, links: links, pacer: pacer, budget: budget, ledgerURL: ledgerURL,
                              conditions: conditions, held: held, now: { clock.now }, idleSleep: neverWake)
    }

    func waitUntil(_ seconds: Double = 5, _ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .milliseconds(Int(seconds * 1_000))
        while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(10)) }
    }

    func settle() async { try? await Task.sleep(for: .milliseconds(150)) }

    // MARK: - План и порядок

    /// Полоса очереди — все потоки после текущего, по порядку, не больше 12; треки библиотеки — не её дело.
    @Test func windowTakesStreamsAfterCurrent() throws {
        var entries = (0..<20).map { QueueEntry(.stream(Self.request("v\($0)"))) }
        entries[6] = QueueEntry(.track(try EngineFixtures.makeLibrary([("t", 0.2, 48_000)]).1[0]))
        let window = StreamPrefetch.window(queue: entries, after: 4)
        #expect(window.map(\.id) == ([5] + Array(7..<18)).map { "youtube:v\($0)" })
        #expect(StreamPrefetch.window(queue: entries, after: 19).isEmpty)
        #expect(StreamPrefetch.window(queue: entries, after: nil, count: 2).map(\.id) == ["youtube:v0", "youtube:v1"])
    }

    /// План: открытая страница, очередь, Главная, исполнители, остальное; повтор — по важной полосе; не YouTube — мимо.
    @Test func planOrdersLanesAndDedupes() {
        let prefetch = Self.make(store: StreamFixtures.store(), links: Self.links(Calls()), conditions: .init())
        defer { prefetch.stop() }
        prefetch.update(.rest, [Self.request("r1")])
        prefetch.update(.artists, [Self.request("a1"), Self.request("h1")])
        prefetch.update(.home, [Self.request("h1"), Self.request("h2")])
        prefetch.update(.queue, [Self.request("q1"), StreamRequest(id: "yandex:9", title: "y", artist: nil,
                                                                    durationSeconds: 1, artworkURL: nil)])
        prefetch.update(.focus, [Self.request("f1"), Self.request("q1")])
        #expect(prefetch.plan.map(\.id) == ["f1", "q1", "h1", "h2", "a1", "r1"].map { "youtube:\($0)" })
    }

    /// По сотовой сети — только ссылки, ближним, по плану, строго по одному.
    @Test func resolvesInPlanOrderOneAtATime() async {
        let calls = Calls()
        let prefetch = Self.make(store: StreamFixtures.store(), links: Self.links(calls, hold: 30),
                                 conditions: Self.cellular)
        defer { prefetch.stop() }
        prefetch.update(.home, ["h1", "h2"].map { Self.request($0) })
        prefetch.update(.queue, ["q1"].map { Self.request($0) })
        prefetch.update(.artists, ["a1"].map { Self.request($0) })
        await waitUntil { calls.all.count == 4 }
        #expect(calls.all == ["q1", "h1", "h2", "a1"].map { "youtube:\($0)" })
        #expect(calls.peak.withLock { $0 } == 1)
    }

    /// Переход на страницу: её треки — вперёд; идущая закачка менее важного обрывается (скачанное остаётся),
    /// потом дочищается своим чередом.
    @Test func focusJumpsAheadAndInterruptsLessImportant() async {
        let server = GatedServer(Self.data, holdFrom: 100_000)
        let store = StreamFixtures.store(server.transport)
        let calls = Calls()
        let prefetch = Self.make(store: store, links: Self.links(calls))
        defer { prefetch.stop() }
        prefetch.update(.home, ["h1", "h2"].map { Self.request($0) })
        await waitUntil { prefetch.active == "youtube:h1" && store.entry(ByteKey(videoID: "h1", itag: "251")).ranges.count > 0 }
        prefetch.update(.focus, [Self.request("f1")])
        await waitUntil { prefetch.active == "youtube:f1" }
        #expect(prefetch.active == "youtube:f1")
        #expect(store.entry(ByteKey(videoID: "h1", itag: "251")).ranges.count > 0)      // начатое не пропало
        server.release()
        await waitUntil { ["f1", "h1", "h2"].allSatisfy { store.complete(videoID: $0) != nil } }
        #expect(["f1", "h1", "h2"].allSatisfy { store.complete(videoID: $0) != nil })
        #expect(prefetch.log.filter { $0.hasPrefix("bytes:") } .prefix(2) == ["bytes:youtube:h1", "bytes:youtube:f1"])
    }

    // MARK: - Гигабайт

    /// Предел места: сначала вытесняется давнее, которого нет в плане; нужное важнее не трогается ради менее важного.
    @Test func budgetEvictsOldestUnwantedAndNeverWantedForLess() async {
        let store = StreamFixtures.store(GatedServer(Self.data).transport)
        let size = Int64(Self.data.count)
        let prefetch = Self.make(store: store, links: Self.links(Calls()), budget: size * 5 / 2)
        defer { prefetch.stop() }
        prefetch.update(.home, ["a", "b"].map { Self.request($0) })
        await waitUntil { store.complete(videoID: "a") != nil && store.complete(videoID: "b") != nil }
        await waitUntil { prefetch.usedBytes == 2 * size }
        #expect(prefetch.usedBytes == 2 * size)
        // Новый день: a и b больше не в плане — уходят по давности (a раньше b).
        prefetch.update(.home, ["c", "d"].map { Self.request($0) })
        await waitUntil { store.complete(videoID: "c") != nil && store.complete(videoID: "d") != nil }
        #expect(store.complete(videoID: "c") != nil && store.complete(videoID: "d") != nil)
        #expect(store.complete(videoID: "a") == nil && store.complete(videoID: "b") == nil)
        #expect(prefetch.log.filter { $0.hasPrefix("evict:") } == ["evict:a", "evict:b"])
        // e не влезает: c и d важнее — их не трогаем, e ждёт.
        prefetch.update(.home, ["c", "d", "e"].map { Self.request($0) })
        await settle()
        #expect(store.complete(videoID: "e") == nil)
        #expect(store.complete(videoID: "c") != nil && store.complete(videoID: "d") != nil)
        #expect(prefetch.usedBytes <= size * 5 / 2)
    }

    /// Гигабайт по умолчанию — ровно 1 ГБ (решение пользователя).
    @Test func defaultBudgetIsOneGigabyte() {
        #expect(StreamPrefetch.defaultBudget == 1_000_000_000)
    }

    /// «Очистить»: скачанное предзагрузкой — с диска, счёт — в ноль; список переживает перезапуск.
    @Test func clearAndLedgerSurviveRestart() async {
        let store = StreamFixtures.store(GatedServer(Self.data).transport)
        let ledger = TempFiles.url("ledger", suffix: ".json")
        let size = Int64(Self.data.count)
        let first = Self.make(store: store, links: Self.links(Calls()), ledgerURL: ledger)
        first.update(.home, ["a", "b"].map { Self.request($0) })
        await waitUntil { first.usedBytes == 2 * size }
        first.stop()
        let second = Self.make(store: store, links: Self.links(Calls()), conditions: .init(), ledgerURL: ledger)
        defer { second.stop() }
        await second.refreshUsage()
        #expect(second.usedBytes == 2 * size)
        #expect(second.clear() == 2 * size)
        #expect(second.usedBytes == 0)
        #expect(store.complete(videoID: "a") == nil && store.complete(videoID: "b") == nil)
    }

    // MARK: - Замена звука

    /// Звук трека заменили: прежний ключ (a) — псевдоним нового, его скачанное — старая версия. Забыть: байты с диска,
    /// счёт меньше, из плана (даже если полоса снова принесёт его в этом запуске); остальное не тронуто.
    @Test func forgetDropsBytesOfAReplacedSource() async {
        let store = StreamFixtures.store(GatedServer(Self.data).transport)
        let size = Int64(Self.data.count)
        let calls = Calls()
        let prefetch = Self.make(store: store, links: Self.links(calls))
        defer { prefetch.stop() }
        prefetch.update(.home, ["a", "b"].map { Self.request($0) })
        await waitUntil { prefetch.usedBytes == 2 * size }
        #expect(store.complete(videoID: "a") != nil)
        prefetch.forget(["youtube:a", "yandex:5"])
        #expect(store.complete(videoID: "a") == nil)                     // старая версия — с диска
        #expect(store.complete(videoID: "b") != nil)
        #expect(prefetch.usedBytes == size)
        #expect(prefetch.plan.map(\.id) == ["youtube:b"])
        #expect(prefetch.log.contains("forget:a"))
        prefetch.update(.home, ["a", "b", "c"].map { Self.request($0) })  // полоса собралась до смены псевдонимов
        await waitUntil { store.complete(videoID: "c") != nil }
        await settle()
        #expect(prefetch.plan.map(\.id) == ["youtube:b", "youtube:c"])
        #expect(store.complete(videoID: "a") == nil)
        #expect(calls.all.filter { $0 == "youtube:a" }.count == 1)       // заново не добывается
    }

    /// Забыли то, что сейчас качается: закачка обрывается, и её начатое тоже уходит с диска.
    @Test func forgetInterruptsAndDropsRunningDownload() async {
        let server = GatedServer(Self.data, holdFrom: 100_000)
        let store = StreamFixtures.store(server.transport)
        let prefetch = Self.make(store: store, links: Self.links(Calls()))
        defer { prefetch.stop() }
        prefetch.update(.home, ["a"].map { Self.request($0) })
        let key = ByteKey(videoID: "a", itag: "251")
        await waitUntil { prefetch.active == "youtube:a" && store.entry(key).ranges.count > 0 }
        #expect(store.entry(key).ranges.count > 0)
        prefetch.forget(["youtube:a"])
        await waitUntil { prefetch.active == nil }
        #expect(prefetch.active == nil)                                  // закачка оборвана
        server.release()                                                 // запись отпускает соединение
        await waitUntil { prefetch.log.contains("forget:a") }
        #expect(prefetch.log.contains("forget:a"))
        #expect(store.entry(key).ranges.count == 0)                      // начатое — с диска
        #expect(prefetch.usedBytes == 0)
        #expect(prefetch.plan.isEmpty)
    }

    // MARK: - Вежливость к YouTube

    /// Пейсер: по одному, пауза после предыдущего, предел в час — сверх него запрос не делается.
    @Test func pacerSerialGapAndHourlyCap() async throws {
        let clock = Clock()
        let slept = Mutex<[Duration]>([])
        let pacer = PrefetchPacer(gap: 5, hourlyCap: 3, now: { clock.now }, sleep: { d in
            slept.withLock { $0.append(d) }
            clock.advance(d)
        })
        #expect(try await pacer.run { 1 } == 1)
        #expect(pacer.nextSlot() == clock.now.addingTimeInterval(5))
        #expect(try await pacer.run { 2 } == 2)
        #expect(slept.withLock { $0 } == [.seconds(5)])
        clock.advance(10)
        #expect(try await pacer.run { 3 } == 3)
        #expect(slept.withLock { $0 }.count == 1)                    // пауза уже прошла сама
        #expect(pacer.spentThisHour == 3)
        let start = clock.now
        #expect(try await pacer.run { 4 } == nil)                     // час исчерпан: запроса нет
        #expect(pacer.nextSlot()! > start)
        clock.advance(3_600)
        #expect(try await pacer.run { 5 } == 5)
    }

    /// Пейсер держит очередь: два одновременных запроса не пересекаются.
    @Test func pacerNeverOverlaps() async throws {
        let pacer = PrefetchPacer(gap: 0, hourlyCap: 100)
        let calls = Calls()
        async let a: Int? = pacer.run {
            calls.begin("a")
            try await Task.sleep(for: .milliseconds(50))
            calls.end()
            return 1
        }
        async let b: Int? = pacer.run {
            calls.begin("b")
            try await Task.sleep(for: .milliseconds(50))
            calls.end()
            return 2
        }
        _ = try await (a, b)
        #expect(calls.peak.withLock { $0 } == 1)
    }

    /// Предзагрузка ждёт паузу и предел в час: сверх предела — ни одного запроса, пока не пройдёт час.
    @Test func prefetchHonoursGapAndHourlyCap() async {
        let clock = Clock()
        let calls = Calls()
        let prefetch = Self.make(store: StreamFixtures.store(), links: Self.links(calls, clock: clock, expiresIn: 21_600),
                                 clock: clock, conditions: Self.cellular, gap: 5, cap: 2)
        defer { prefetch.stop() }
        prefetch.update(.home, ["a", "b", "c", "d"].map { Self.request($0) })
        await waitUntil { calls.all.count == 1 }
        await settle()
        #expect(calls.all == ["youtube:a"])                            // b ждёт паузу
        clock.advance(5)
        prefetch.poke()
        await waitUntil { calls.all.count == 2 }
        clock.advance(5)
        prefetch.poke()
        await settle()
        #expect(calls.all.count == 2)                                  // предел часа
        clock.advance(3_600)
        prefetch.poke()
        await waitUntil { calls.all.count == 3 }
        #expect(calls.all == ["youtube:a", "youtube:b", "youtube:c"])
    }

    /// Пауза сети YouTube (бот-проверка): ничего не начинается.
    @Test func heldStartsNothing() async {
        let calls = Calls()
        let held = Mutex(true)
        let prefetch = Self.make(store: StreamFixtures.store(), links: Self.links(calls), held: { held.withLock { $0 } })
        defer { prefetch.stop() }
        prefetch.update(.home, [Self.request("a")])
        await settle()
        #expect(calls.all.isEmpty)
        held.withLock { $0 = false }
        prefetch.poke()
        await waitUntil { !calls.all.isEmpty }
        #expect(calls.all == ["youtube:a"])
    }

    // MARK: - Сеть, энергия, занятость

    /// Файлы — только по безлимитной сети; сотовая — ссылки; офлайн, фон, энергосбережение, чужая загрузка — ничего.
    @Test func networkPowerAndBusyGates() async {
        let store = StreamFixtures.store(GatedServer(Self.data).transport)
        let calls = Calls()
        let prefetch = Self.make(store: store, links: Self.links(calls), conditions: .init())
        defer { prefetch.stop() }
        prefetch.update(.home, [Self.request("a")])
        for blocked in [PrefetchConditions(network: .offline, active: true),
                        PrefetchConditions(network: .unmetered, active: false),
                        PrefetchConditions(network: .unmetered, lowPower: true, active: true),
                        PrefetchConditions(network: .unmetered, active: true, busy: true)] {
            prefetch.conditions = blocked
            await settle()
            #expect(calls.all.isEmpty)
        }
        prefetch.conditions = Self.cellular
        await waitUntil { calls.all.count == 1 }
        await settle()
        #expect(calls.all == ["youtube:a"] && store.complete(videoID: "a") == nil)   // ссылка есть, файла нет
        prefetch.conditions = PrefetchConditions(network: .unmetered, active: true, keepsBytes: false)
        await settle()
        #expect(store.complete(videoID: "a") == nil)                  // без своего движка байты не нужны
        prefetch.conditions = Self.wifi
        await waitUntil { store.complete(videoID: "a") != nil }
        #expect(store.complete(videoID: "a") != nil)
    }

    /// Пользователь начал загрузку или тап — идущая закачка обрывается сразу, потом продолжается с места.
    @Test func busyInterruptsRunningDownload() async {
        let server = GatedServer(Self.data, holdFrom: 100_000)
        let store = StreamFixtures.store(server.transport)
        let prefetch = Self.make(store: store, links: Self.links(Calls()))
        defer { prefetch.stop() }
        prefetch.update(.queue, [Self.request("a")])
        await waitUntil { prefetch.active == "youtube:a" }
        prefetch.conditions.busy = true
        await waitUntil { prefetch.active == nil }
        #expect(prefetch.active == nil)
        let partial = store.entry(ByteKey(videoID: "a", itag: "251")).ranges.count
        #expect(partial > 0 && partial < Int64(Self.data.count))
        server.release()
        prefetch.conditions.busy = false
        await waitUntil { store.complete(videoID: "a") != nil }
        #expect(store.complete(videoID: "a") != nil)
    }

    // MARK: - Ссылки: срок и сбои

    /// Ссылка живёт до expire − длительность − 5 мин; протухла — добывается заново (файла нет — сотовая сеть).
    @Test func linkTTLExpiryResolvesAgain() async {
        let clock = Clock()
        let calls = Calls()
        let prefetch = Self.make(store: StreamFixtures.store(), links: Self.links(calls, clock: clock, expiresIn: 1_000),
                                 clock: clock, conditions: Self.cellular)
        defer { prefetch.stop() }
        prefetch.update(.home, [Self.request("a", duration: 100)])
        await waitUntil { calls.all.count == 1 }
        clock.advance(500)                                             // свежа до +600
        prefetch.poke()
        await settle()
        #expect(calls.all.count == 1)
        clock.advance(200)
        prefetch.poke()
        await waitUntil { calls.all.count == 2 }
        #expect(calls.all == ["youtube:a", "youtube:a"])
    }

    /// Сбой — пауза для этого трека (офлайн без петли), остальные идут; через `retryAfter` — снова.
    @Test func failureBacksOffThenRetries() async {
        let clock = Clock()
        let calls = Calls()
        let prefetch = Self.make(store: StreamFixtures.store(),
                                 links: Self.links(calls, clock: clock, expiresIn: 21_600, fail: ["youtube:a"]),
                                 clock: clock, conditions: Self.cellular)
        defer { prefetch.stop() }
        prefetch.update(.home, ["a", "b"].map { Self.request($0) })
        await waitUntil { calls.all.count == 2 }
        await settle()
        #expect(calls.all == ["youtube:a", "youtube:b"])
        clock.advance(StreamPrefetch.retryAfter + 1)
        prefetch.poke()
        await waitUntil { calls.all.count == 3 }
        #expect(calls.all.last == "youtube:a")
    }

    /// Не Opus — файла нет, качать нечего: ссылка добыта один раз, байты не просятся.
    @Test func nonOpusIsResolvedOnceAndNotDownloaded() async {
        let calls = Calls()
        let store = StreamFixtures.store()
        let links = PrefetchLinks(resolve: { request in
            calls.begin(request.id)
            calls.end()
            return Self.link(request, expires: Date().addingTimeInterval(21_600), opus: false)
        })
        let prefetch = Self.make(store: store, links: links)
        defer { prefetch.stop() }
        prefetch.update(.home, [Self.request("aac")])
        await waitUntil { calls.all.count == 1 }
        await settle()
        #expect(calls.all == ["youtube:aac"] && !prefetch.log.contains("bytes:youtube:aac"))
    }

    /// Свежая ссылка из кэша — файл качается без нового resolve.
    @Test func cachedLinkSkipsResolve() async {
        let calls = Calls()
        let store = StreamFixtures.store(GatedServer(Self.data).transport)
        let links = PrefetchLinks(resolve: { request in
            calls.begin(request.id)
            calls.end()
            return Self.link(request)
        }, cached: { request in Self.link(request) })
        let prefetch = Self.make(store: store, links: links)
        defer { prefetch.stop() }
        prefetch.update(.home, [Self.request("a")])
        await waitUntil { store.complete(videoID: "a") != nil }
        #expect(store.complete(videoID: "a") != nil && calls.all.isEmpty)
    }
}
