import Foundation
import Testing
import Core
import Library
@testable import Player

/// План 12: швы PlayerEngine — переходы от планировщика приложения до движка, длительность и уход текущего.
@MainActor @Suite(.serialized, .realOutput, .cleansTemp)
struct TransitionSeamTests {
    func makeEngine(_ paths: StoragePaths) -> PlayerEngine {
        let engine = PlayerEngine(paths: paths, savedTracks: .engine(nil, outputVolume: 0))
        engine.nowPlayingSink = { _, _, _ in }
        return engine
    }

    func wait(_ seconds: Double, until condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .milliseconds(Int(seconds * 1_000))
        while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(10)) }
    }

    /// Планировщика спрашивают о каждой паре соседей в движке; его переход — в элементе движка, уход — на кадре
    /// 4 × 48 000. Планировщик передумал (`refreshTransitions`) — переходов нет, обрезка снята.
    @Test func plannerFeedsTheEngineAndRefreshRemovesIt() async throws {
        let (paths, tracks) = try EngineFixtures.makeLibrary([("a", 6, 48_000), ("b", 6, 48_000), ("c", 6, 48_000)])
        let engine = makeEngine(paths)
        let fade = Crossfade(exitSeconds: 4, entrySeconds: 0.5, overlapSeconds: 1, outgoingRate: 1)
        var asked: [String] = []
        engine.transitionPlanner = { from, to in
            asked.append("\(from.id)→\(to.id)")
            return from.id == "a" ? fade : nil
        }
        await engine.play(tracks, startAt: 0)
        await engine.settleEngine()
        #expect(asked == ["a→b", "b→c"])
        let local = try #require(engine.local)
        #expect(await local.plannedFades == [nil, fade, nil])
        let a = try #require(await local.plannedTokens.first)
        #expect(await local.junctionFrames == [a: 192_000])
        engine.transitionPlanner = { _, _ in nil }
        engine.refreshTransitions()
        await engine.settleEngine()
        #expect(await local.plannedFades == [nil, nil, nil])
        #expect(await local.junctionFrames.isEmpty)
        engine.pause()
        await engine.settleEngine()
    }

    /// Текущий обрезан под переход: `handoffSeconds` — кадр ухода, длительность — файла целиком (а не до ухода).
    /// После стыка — следующий с кадра входа (0,1 с), ухода у него нет.
    @Test func handoffIsVisibleAndDurationStaysWhole() async throws {
        let (paths, tracks) = try EngineFixtures.makeLibrary([("a", 1, 48_000), ("b", 1, 48_000)])
        let engine = makeEngine(paths)
        let fade = Crossfade(exitSeconds: 0.5, entrySeconds: 0.1, overlapSeconds: 0.2, outgoingRate: 1)
        engine.transitionPlanner = { from, _ in from.id == "a" ? fade : nil }
        await engine.play(tracks, startAt: 0)
        await wait(1) { engine.handoffSeconds != nil }
        #expect(engine.handoffSeconds == 0.5)
        await wait(0.3) { engine.sync(); return engine.elapsedSeconds > 0.2 }
        #expect(abs((engine.nowPlaying?.durationSeconds ?? 0) - 1) < 0.001)
        await wait(2) { engine.sync(); return engine.currentIndex == 1 }
        engine.sync()
        #expect(engine.currentIndex == 1)
        #expect(engine.elapsedSeconds >= 0.1)
        #expect(engine.handoffSeconds == nil)
        engine.pause()
        await engine.settleEngine()
    }
}

/// План 12: порядок перемешанного — от приложения (`arrangeShuffled`), иначе как перемешал `shuffler`.
@MainActor @Suite(.cleansTemp)
struct ShuffleArrangeTests {
    /// Перемешивание — разворот, порядок приложения — сдвиг влево на один; previous — кто играет перед хвостом.
    func makeEngine(_ paths: StoragePaths, previous: @escaping (QueueEntry?) -> Void = { _ in })
        -> PlayerEngine {
        let engine = PlayerEngine(paths: paths)
        engine.shuffler = { $0.reverse() }
        engine.arrangeShuffled = { rest, before in
            previous(before)
            return Array(rest.dropFirst()) + rest.prefix(1)
        }
        return engine
    }

    @Test func playShuffledUsesTheArrangement() async throws {
        let (paths, tracks) = try ShuffleRepeatRemoveTests().makeLibrary()
        var before: [String?] = []
        let engine = makeEngine(paths) { before.append($0?.id) }
        engine.setShuffle(true)
        await engine.play(tracks, startAt: 2)
        #expect(engine.queue.map(\.id) == ["t2", "t4", "t3", "t1", "t0", "t5"])
        #expect(before == ["t2"])
        engine.pause()
    }

    @Test func arrangementOfOtherSlotsIsIgnored() async throws {
        let (paths, tracks) = try ShuffleRepeatRemoveTests().makeLibrary()
        let engine = makeEngine(paths)
        engine.arrangeShuffled = { rest, _ in Array(rest.dropFirst()) }        // потерял место — не годится
        engine.setShuffle(true)
        await engine.play(tracks, startAt: 2)
        #expect(engine.queue.map(\.id) == ["t2", "t5", "t4", "t3", "t1", "t0"])
        engine.pause()
    }

    @Test func shuffleOnMidQueueArrangesOnlyTheRest() async throws {
        let (paths, tracks) = try ShuffleRepeatRemoveTests().makeLibrary()
        var before: [String?] = []
        let engine = makeEngine(paths) { before.append($0?.id) }
        await engine.play(tracks, startAt: 2)
        engine.setShuffle(true)
        #expect(engine.queue.map(\.id) == ["t0", "t1", "t2", "t4", "t3", "t5"])
        #expect(before == ["t2"])
        engine.pause()
    }
}
