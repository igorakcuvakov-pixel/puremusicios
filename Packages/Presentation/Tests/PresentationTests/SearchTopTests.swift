import Foundation
import Testing
import Core
import Sourcing
@testable import Presentation

/// «Лучшие совпадения»: подсказки-треки над результатами.
@MainActor
struct SearchTopTests {
    let radiohead = SuggestedArtist(name: "Radiohead", browseID: "UCr_iyUANcn9OX_yy9piYoLw", thumbnailURL: nil)

    func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition() {
            guard ContinuousClock.now < deadline else { Issue.record("не дождались"); return }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    /// Подсказки дешёвые и идут с короткой задержкой — раньше полного поиска.
    @Test func topArrivesBeforeTheSearchDebounce() async throws {
        let source = RecordingSource(found: [kino])
        let suggester = RecordingSuggester()
        // Поиск ждёт 10 с — заведомо дольше теста: порядок не зависит от загрузки машины.
        let model = SearchModel(source: source, suggester: suggester, debounce: .seconds(10),
                                topDebounce: .milliseconds(20))
        model.query = "radiohe"
        try await waitUntil { model.top != .empty }
        #expect(model.top == RecordingSuggester.answer("radiohe"))
        #expect(source.queries.isEmpty)
        await model.submit()
        #expect(source.queries == ["radiohe"])
        #expect(!model.results.isEmpty)
    }

    /// Тап по артисту: текст — имя, полный поиск сразу и один раз; «Лучшие совпадения» — для имени.
    @Test func searchArtistSearchesTheNameNowAndOnce() async throws {
        let source = RecordingSource(found: [kino])
        let suggester = RecordingSuggester()
        // Поиск ждёт 10 с — заведомо дольше теста: сам по себе он не придёт, ищет только тап.
        let model = SearchModel(source: source, suggester: suggester, debounce: .seconds(10),
                                topDebounce: .milliseconds(20))
        model.query = "radiohe"
        try await waitUntil { model.top != .empty }
        await model.searchArtist(radiohead)
        #expect(model.query == "Radiohead")
        #expect(model.results == [kino])
        #expect(source.queries == ["Radiohead"])
        // Отложенный поиск «Radiohead», запланированный сменой текста, вытеснен тапом: его билет устарел.
        await model.runSearch("Radiohead", ticket: model.searchTicket - 1)
        #expect(source.queries == ["Radiohead"])
        try await waitUntil { model.top == RecordingSuggester.answer("Radiohead") }
        #expect(suggester.prefixes == ["radiohe", "Radiohead"])
    }

    @Test func withoutSuggesterTopStaysEmpty() async throws {
        let source = RecordingSource(found: [kino])
        let model = SearchModel(source: source, debounce: .milliseconds(20), topDebounce: .milliseconds(20))
        model.query = "кино"
        try await waitUntil { !model.results.isEmpty }
        #expect(model.top == .empty)
    }
}
