import Foundation
import Testing
import Core
import Sourcing
@testable import Presentation

struct StubSource: MusicSource {
    let result: Result<[Candidate], SourceError>
    var provider: Provider { .youtube }
    func search(_ query: String) async throws -> [Candidate] { try result.get() }
    func resolve(providerID: String) async throws -> ResolvedStream { throw SourceError.youtubeNoAudioStream }
}

@MainActor
struct SearchModelTests {
    @Test func resultsArriveAndBlankQueryIsIgnored() async {
        let model = SearchModel(source: StubSource(result: .success([kino])))
        model.query = "   "
        await model.submit()
        #expect(model.results.isEmpty && model.message == nil)
        model.query = "кино звезда"
        await model.submit()
        #expect(model.results == [kino] && model.message == nil && !model.isSearching)
    }

    @Test func emptyAndFailedSearchesSayWhy() async {
        let empty = SearchModel(source: StubSource(result: .success([])))
        empty.query = "абвгд"
        await empty.submit()
        #expect(empty.message == "Ничего не нашлось")

        let failed = SearchModel(source: StubSource(result: .failure(.searchFailed("HTTP 500"))))
        failed.query = "кино"
        await failed.submit()
        #expect(failed.results.isEmpty && failed.message == "Поиск не удался: HTTP 500")
    }

    @Test func networkErrorsAreHonestRussian() {
        #expect(SearchModel.describe(URLError(.notConnectedToInternet)) == "Нет сети")
        let unreachable = "YouTube не отвечает — проверь сеть или VPN"
        #expect(SearchModel.describe(URLError(.timedOut)) == unreachable)
        #expect(SearchModel.describe(URLError(.networkConnectionLost)) == unreachable)
        #expect(SearchModel.describe(URLError(.cannotFindHost)) == unreachable)
        #expect(SearchModel.describe(URLError(.cannotConnectToHost)) == unreachable)
        #expect(SearchModel.describe(URLError(.dnsLookupFailed)) == unreachable)
    }
}

/// Источник с задержкой и исходом на каждый запрос.
struct ScriptedSource: MusicSource {
    struct Reply: Sendable {
        var delay: Double
        var outcome: Result<[Candidate], Error>
    }
    let replies: [String: Reply]
    var provider: Provider { .youtube }
    func search(_ query: String) async throws -> [Candidate] {
        let reply = replies[query]!
        try await Task.sleep(for: .seconds(reply.delay))
        return try reply.outcome.get()
    }
    func resolve(providerID: String) async throws -> ResolvedStream { throw SourceError.youtubeNoAudioStream }
}

@MainActor
struct SearchModelRaceTests {
    private let older = Candidate(provider: .youtube, providerID: "old-id-0001", title: "Старый", artist: "А",
                                  album: nil, durationSeconds: 10, thumbnailURL: nil)
    private let newer = Candidate(provider: .youtube, providerID: "new-id-0001", title: "Новый", artist: "Б",
                                  album: nil, durationSeconds: 10, thumbnailURL: nil)

    @Test func olderSlowResponseCannotOverwriteNewerResults() async throws {
        let model = SearchModel(source: ScriptedSource(replies: [
            "старый": .init(delay: 0.4, outcome: .success([older])),
            "новый": .init(delay: 0.05, outcome: .success([newer])),
        ]))
        model.query = "старый"
        let first = Task { await model.submit() }
        try await Task.sleep(for: .seconds(0.05))
        model.query = "новый"
        let second = Task { await model.submit() }

        await second.value
        #expect(model.results == [newer])
        #expect(!model.isSearching)

        // Старый ответ приходит последним: он ничего не пишет и флаг не трогает.
        await first.value
        #expect(model.results == [newer])
        #expect(model.message == nil)
        #expect(!model.isSearching)
    }

    @Test func isSearchingStaysTrueWhileNewestSearchRuns() async throws {
        let model = SearchModel(source: ScriptedSource(replies: [
            "быстрый": .init(delay: 0.05, outcome: .success([older])),
            "долгий": .init(delay: 0.4, outcome: .success([newer])),
        ]))
        model.query = "быстрый"
        let first = Task { await model.submit() }
        try await Task.sleep(for: .seconds(0.01))
        model.query = "долгий"
        let second = Task { await model.submit() }
        await first.value
        #expect(model.isSearching)   // первый закончился, второй (последний) ещё идёт
        await second.value
        #expect(!model.isSearching)
        #expect(model.results == [newer])
    }

    @Test func cancellationKeepsResultsAndShowsNoError() async {
        for cancel in [CancellationError() as Error, URLError(.cancelled)] {
            let model = SearchModel(source: ScriptedSource(replies: [
                "ок": .init(delay: 0, outcome: .success([older])),
                "отмена": .init(delay: 0, outcome: .failure(cancel)),
            ]))
            model.query = "ок"
            await model.submit()
            model.query = "отмена"
            await model.submit()
            #expect(model.results == [older])
            #expect(model.message == nil)
            #expect(!model.isSearching)
        }
    }
}
