import Foundation
import Synchronization
import Testing
import Sourcing
@testable import Presentation

/// Пре-резолвер: пишет, что просили, сколько шло одновременно (максимум), что отменили и что дошло до конца.
final class RecordingPrefetcher: StreamPrefetcher {
    let delay: Duration
    private struct State {
        var firstAskedAt: ContinuousClock.Instant?
        var asked: [String] = []
        var running = 0
        var maxRunning = 0
        var cancelled: [String] = []
        var finished: [String] = []
    }
    private let state = Mutex(State())

    init(delay: Duration = .zero) { self.delay = delay }

    var asked: [String] { state.withLock { $0.asked } }
    var firstAskedAt: ContinuousClock.Instant? { state.withLock { $0.firstAskedAt } }
    var maxRunning: Int { state.withLock { $0.maxRunning } }
    var cancelled: [String] { state.withLock { $0.cancelled } }
    var finished: [String] { state.withLock { $0.finished } }

    func prefetchStream(providerID: String) async {
        state.withLock {
            if $0.firstAskedAt == nil { $0.firstAskedAt = .now }
            $0.asked.append(providerID)
            $0.running += 1
            $0.maxRunning = max($0.maxRunning, $0.running)
        }
        defer { state.withLock { $0.running -= 1 } }
        do {
            try await Task.sleep(for: delay)
            state.withLock { $0.finished.append(providerID) }
        } catch {
            state.withLock { $0.cancelled.append(providerID) }
        }
    }
}

/// Пишет порядок «голов» и ссылок по отдельности, сколько шло одновременно и что отменено (план 19).
final class HeadRecordingPrefetcher: StreamPrefetcher {
    let delay: Duration
    private let state = Mutex<(heads: [String], links: [String], running: Int, maxRunning: Int, cancelled: [String])>(
        ([], [], 0, 0, []))
    init(delay: Duration) { self.delay = delay }
    var heads: [String] { state.withLock { $0.heads } }
    var links: [String] { state.withLock { $0.links } }
    var maxRunning: Int { state.withLock { $0.maxRunning } }
    var cancelled: [String] { state.withLock { $0.cancelled } }

    private func run(_ id: String, head: Bool) async {
        state.withLock {
            if head { $0.heads.append(id) } else { $0.links.append(id) }
            $0.running += 1
            $0.maxRunning = max($0.maxRunning, $0.running)
        }
        defer { state.withLock { $0.running -= 1 } }
        do { try await Task.sleep(for: delay) } catch { state.withLock { $0.cancelled.append(id) } }
    }
    func prefetchStream(providerID: String) async { await run(providerID, head: false) }
    func prefetchHead(providerID: String) async { await run(providerID, head: true) }
}

/// «Лучшие совпадения» с заданными треками.
final class FixedSuggester: SuggestionSource {
    let tracks: [Candidate]
    init(_ tracks: [Candidate]) { self.tracks = tracks }
    func suggestions(for prefix: String) async throws -> TrackSuggestions {
        TrackSuggestions(artist: nil, albums: [], tracks: tracks)
    }
}

/// Пре-резолв верхних результатов (разрешён автором 2026-12-06, спека §8): когда «Лучшие совпадения» и результаты
/// утихли (~400 мс без изменений), ссылки первых трёх треков `top.tracks` и первых трёх `results`, без повторов;
/// не больше двух одновременно; смена текста отменяет.
@MainActor
struct SearchPrefetchTests {
    static let top = (1...4).map { song("top\($0)", "Лучшее \($0)") }
    static let found = [song("top1", "Лучшее 1")] + (1...4).map { song("res\($0)", "Результат \($0)") }

    func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition() {
            guard ContinuousClock.now < deadline else { Issue.record("не дождались"); return }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    func model(_ prefetcher: RecordingPrefetcher, delay: Duration = .milliseconds(40),
               source: RecordingSource = RecordingSource(found: found)) -> SearchModel {
        SearchModel(source: source, suggester: FixedSuggester(Self.top), prefetcher: prefetcher,
                    debounce: .milliseconds(20), topDebounce: .milliseconds(10), prefetchDelay: delay)
    }

    /// План 19: первые куски — у трёх верхних несохранённых строк по рангу (потолок 3: бот-проверка YouTube),
    /// сохранённая пропускается; не больше двух сразу; новый запрос отменяет идущие.
    @Test func headsOfTopThreeInRankOrder() async throws {
        let prefetcher = HeadRecordingPrefetcher(delay: .milliseconds(30))
        let model = SearchModel(source: RecordingSource(found: Self.found), suggester: FixedSuggester(Self.top),
                                prefetcher: prefetcher, debounce: .milliseconds(20), topDebounce: .milliseconds(10),
                                prefetchDelay: .milliseconds(40))
        model.isSaved = { $0.providerID == "top2" }
        model.query = "radiohead"
        try await waitUntil { prefetcher.heads.count == 3 }
        try await Task.sleep(for: .milliseconds(100))
        // Порядок отдачи — ранг (`prefetchPlanSplitsHeadsAndLinks`); порядок старта двух соседних задач группы
        // не определён (та же гонка, что у известного нестабильного `topThreeOfEach…`), поэтому здесь — состав.
        #expect(Set(prefetcher.heads) == ["top1", "top3", "res1"] && prefetcher.heads.count == 3)
        #expect(prefetcher.links.isEmpty && prefetcher.maxRunning <= 2)

        let slow = HeadRecordingPrefetcher(delay: .seconds(5))
        let other = SearchModel(source: RecordingSource(found: Self.found), suggester: FixedSuggester(Self.top),
                                prefetcher: slow, debounce: .milliseconds(20), topDebounce: .milliseconds(10),
                                prefetchDelay: .milliseconds(40))
        other.query = "radiohead"
        try await waitUntil { slow.heads.count == 2 }
        other.query = "radiohead k"
        try await waitUntil { slow.cancelled.count == 2 }
        #expect(Set(slow.cancelled) == ["top1", "top2"])
    }

    /// Потолок пре-резолва — три строки на выдачу (а не ~10), сохранённые в счёт не идут; верхняя — первая.
    @Test func prefetchPlanIsCappedAtThree() {
        let videos = (1...3).map { song("vid\($0)", "Видео \($0)") }
        let plan = SearchModel.prefetchPlan(top: Self.top, results: Array(Self.found.dropFirst()), videos: videos)
        #expect(SearchModel.prefetchTotal == 3)
        #expect(plan.heads == ["top1", "top2", "top3"] && plan.links.isEmpty)
        let skipped = SearchModel.prefetchPlan(top: Self.top, results: Array(Self.found.dropFirst()), videos: videos,
                                               saved: ["top1", "res1"])
        #expect(skipped.heads == ["top2", "top3", "res2"] && skipped.links.isEmpty)
        #expect(SearchModel.prefetchIDs(top: [], results: [], videos: []).isEmpty)
    }

    @Test func topThreeAreFetchedOnceTheListsSettle() async throws {
        let prefetcher = RecordingPrefetcher()
        let model = model(prefetcher)
        model.query = "radiohead"
        try await waitUntil { prefetcher.finished.count == 3 }
        // Потолок три: верхние строки «Лучших совпадений»; «top1» в выдаче поиска — тот же трек, без повтора.
        // Идут по два сразу, порядок старта соседних задач не определён: первые двое — «top1», «top2».
        let asked = prefetcher.asked
        #expect(asked.count == 3 && Set(asked) == ["top1", "top2", "top3"])
        #expect(Set(asked.prefix(2)) == ["top1", "top2"])
        try await Task.sleep(for: .milliseconds(150))
        #expect(prefetcher.asked.count == 3)   // списки не менялись — повторов нет
    }

    /// Задержка — с последнего изменения списков: top утих раньше, но пришли результаты — ждём заново.
    /// Результаты заперты воротами; ворота открываются, когда top давно показан и его таймер уже отсчитал часть задержки.
    /// Без перезапуска пре-резолв стартовал бы к «top + задержка» (раньше «открытие + задержка»); с ним — не раньше.
    @Test func waitsForTheListsToQuietDown() async throws {
        let prefetcher = RecordingPrefetcher()
        let gate = Gate()
        let delay = Duration.milliseconds(1500)
        let model = model(prefetcher, delay: delay, source: RecordingSource(found: Self.found, gate: gate))
        model.query = "radiohead"
        try await waitUntil { !model.top.tracks.isEmpty }
        try await Task.sleep(for: .milliseconds(500))
        #expect(model.results.isEmpty)
        let opened = ContinuousClock.now
        gate.open()
        try await waitUntil { prefetcher.finished.count == 3 }
        let first = try #require(prefetcher.firstAskedAt)
        #expect(first - opened >= delay)
        #expect(Set(prefetcher.asked) == ["top1", "top2", "top3"])
    }

    @Test func atMostTwoAtOnce() async throws {
        let prefetcher = RecordingPrefetcher(delay: .milliseconds(60))
        let model = model(prefetcher)
        model.query = "radiohead"
        try await waitUntil { prefetcher.finished.count == 3 }
        #expect(prefetcher.maxRunning == 2)
    }

    /// Новый текст — прежний пре-резолв отменён (и идущие запросы, и ещё не начатые).
    @Test func queryChangeCancelsThePrefetch() async throws {
        let prefetcher = RecordingPrefetcher(delay: .seconds(5))
        let model = model(prefetcher)
        model.query = "radiohead"
        try await waitUntil { prefetcher.asked.count == 2 }
        model.query = "radiohead k"
        try await waitUntil { prefetcher.cancelled.count == 2 }
        #expect(Set(prefetcher.cancelled) == ["top1", "top2"])
        #expect(prefetcher.finished.isEmpty)
        try await Task.sleep(for: .milliseconds(100))
        // Третий из прежних так и не начат: новый пре-резолв (те же списки) снова занят первыми двумя.
        #expect(!prefetcher.asked.contains("top3"))
    }

    /// Ссылка в поле и короткий текст — пре-резолва нет.
    @Test func linksAndShortTextAreNotPrefetched() async throws {
        let prefetcher = RecordingPrefetcher()
        let model = SearchModel(source: RecordingSource(found: Self.found), suggester: FixedSuggester(Self.top),
                                links: FakeLinkSource(track: { _ in SearchLinkTests.airbag }), prefetcher: prefetcher,
                                debounce: .milliseconds(20), topDebounce: .milliseconds(10),
                                prefetchDelay: .milliseconds(20))
        model.query = "https://youtu.be/jNY_wLukVW0"
        try await waitUntil { model.link == .track(SearchLinkTests.airbag) }
        try await Task.sleep(for: .milliseconds(120))
        #expect(prefetcher.asked.isEmpty)
    }
}
