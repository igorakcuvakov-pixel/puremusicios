import AVFoundation
import Foundation
import MediaPlayer
import Testing
import Core
import Library
@testable import Player

@MainActor
@Suite(.cleansTemp)
struct ShuffleRepeatRemoveTests {
    /// n копий фикстуры AAC 10 с: треки "t0"…"t(n-1)", 0 дБ.
    func makeLibrary(_ n: Int = 6) throws -> (StoragePaths, [LibraryTrack]) {
        let root = TempFiles.url("player")
        let paths = StoragePaths(root: root)
        try paths.createDirectories()
        var tracks: [LibraryTrack] = []
        for i in 0..<n {
            let id = "t\(i)"
            try FileManager.default.copyItem(at: StreamPlaybackTests.fixture, to: paths.musicDir.appending(path: "\(id).m4a"))
            tracks.append(LibraryTrack(id: id, title: "Трек \(i)", artistName: "Артист", albumTitle: nil,
                                       durationMs: 10_000, gainDB: 0, createdAt: "2026-12-05T18:02:11Z",
                                       provider: .youtube, providerID: id, fileRelativePath: "Music/\(id).m4a",
                                       codec: .aac, kbps: 129, sizeBytes: 160_000, coverSHA256: nil, coverTintHex: nil))
        }
        return (paths, tracks)
    }

    /// Предсказуемое «перемешивание» для проверок: разворот.
    func makeEngine(_ paths: StoragePaths) -> PlayerEngine {
        let engine = PlayerEngine(paths: paths)
        engine.shuffler = { $0.reverse() }
        return engine
    }

    func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            guard ContinuousClock.now < deadline else { Issue.record("не дождались"); return }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    var ids: (PlayerEngine) -> [String] { { $0.queue.map(\.id) } }

    /// Что играет на самом деле: файл текущего элемента AVQueuePlayer, мимо itemIndex движка.
    func playingFile(_ engine: PlayerEngine) -> String? {
        (engine.currentPlayerItem?.asset as? AVURLAsset)?.url.deletingPathExtension().lastPathComponent
    }

    // MARK: перемешать

    @Test func shuffleOnShufflesOnlyTheRestAndCurrentKeepsPlaying() async throws {
        let (paths, tracks) = try makeLibrary()
        let engine = makeEngine(paths)
        await engine.play(tracks, startAt: 2)
        await engine.seek(to: 3)
        engine.setShuffle(true)
        #expect(engine.isShuffled)
        #expect(ids(engine) == ["t0", "t1", "t2", "t5", "t4", "t3"])
        #expect(engine.current?.id == "t2")
        #expect(engine.elapsedSeconds >= 2.5)                       // не начался заново
        #expect(engine.isPlaying)
        try await waitUntil { engine.playerQueueIDs == ["t2", "t5", "t4", "t3"] }
        engine.next()
        #expect(engine.current?.id == "t5")
        engine.pause()
    }

    @Test func shuffleOffRestoresOriginalOrderAfterCurrent() async throws {
        let (paths, tracks) = try makeLibrary()
        let engine = makeEngine(paths)
        await engine.play(tracks, startAt: 2)
        engine.setShuffle(true)
        try await waitUntil { engine.playerQueueIDs.count == 4 }
        engine.next()                                               // t5
        #expect(engine.current?.id == "t5")
        try await waitUntil { engine.isPlaying && engine.playerQueueIDs.first == "t5" }
        engine.setShuffle(false)
        #expect(!engine.isShuffled)
        #expect(ids(engine) == ["t0", "t1", "t2", "t3", "t4", "t5"])
        #expect(engine.current?.id == "t5")
        #expect(engine.currentIndex == 5)
        try await waitUntil { engine.playerQueueIDs == ["t5"] }
        engine.pause()
    }

    @Test func playWhileShuffledStartsWithTappedTrackAndShufflesTheRest() async throws {
        let (paths, tracks) = try makeLibrary()
        let engine = makeEngine(paths)
        engine.setShuffle(true)                                     // ещё ничего не играет: только режим
        #expect(engine.isShuffled && engine.queue.isEmpty)
        await engine.play(tracks, startAt: 2)
        #expect(ids(engine) == ["t2", "t5", "t4", "t3", "t1", "t0"])
        #expect(engine.current?.id == "t2" && engine.currentIndex == 0)
        engine.setShuffle(false)
        #expect(ids(engine) == ["t0", "t1", "t2", "t3", "t4", "t5"])
        #expect(engine.current?.id == "t2")
        engine.pause()
    }

    @Test func shuffleDuringStartDoesNotLoseTheTrack() async throws {
        let (paths, tracks) = try makeLibrary()
        let engine = makeEngine(paths)
        let starting = Task { await engine.play(tracks, startAt: 1) }
        await Task.yield()
        engine.setShuffle(true)
        await starting.value
        try await waitUntil { engine.current?.id == "t1" && engine.playerQueueIDs.first == "t1" }
        #expect(engine.isPlaying)
        #expect(ids(engine) == ["t0", "t1", "t5", "t4", "t3", "t2"])
        engine.pause()
    }

    // Регрессия (ревью, Important 1): между setShuffle и досборкой AVQueuePlayer тик (sync) и «вперёд» (next)
    // видят уже новую очередь — `current` совпадает с тем, что играет.

    @Test func tickRightAfterShuffleOffKeepsCurrentOnThePlayingTrack() async throws {
        let (paths, tracks) = try makeLibrary()
        let engine = makeEngine(paths)
        engine.setShuffle(true)
        await engine.play(tracks, startAt: 2)                       // t2, t5, t4, t3, t1, t0
        try await waitUntil { engine.playerQueueIDs.count == 6 }
        engine.setShuffle(false)                                    // t0…t5: текущий t2 теперь под индексом 2
        engine.sync()                                               // тик periodic observer до досборки
        #expect(playingFile(engine) == "t2")
        #expect(engine.current?.id == "t2" && engine.currentIndex == 2)
        try await waitUntil { engine.playerQueueIDs == ["t2", "t3", "t4", "t5"] }
        engine.sync()
        #expect(engine.current?.id == "t2" && playingFile(engine) == "t2")
        engine.pause()
    }

    @Test func nextRightAfterShuffleOffPlaysTheNextTrackOfTheOriginalOrder() async throws {
        let (paths, tracks) = try makeLibrary()
        let engine = makeEngine(paths)
        engine.setShuffle(true)
        await engine.play(tracks, startAt: 2)                       // t2, t5, t4, t3, t1, t0
        try await waitUntil { engine.playerQueueIDs.count == 6 }
        engine.setShuffle(false)
        engine.next()                                               // до досборки: после t2 в исходном порядке — t3
        try await waitUntil { engine.current?.id == "t3" && playingFile(engine) == "t3" }
        engine.sync()
        #expect(engine.current?.id == "t3" && playingFile(engine) == "t3")
        try await waitUntil { engine.playerQueueIDs == ["t3", "t4", "t5"] }
        engine.pause()
    }

    @Test func nextRightAfterShuffleOnPlaysTheNextTrackOfTheShuffledOrder() async throws {
        let (paths, tracks) = try makeLibrary()
        let engine = makeEngine(paths)
        await engine.play(tracks, startAt: 2)
        try await waitUntil { engine.playerQueueIDs == ["t2", "t3", "t4", "t5"] }
        engine.setShuffle(true)                                     // t0, t1, t2, t5, t4, t3
        engine.next()                                               // до досборки: после t2 — t5
        try await waitUntil { engine.current?.id == "t5" && playingFile(engine) == "t5" }
        engine.sync()
        #expect(engine.current?.id == "t5" && playingFile(engine) == "t5")
        try await waitUntil { engine.playerQueueIDs == ["t5", "t4", "t3"] }
        engine.pause()
    }

    // MARK: повтор

    @Test func repeatAllWrapsNextFromLastToFirst() async throws {
        let (paths, tracks) = try makeLibrary(3)
        let engine = makeEngine(paths)
        await engine.play(tracks, startAt: 2)
        engine.next()
        #expect(engine.current?.id == "t2")                         // без повтора дальше некуда
        engine.setRepeat(.all)
        #expect(engine.repeatMode == .all)
        engine.next()
        try await waitUntil { engine.current?.id == "t0" }
        engine.pause()
    }

    @Test func endOfLastTrackWithRepeatAllStartsFromFirst() async throws {
        let (paths, tracks) = try makeLibrary(3)
        let engine = makeEngine(paths)
        await engine.play(tracks, startAt: 2)
        engine.setRepeat(.all)
        engine.itemDidPlayToEnd(engine.currentPlayerItem)
        try await waitUntil { engine.current?.id == "t0" && engine.isPlaying }
        engine.pause()
    }

    @Test func endWithRepeatOneReplaysTheSameTrack() async throws {
        let (paths, tracks) = try makeLibrary(3)
        let engine = makeEngine(paths)
        await engine.play(tracks, startAt: 0)
        engine.setRepeat(.one)
        await engine.seek(to: 6)
        engine.itemDidPlayToEnd(engine.currentPlayerItem)
        try await waitUntil { engine.elapsedSeconds < 1 }
        #expect(engine.current?.id == "t0")
        engine.next()                                               // «вперёд» при повторе одного — всё же следующий
        #expect(engine.current?.id == "t1")
        engine.pause()
    }

    @Test func realEndOfTrackFollowsRepeat() async throws {
        let (paths, tracks) = try makeLibrary(2)
        let engine = makeEngine(paths)
        await engine.play(tracks, startAt: 1)
        engine.setRepeat(.one)
        await engine.seek(to: 9.6)
        try await waitUntil { engine.elapsedSeconds < 1 }           // доиграл и пошёл заново
        #expect(engine.current?.id == "t1")
        #expect(engine.isPlaying)
        engine.setRepeat(.all)
        await engine.seek(to: 9.6)
        try await waitUntil { engine.current?.id == "t0" }
        #expect(engine.isPlaying)
        engine.pause()
    }

    @Test func streamRepeatsWithAllOrOne() async throws {
        let (paths, _) = try makeLibrary(1)
        let engine = makeEngine(paths)
        await engine.playStream(StreamPlaybackTests.item(artworkURL: nil))
        engine.setRepeat(.all)                                      // для потока .all == .one
        await engine.seek(to: 6)
        engine.itemDidPlayToEnd(engine.currentPlayerItem)
        try await waitUntil { engine.elapsedSeconds < 1 }
        #expect(engine.nowPlaying?.isStream == true)
        engine.pause()
    }

    @Test func remoteCommandStateFollowsModes() {
        let center = MPRemoteCommandCenter.shared()
        let engine = PlayerEngine(paths: StoragePaths(root: FileManager.default.temporaryDirectory))
        engine.setRepeat(.one)
        #expect(center.changeRepeatModeCommand.currentRepeatType == .one)
        engine.setShuffle(true)
        #expect(center.changeShuffleModeCommand.currentShuffleType == .items)
        engine.setShuffle(false)
        engine.setRepeat(.off)
        #expect(center.changeShuffleModeCommand.currentShuffleType == .off)
        #expect(center.changeRepeatModeCommand.currentRepeatType == .off)
        #expect(NowPlaying.repeatMode(.all) == .all && NowPlaying.repeatMode(.one) == .one && NowPlaying.repeatMode(.off) == .off)
        #expect(RepeatMode.allCases == [.off, .all, .one])
    }

    // MARK: удаление из очереди

    @Test func removingAnUpcomingTrackKeepsPlaying() async throws {
        let (paths, tracks) = try makeLibrary(4)
        let engine = makeEngine(paths)
        await engine.play(tracks, startAt: 1)
        try await waitUntil { engine.playerQueueIDs == ["t1", "t2", "t3"] }
        await engine.remove(trackID: "t2")
        #expect(ids(engine) == ["t0", "t1", "t3"])
        #expect(engine.current?.id == "t1" && engine.isPlaying)
        #expect(engine.playerQueueIDs == ["t1", "t3"])
        await engine.remove(trackID: "t0")                          // до текущего: индекс сдвигается
        #expect(ids(engine) == ["t1", "t3"])
        #expect(engine.currentIndex == 0 && engine.current?.id == "t1")
        engine.next()
        #expect(engine.current?.id == "t3")
        engine.pause()
    }

    @Test func removingTheCurrentTrackPlaysTheNext() async throws {
        let (paths, tracks) = try makeLibrary(3)
        let engine = makeEngine(paths)
        await engine.play(tracks, startAt: 1)
        await engine.remove(trackID: "t1")
        #expect(ids(engine) == ["t0", "t2"])
        #expect(engine.current?.id == "t2")
        #expect(engine.isPlaying)
        engine.pause()
    }

    @Test func removingTheLastCurrentTrackStops() async throws {
        let (paths, tracks) = try makeLibrary(2)
        let engine = makeEngine(paths)
        await engine.play(tracks, startAt: 1)
        await engine.remove(trackID: "t1")
        #expect(ids(engine) == ["t0"])
        #expect(engine.current == nil && engine.nowPlaying == nil)
        #expect(!engine.isPlaying)
    }

    @Test func removingTheLastCurrentTrackWithRepeatAllGoesToFirst() async throws {
        let (paths, tracks) = try makeLibrary(2)
        let engine = makeEngine(paths)
        await engine.play(tracks, startAt: 1)
        engine.setRepeat(.all)
        await engine.remove(trackID: "t1")
        #expect(engine.current?.id == "t0" && engine.isPlaying)
        engine.pause()
    }

    @Test func removingTheCurrentTrackWhilePausedStaysPaused() async throws {
        let (paths, tracks) = try makeLibrary(3)
        let engine = makeEngine(paths)
        await engine.play(tracks, startAt: 0)
        engine.pause()
        await engine.remove(trackID: "t0")
        #expect(engine.current?.id == "t1")
        #expect(!engine.isPlaying)
    }

    @Test func removingFromAShuffledQueueAlsoForgetsItInTheOriginalOrder() async throws {
        let (paths, tracks) = try makeLibrary(4)
        let engine = makeEngine(paths)
        await engine.play(tracks, startAt: 0)
        engine.setShuffle(true)                                     // t0, t3, t2, t1
        await engine.remove(trackID: "t2")
        #expect(ids(engine) == ["t0", "t3", "t1"])
        engine.setShuffle(false)
        #expect(ids(engine) == ["t0", "t1", "t3"])
        engine.pause()
    }

    @Test func removingUnknownTrackOrDuringStreamChangesNothing() async throws {
        let (paths, tracks) = try makeLibrary(2)
        let engine = makeEngine(paths)
        await engine.play(tracks, startAt: 0)
        await engine.remove(trackID: "нет-такого")
        #expect(ids(engine) == ["t0", "t1"] && engine.current?.id == "t0")
        await engine.playStream(StreamPlaybackTests.item(artworkURL: nil))
        await engine.remove(trackID: "t0")
        #expect(engine.nowPlaying?.isStream == true && engine.isPlaying)
        engine.pause()
    }
}
