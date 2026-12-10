import Foundation
import Testing
import Core
import Library
import Recognizer
import Sourcing
@testable import Downloader

/// План 26: при сохранении видео YouTube длиннее порога — подкаст: ступень «Качества подкастов», без анализа.
/// Порог 0 мин в политике — шов теста (в настройках 10/15/20/30): фикстура 10 с «длиннее» порога.
@Suite(.cleansTemp)
struct PodcastSaveTests {
    static let video = Candidate(provider: .youtube, providerID: "talkVid0001", title: "Интервью о звуке",
                                 artist: "Канал", album: nil, durationSeconds: 10,
                                 thumbnailURL: URL(string: "https://i.ytimg.com/vi/talkVid0001/hqdefault.jpg"))

    func makeQueue(policy: PodcastPolicy) throws -> (DownloadQueue, LibraryStore) {
        let raw = try Data(contentsOf: PackerFixture.url("opus251-10s.webm"))
        let store = try LibraryStore(paths: StoragePaths(root: TempFiles.url("podcast-save")))
        let queue = DownloadQueue(source: FakeSource(stream: .test(length: Int64(raw.count))), store: store,
                                  covers: CoverStore(paths: store.paths),
                                  fetcher: StreamFetcher(transport: rangeServer(raw)),
                                  imageTransport: imageServer(redPNG()), step: .transparent,
                                  resolveTimeout: DownloadQueue.resolveTimeoutSeconds, maxConcurrent: 1,
                                  afterPack: {}, podcastPolicy: { policy })
        return (queue, store)
    }

    func save(_ candidate: Candidate, policy: PodcastPolicy) async throws -> (LibraryStore, String) {
        let (queue, store) = try makeQueue(policy: policy)
        guard case .done(let id) = await collect(await queue.save(candidate)).last else {
            Issue.record("сохранение не дошло до .done")
            throw CancellationError()
        }
        return (store, id)
    }

    @Test func longVideoBecomesEconomyPodcastWithoutAnalysis() async throws {
        let policy = PodcastPolicy(isAuto: true, thresholdMinutes: 0, quality: .economy)
        let (store, id) = try await save(Self.video, policy: policy)
        let track = try #require(try store.allTracks().first { $0.id == id })
        #expect(track.kind == .podcast && !track.kindManual)
        #expect(try store.repackCandidates().map(\.step) == [.economy])
        #expect(try store.trackDetails(id: id)?.kbps == 64)
        #expect(try store.currentAnalysis(trackID: id) == nil)
        #expect(try store.analysisBacklogCount() == 0)
    }

    @Test func podcastQualityAsMusicKeepsTheMusicStep() async throws {
        let policy = PodcastPolicy(isAuto: true, thresholdMinutes: 0, quality: .music)
        let (store, id) = try await save(Self.video, policy: policy)
        #expect(try store.trackKind(id: id) == .podcast)
        #expect(try store.repackCandidates().map(\.step) == [.transparent])
        #expect(try store.currentAnalysis(trackID: id) == nil)
    }

    @Test func catalogSongStaysMusicAndIsAnalysed() async throws {
        // Песня YouTube Music (с альбомом) — музыка при любой длине: ступень музыки, анализ с прохода упаковки.
        let policy = PodcastPolicy(isAuto: true, thresholdMinutes: 0, quality: .economy)
        let (store, id) = try await save(.kino, policy: policy)
        #expect(try store.trackKind(id: id) == .music)
        #expect(try store.repackCandidates().map(\.step) == [.transparent])
        #expect(try store.currentAnalysis(trackID: id) != nil)
    }

    @Test func autoOffOrShortVideoStaysMusic() async throws {
        let off = PodcastPolicy(isAuto: false, thresholdMinutes: 0, quality: .economy)
        let (offStore, offID) = try await save(Self.video, policy: off)
        #expect(try offStore.trackKind(id: offID) == .music)
        #expect(try offStore.currentAnalysis(trackID: offID) != nil)
        // Порог по умолчанию (10 мин): 10-секундное видео — музыка.
        let (store, id) = try await save(Self.video, policy: .standard)
        #expect(try store.trackKind(id: id) == .music)
        #expect(try store.repackCandidates().map(\.step) == [.transparent])
    }
}
