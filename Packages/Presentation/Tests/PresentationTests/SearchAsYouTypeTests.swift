import Foundation
import Synchronization
import Testing
import Core
import Sourcing
@testable import Presentation

/// Ворота: ответ ждёт, пока тест не вызовет `open()` (синхронизация по событию, а не по часам).
final class Gate: Sendable {
    private let stream: AsyncStream<Void>
    private let continuation: AsyncStream<Void>.Continuation
    init() { (stream, continuation) = AsyncStream.makeStream(of: Void.self) }
    func open() { continuation.yield(); continuation.finish() }
    func wait() async { for await _ in stream { return } }
}

/// Источник, который записывает запросы и отвечает через delay секунд одним и тем же списком.
final class RecordingSource: MusicSource {
    let found: [Candidate]
    let delay: Double
    let gate: Gate?
    private let log = Mutex<[String]>([])
    init(found: [Candidate], delay: Double = 0, gate: Gate? = nil) {
        self.found = found
        self.delay = delay
        self.gate = gate
    }
    var queries: [String] { log.withLock { $0 } }
    var provider: Provider { .youtube }
    func search(_ query: String) async throws -> [Candidate] {
        log.withLock { $0.append(query) }
        if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
        if let gate { await gate.wait() }
        return found
    }
    func resolve(providerID: String) async throws -> ResolvedStream { throw SourceError.youtubeNoAudioStream }
}

/// Подсказчик: на любое начало — артист «<начало>» и трек «top:<начало>»; или ошибка.
final class RecordingSuggester: SuggestionSource {
    let failure: URLError?
    private let log = Mutex<[String]>([])
    init(failure: URLError? = nil) { self.failure = failure }
    var prefixes: [String] { log.withLock { $0 } }
    func suggestions(for prefix: String) async throws -> TrackSuggestions {
        log.withLock { $0.append(prefix) }
        if let failure { throw failure }
        return Self.answer(prefix)
    }

    static func answer(_ prefix: String) -> TrackSuggestions {
        TrackSuggestions(artist: SuggestedArtist(name: prefix, browseID: "UC-\(prefix)", thumbnailURL: nil), albums: [],
                         tracks: [song("top:\(prefix)", "лучшее для \(prefix)")])
    }
}

@MainActor
struct SearchAsYouTypeTests {
    /// Короткая задержка, чтобы тесты шли быстро; «тишина» после — пять задержек.
    static let debounce = Duration.milliseconds(20)
    static let quiet = Duration.milliseconds(150)

    /// Ждать условие не дольше 3 с (без него тест на медленной машине стал бы гадать по таймингу).
    func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition() {
            guard ContinuousClock.now < deadline else { Issue.record("не дождались"); return }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test func fastTypingSearchesOnlyTheFinalQueryOnce() async throws {
        let source = RecordingSource(found: [kino])
        let suggester = RecordingSuggester()
        let model = SearchModel(source: source, suggester: suggester, debounce: Self.debounce, topDebounce: Self.debounce)
        for text in ["к", "ки", "кин", "кино"] { model.query = text }
        try await waitUntil { !model.results.isEmpty }
        try await Task.sleep(for: Self.quiet)
        #expect(source.queries == ["кино"])
        #expect(suggester.prefixes == ["кино"])
        #expect(model.results == [kino])
        #expect(model.top == RecordingSuggester.answer("кино"))
        #expect(!model.isSearching && model.message == nil)
    }

    @Test func typingWithPausesLongerThanDebounceSearchesEachPause() async throws {
        let source = RecordingSource(found: [kino])
        let model = SearchModel(source: source, debounce: Self.debounce, topDebounce: Self.debounce)
        model.query = "ки"
        try await waitUntil { source.queries.count == 1 }
        model.query = "кино"
        try await waitUntil { source.queries.count == 2 }
        try await Task.sleep(for: Self.quiet)
        #expect(source.queries == ["ки", "кино"])
    }

    /// Подсказки — с 1 знака; пробел в начале срезан, пробел в конце оставлен: для YouTube это «слово закончено».
    @Test func singleCharacterDoesNotSearchButSuggests() async throws {
        let source = RecordingSource(found: [kino])
        let suggester = RecordingSuggester()
        let model = SearchModel(source: source, suggester: suggester, debounce: Self.debounce, topDebounce: Self.debounce)
        model.query = " к "
        try await waitUntil { model.top != .empty }
        try await Task.sleep(for: Self.quiet)
        #expect(source.queries.isEmpty)
        #expect(suggester.prefixes == ["к "])
        #expect(model.results.isEmpty && model.message == nil && !model.isSearching)
    }

    @Test func shorteningBelowTwoCharactersClearsStaleResultsAtOnce() async throws {
        let source = RecordingSource(found: [kino])
        let model = SearchModel(source: source, debounce: Self.debounce, topDebounce: Self.debounce)
        model.query = "кино"
        try await waitUntil { !model.results.isEmpty }
        model.query = "к"
        // Сразу, без ожидания: результаты «кино» к запросу «к» не относятся.
        #expect(model.results.isEmpty && model.message == nil && !model.isSearching)
        try await Task.sleep(for: Self.quiet)
        #expect(source.queries == ["кино"])
        #expect(model.results.isEmpty)
    }

    @Test func slowAnswerToAnAbandonedQueryIsDropped() async throws {
        let source = RecordingSource(found: [kino], delay: 0.2)
        let model = SearchModel(source: source, debounce: Self.debounce, topDebounce: Self.debounce)
        model.query = "кино"
        try await waitUntil { model.isSearching && source.queries == ["кино"] }
        model.query = "к"
        #expect(!model.isSearching)
        try await Task.sleep(for: .milliseconds(400))
        #expect(model.results.isEmpty && model.message == nil && !model.isSearching)
    }

    @Test func clearingTheFieldClearsEverythingWithoutRequests() async throws {
        let source = RecordingSource(found: [kino])
        let suggester = RecordingSuggester()
        let model = SearchModel(source: source, suggester: suggester, debounce: Self.debounce, topDebounce: Self.debounce)
        model.query = "кино"
        try await waitUntil { !model.results.isEmpty && model.top != .empty }
        model.query = "  "
        #expect(model.results.isEmpty && model.top == .empty && model.message == nil)
        try await Task.sleep(for: Self.quiet)
        #expect(source.queries == ["кино"])
        #expect(suggester.prefixes == ["кино"])
    }

    @Test func submitCancelsThePendingDebouncedSearch() async throws {
        let source = RecordingSource(found: [kino])
        let suggester = RecordingSuggester()
        let model = SearchModel(source: source, suggester: suggester, debounce: .milliseconds(100))
        model.query = "кино"
        await model.submit()
        #expect(model.results == [kino])
        // «Лучшие совпадения» (свой таймер ~150 мс) остаются блоком над результатами и после Return: ждём их событием.
        try await waitUntil { model.top == RecordingSuggester.answer("кино") }
        try await Task.sleep(for: .milliseconds(300))   // отложенный поиск (100 мс) отменён: второго запроса нет
        #expect(source.queries == ["кино"])
        #expect(suggester.prefixes == ["кино"])
    }

    @Test func settingTheSameTextAgainDoesNothing() async throws {
        let source = RecordingSource(found: [kino])
        let model = SearchModel(source: source, debounce: Self.debounce, topDebounce: Self.debounce)
        model.query = "кино"
        try await waitUntil { !model.results.isEmpty }
        model.query = "кино"
        try await Task.sleep(for: Self.quiet)
        #expect(source.queries == ["кино"])
    }

    @Test func failedSuggestionsAreQuietAndSearchStillSaysWhy() async throws {
        let suggester = RecordingSuggester(failure: URLError(.timedOut))
        let model = SearchModel(source: StubSource(result: .failure(.searchFailed("HTTP 500"))),
                                suggester: suggester, debounce: Self.debounce, topDebounce: Self.debounce)
        model.query = "кино"
        try await waitUntil { model.message != nil }
        try await Task.sleep(for: Self.quiet)
        #expect(suggester.prefixes == ["кино"])
        #expect(model.top == .empty)
        #expect(model.message == "Поиск не удался: HTTP 500")
    }

    @Test func defaultDebounces() {
        #expect(SearchModel.defaultDebounce == .milliseconds(350))
        #expect(SearchModel.defaultTopDebounce == .milliseconds(150))
        #expect(SearchModel.minimumSearchLength == 2)
    }
}
