import Foundation
import Synchronization
import Testing
import Sourcing
@testable import Presentation

/// Видео-заглушка: задержка и исход, запросы записывает.
final class FakeVideos: VideoSearching {
    let delay: Double
    let gate: Gate?
    let outcome: Result<[Candidate], Error>
    private let log = Mutex<[String]>([])

    init(_ outcome: Result<[Candidate], Error>, delay: Double = 0, gate: Gate? = nil) {
        self.outcome = outcome
        self.delay = delay
        self.gate = gate
    }

    var queries: [String] { log.withLock { $0 } }

    func videos(_ query: String) async throws -> [Candidate] {
        log.withLock { $0.append(query) }
        if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
        if let gate { await gate.wait() }
        try Task.checkCancellation()
        return try outcome.get()
    }
}

func videoRow(_ id: String, _ title: String, seconds: Int = 260) -> Candidate {
    Candidate(provider: .youtube, providerID: id, title: title, artist: "Radiohead", album: nil,
              durationSeconds: seconds, thumbnailURL: nil)
}

/// Группа «Видео» под песнями (план 06, задача 6б): после песен, без повторов песен, сбой — тихой строкой.
@MainActor
struct SearchVideosTests {
    static let creep = song("s1", "Creep")   // Radiohead, 200 с

    func makeModel(songs: Result<[Candidate], SourceError> = .success([creep]), videos: FakeVideos) -> SearchModel {
        SearchModel(source: StubSource(result: songs), videos: videos)
    }

    func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition() {
            guard ContinuousClock.now < deadline else { Issue.record("не дождались"); return }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test func videosGoBelowSongsWithoutRepeats() async {
        let videos = FakeVideos(.success([videoRow("s1", "Creep (Official Video)"),         // тот же id, что у песни
                                          videoRow("v1", "Creep", seconds: 201),             // тот же трек (±4 с)
                                          videoRow("v2", "Creep (Live at Pinkpop 1996)", seconds: 281)]))
        let model = makeModel(videos: videos)
        model.query = "radiohead creep"
        await model.submit()
        #expect(model.results == [Self.creep])
        #expect(model.videos.map(\.providerID) == ["v2"])
        #expect(model.videoNote == nil && model.message == nil)
        #expect(videos.queries == ["radiohead creep"])
    }

    /// Видео заперты воротами, пока песни не показаны: если бы песни ждали видео, `results` не появились бы никогда.
    @Test func songsDoNotWaitForVideos() async throws {
        let gate = Gate()
        let model = makeModel(videos: FakeVideos(.success([videoRow("v1", "Creep (Live)")]), gate: gate))
        model.query = "radiohead creep"
        let search = Task { await model.submit() }
        try await waitUntil { !model.results.isEmpty }
        #expect(model.videos.isEmpty && !model.isSearching)
        gate.open()
        await search.value
        #expect(model.videos.map(\.providerID) == ["v1"])
    }

    @Test func videoFailureKeepsSongsAndSaysWhyQuietly() async {
        let slow = makeModel(videos: FakeVideos(.failure(URLError(.timedOut))))
        slow.query = "radiohead creep"
        await slow.submit()
        #expect(slow.results == [Self.creep] && slow.message == nil)
        #expect(slow.videos.isEmpty && slow.videoNote == "Видео не успели загрузиться")

        let refused = makeModel(videos: FakeVideos(.failure(SourceError.searchFailed("HTTP 429"))))
        refused.query = "radiohead creep"
        await refused.submit()
        #expect(refused.results == [Self.creep])
        #expect(refused.videoNote == "Видео не загрузились: HTTP 429")
    }

    @Test func failedSongsHideVideos() async {
        let model = makeModel(songs: .failure(.searchFailed("HTTP 500")),
                              videos: FakeVideos(.success([videoRow("v1", "Creep (Live)")])))
        model.query = "radiohead creep"
        await model.submit()
        #expect(model.message == "Поиск не удался: HTTP 500")
        #expect(model.videos.isEmpty && model.videoNote == nil)
    }

    @Test func onlyVideosFoundIsNotNothing() async {
        let model = makeModel(songs: .success([]), videos: FakeVideos(.success([videoRow("v1", "Creep (Live)")])))
        model.query = "radiohead creep live"
        await model.submit()
        #expect(model.results.isEmpty && model.message == nil)
        #expect(model.videos.map(\.providerID) == ["v1"])
    }

    @Test func shortTextClearsVideos() async {
        let model = makeModel(videos: FakeVideos(.success([videoRow("v1", "Creep (Live)")])))
        model.query = "radiohead creep"
        await model.submit()
        #expect(!model.videos.isEmpty)
        model.query = "r"
        #expect(model.videos.isEmpty && model.videoNote == nil)
    }

    /// Пре-резолв: первые три строки «Видео» после песен, длинные (> 15 мин) пропускаются, повторы — тоже.
    @Test func prefetchTakesTopShortVideos() {
        let videos = [videoRow("v1", "A"), videoRow("v2", "B", seconds: 3790), videoRow("v3", "C"), videoRow("v4", "D")]
        #expect(SearchModel.prefetchIDs(top: [], results: [Self.creep], videos: videos) == ["s1", "v1", "v3"])
        #expect(SearchModel.prefetchIDs(top: [Self.creep], results: [], videos: [videoRow("s1", "Creep")]) == ["s1"])
    }
}
