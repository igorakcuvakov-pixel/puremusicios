import Foundation
import Testing
import Core
import Library
@testable import Repacker

/// План 26: «Ужать подкасты» — только подкасты, ступень «Эконом»; прогноз и прерванный прогон — как у других целей.
@MainActor @Suite(.serialized, .cleansTemp)
struct RepackPodcastsTests {
    @Test func shrinksOnlyPodcastsToEconomy() async throws {
        let store = try makeStore()
        let song = try addOpusTrack(store, name: "song")
        let talk = try addOpusTrack(store, name: "talk", frequency: 220)
        try store.setKind(trackID: talk.trackID, .podcast)
        let suite = "repack-podcasts-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let runner = FakeRunner()
        let board = RepackBoard(store: store, runner: runner, defaults: defaults, budgetBytes: { 0 })

        await board.refresh(step: .transparent)
        #expect(board.podcastForecast?.target == .economy)
        #expect(board.podcastForecast?.jobs.map(\.trackID) == [talk.trackID])
        #expect((board.podcastForecast?.savedBytes ?? 0) > 0)

        let report = await board.startPodcasts()?.value
        #expect(report?.done == 1)
        let jobs = await runner.received.first ?? []
        #expect(jobs.map(\.trackID) == [talk.trackID])
        #expect(jobs.allSatisfy { $0.target == .economy })
        #expect(!jobs.contains { $0.trackID == song.trackID })
        #expect(defaults.string(forKey: RepackBoard.targetKey) == nil)          // дошёл до конца — намерения нет
    }

    @Test func interruptedPodcastRunResumesAsPodcasts() async throws {
        let store = try makeStore()
        let talk = try addOpusTrack(store, name: "talk")
        try store.setKind(trackID: talk.trackID, .podcast)
        try addOpusTrack(store, name: "song", frequency: 330)
        let suite = "repack-podcasts-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("podcasts", forKey: RepackBoard.targetKey)
        let runner = FakeRunner()
        let board = RepackBoard(store: store, runner: runner, defaults: defaults, budgetBytes: { 0 })
        #expect(board.pendingGoal == .podcasts)
        await board.refresh(step: .transparent)
        #expect(board.interrupted?.goal == .podcasts && board.interrupted?.remaining == 1)
        _ = await board.resume()?.value
        #expect(await runner.received.first?.map(\.trackID) == [talk.trackID])
    }
}
