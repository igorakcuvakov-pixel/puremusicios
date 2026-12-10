import Foundation
import Synchronization
import Testing
import Core
import Sourcing
@testable import Presentation

/// Источник, который НЕ слышит отмену (как ответ, уже пришедший из сети): отвечает через delay секунд
/// списком для своего запроса и записывает запросы.
final class StubbornSource: MusicSource {
    let replies: [String: (delay: Double, found: [Candidate])]
    private let log = Mutex<[String]>([])
    init(_ replies: [String: (delay: Double, found: [Candidate])]) { self.replies = replies }
    var queries: [String] { log.withLock { $0 } }
    var provider: Provider { .youtube }
    func search(_ query: String) async throws -> [Candidate] {
        log.withLock { $0.append(query) }
        let reply = replies[query] ?? (delay: 0, found: [])
        await Self.sleepIgnoringCancellation(reply.delay)
        return reply.found
    }
    func resolve(providerID: String) async throws -> ResolvedStream { throw SourceError.youtubeNoAudioStream }

    /// Отдельная задача не наследует отмену вызывающего.
    static func sleepIgnoringCancellation(_ seconds: Double) async {
        guard seconds > 0 else { return }
        await Task.detached { try? await Task.sleep(for: .seconds(seconds)) }.value
    }
}

func song(_ id: String, _ title: String) -> Candidate {
    Candidate(provider: .youtube, providerID: id, title: title, artist: "Radiohead", album: nil,
              durationSeconds: 200, thumbnailURL: nil)
}

/// Подсказчик, который НЕ слышит отмену: отвечает через delay секунд «лучшими совпадениями» для своего начала.
final class StubbornSuggester: SuggestionSource {
    let replies: [String: (delay: Double, top: TrackSuggestions)]
    private let log = Mutex<[String]>([])
    init(_ replies: [String: (delay: Double, top: TrackSuggestions)]) { self.replies = replies }
    var prefixes: [String] { log.withLock { $0 } }
    func suggestions(for prefix: String) async throws -> TrackSuggestions {
        log.withLock { $0.append(prefix) }
        let reply = replies[prefix] ?? (delay: 0, top: .empty)
        await StubbornSource.sleepIgnoringCancellation(reply.delay)
        return reply.top
    }
}

/// «Слабая релевантность» живого поиска: ответы на устаревший текст не должны попадать на экран.
@MainActor
struct SearchRelevanceTests {
    let radiohe = song("radiohe-001", "ответ на radiohe")
    let radiohead = song("radiohead-1", "ответ на radiohead")
    let creep = song("9RfVp-GhKfs", "Creep")
    let letDown = song("ZVgHPSyEIqk", "Let Down")

    func top(_ tracks: [Candidate]) -> TrackSuggestions {
        TrackSuggestions(artist: nil, albums: [], tracks: tracks)
    }

    /// Контракт раунда 3: медленный ответ на «radiohe» приходит после быстрого на «radiohead» — на экране
    /// остаётся «radiohead», и в «Лучших совпадениях», и в результатах. Источники отмену не слышат.
    @Test func slowAnswerToAnOlderTextNeverOverwritesTheNewerOne() async throws {
        let source = StubbornSource([
            "radiohe": (delay: 0.3, found: [radiohe]),
            "radiohead": (delay: 0.01, found: [radiohead]),
        ])
        let suggester = StubbornSuggester([
            "radiohe": (delay: 0.3, top: top([radiohe])),
            "radiohead": (delay: 0.01, top: top([creep])),
        ])
        let model = SearchModel(source: source, suggester: suggester, debounce: .milliseconds(20),
                                topDebounce: .milliseconds(20))
        model.query = "radiohe"
        try await waitUntil { source.queries == ["radiohe"] && suggester.prefixes == ["radiohe"] }
        model.query = "radiohead"
        try await waitUntil { model.results == [radiohead] && model.top == top([creep]) }
        try await Task.sleep(for: .milliseconds(450))   // оба ответа на «radiohe» уже пришли
        #expect(source.queries == ["radiohe", "radiohead"])
        #expect(suggester.prefixes == ["radiohe", "radiohead"])
        #expect(model.results == [radiohead])
        #expect(model.top == top([creep]))
        #expect(!model.isSearching && model.message == nil)
    }

    /// Ревью раунда 2, Minor 1: билет отложенного поиска берётся при планировании, а не при старте. Отменённая
    /// задача «radiohe», добравшаяся до старта после Return на «radiohead», не идёт в сеть, ничего не пишет
    /// и не сбрасывает `isSearching` (в раунде 2 она забирала себе новейший номер, и ответ «radiohead» выбрасывался).
    @Test func lateStartOfAnOlderScheduledSearchClaimsNothing() async throws {
        let source = StubbornSource([
            "radiohe": (delay: 0.01, found: [radiohe]),
            "radiohead": (delay: 0.2, found: [radiohead]),
        ])
        let model = SearchModel(source: source, debounce: .seconds(10))
        model.query = "radiohe"
        let staleTicket = model.searchTicket
        model.query = "radiohead"
        let submitted = Task { await model.submit() }
        try await waitUntil { source.queries == ["radiohead"] }
        await model.runSearch("radiohe", ticket: staleTicket)
        #expect(source.queries == ["radiohead"])
        #expect(model.isSearching)
        #expect(model.results.isEmpty)
        await submitted.value
        #expect(model.results == [radiohead])
        #expect(!model.isSearching && model.message == nil)
    }

    /// Отложенный поиск «radiohe», чья задача уже в очереди главного потока, а за ней — «radiohead» и Return:
    /// ответ «radiohe» (источник отмену не слышит) на экран не попадает, `isSearching` не сбрасывает.
    @Test func queuedDebouncedSearchCannotOverwriteANewerSubmit() async throws {
        let source = StubbornSource([
            "radiohe": (delay: 0.01, found: [radiohe]),
            "radiohead": (delay: 0.2, found: [radiohead]),
        ])
        let model = SearchModel(source: source, debounce: .zero)
        model.query = "radiohe"
        let submitted = Task {
            model.query = "radiohead"
            await model.submit()
        }
        try await Task.sleep(for: .milliseconds(100))   // ответ «radiohe» (10 мс) уже пришёл бы
        #expect(model.isSearching)
        #expect(model.results.isEmpty)
        await submitted.value
        try await Task.sleep(for: .milliseconds(100))
        #expect(model.results == [radiohead])
        #expect(!model.isSearching && model.message == nil)
    }

    /// Ревью раунда 2, Minor 4: поиск сравнивает текст без пробелов по краям — пробел в конце не повторяет поиск
    /// и не рвёт идущий. Подсказкам пробел в конце нужен (YouTube: «кино» → «Кинолента», «кино » → песни «Кино»):
    /// для них «кино» и «кино » — разные запросы, а «кино » и «кино  » — один.
    @Test func trailingSpaceDoesNotRepeatTheSearch() async throws {
        let source = StubbornSource(["кино": (delay: 0, found: [kino])])
        let suggester = RecordingSuggester()
        let model = SearchModel(source: source, suggester: suggester, debounce: .milliseconds(20),
                                topDebounce: .milliseconds(20))
        model.query = "кино"
        try await waitUntil { !model.results.isEmpty && model.top == RecordingSuggester.answer("кино") }
        model.query = "кино "
        model.query = "кино  "
        try await waitUntil { model.top == RecordingSuggester.answer("кино ") }
        try await Task.sleep(for: .milliseconds(150))
        #expect(source.queries == ["кино"])
        #expect(suggester.prefixes == ["кино", "кино "])
        #expect(model.results == [kino])
    }

    /// Результаты полного поиска — без треков, уже показанных в «Лучших совпадениях» (по Candidate.id),
    /// в каком бы порядке ни пришли ответы.
    @Test func resultsSkipTracksAlreadyInTop() async throws {
        let source = StubbornSource(["radiohe": (delay: 0, found: [creep, letDown, radiohe])])
        let suggester = StubbornSuggester(["radiohe": (delay: 0.1, top: top([creep]))])
        let model = SearchModel(source: source, suggester: suggester, debounce: .milliseconds(20),
                                topDebounce: .milliseconds(20))
        model.query = "radiohe"
        try await waitUntil { !model.results.isEmpty }
        #expect(model.results == [creep, letDown, radiohe])   // подсказки ещё не пришли
        try await waitUntil { model.top != .empty }
        #expect(model.results == [letDown, radiohe])
        #expect(model.message == nil)
    }

    func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition() {
            guard ContinuousClock.now < deadline else { Issue.record("не дождались"); return }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}
