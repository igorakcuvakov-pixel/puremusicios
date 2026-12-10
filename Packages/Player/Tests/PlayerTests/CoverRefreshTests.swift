import Foundation
import Testing
import Core
import Library
@testable import Player

/// Заменили обложку трека, пока он играет или стоит в очереди: «Сейчас играет» и экран блокировки — сразу.
@MainActor
@Suite(.cleansTemp)
struct CoverRefreshTests {
    let helper = ShuffleRepeatRemoveTests()

    func withCover(_ track: LibraryTrack, _ sha: String?) -> LibraryTrack {
        var copy = track
        copy.coverSHA256 = sha
        return copy
    }

    @Test func currentTrackCoverIsRepublishedAtOnce() async throws {
        let (paths, tracks) = try helper.makeLibrary(3)
        let engine = PlayerEngine(paths: paths)
        var published: [NowPlayingInfo?] = []
        engine.nowPlayingSink = { info, _, _ in published.append(info) }
        await engine.play(tracks, startAt: 1)
        #expect(published.last??.artwork == NowPlayingArtwork.none)
        let before = published.count
        engine.refresh(tracks: [withCover(tracks[1], "newsha")])
        #expect(published.count == before + 1)
        #expect(published.last??.id == "t1")
        #expect(published.last??.artwork == .library(sha256: "newsha"))
        #expect(engine.current?.coverSHA256 == "newsha")
        engine.pause()
    }

    @Test func queuedTrackGetsTheCoverWithoutRepublishing() async throws {
        let (paths, tracks) = try helper.makeLibrary(3)
        let engine = PlayerEngine(paths: paths)
        var published = 0
        engine.nowPlayingSink = { _, _, _ in published += 1 }
        await engine.play(tracks, startAt: 0)
        let before = published
        engine.refresh(tracks: [withCover(tracks[2], "q")])
        #expect(engine.queue.map(\.track?.coverSHA256) == [nil, nil, "q"])
        #expect(published == before)
        #expect(engine.queue.map(\.id) == ["t0", "t1", "t2"])
        engine.pause()
    }

    @Test func nothingChangesWhenTracksAreTheSame() async throws {
        let (paths, tracks) = try helper.makeLibrary(2)
        let engine = PlayerEngine(paths: paths)
        var published = 0
        engine.nowPlayingSink = { _, _, _ in published += 1 }
        await engine.play(tracks, startAt: 0)
        let before = published
        engine.refresh(tracks: tracks)
        #expect(published == before)
        engine.pause()
    }
}
