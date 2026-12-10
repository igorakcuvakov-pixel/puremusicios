import AVFoundation
import Foundation
import Testing
import Core
import Library
@testable import Player

/// Радио на своём движке (план 14 поверх 10b): поток, вставший за последним треком движка, получает пре-резолв 10b
/// (`StreamLinks.prefetch`) — стык не ждёт сети; «заменить следующие» не трогает играющий трек. Файлы — тишина.
@MainActor @Suite(.serialized, .realOutput, .cleansTemp)
struct RadioQueueEngineTests {
    let support = QueueInsertEngineTests()
    let switching = EngineSwitchTests()

    @Test func radioAfterTheLastEngineTrackIsPrefetched() async throws {
        let (paths, tracks, links) = try support.makeLibrary([("a", 4)])
        let engine = support.makeEngine(paths, links: links)
        await engine.play(tracks, startAt: 0)
        let last = engine.queue[0].slot.uuidString
        await switching.wait(2) { engine.lastEntryKey == last }
        #expect(engine.lastEntryKey == last)                               // позиция движка пошла — конец очереди
        await engine.enqueue(contentsOf: [QueueInsertTests.stream("r1"), QueueInsertTests.stream("r2")])
        await switching.wait(1) { !links.prefetched.isEmpty }
        #expect(links.prefetched == ["youtube:r1"])                        // пре-резолв 10b — только следующий
        #expect(links.calls.isEmpty)                                       // ссылка для игры — на стыке
        #expect(engine.lastEntryKey == nil)
        #expect(engine.current?.id == "a")
        #expect(await switching.backend(engine) == .engine)
        engine.pause()
        await engine.settleEngine()
    }

    @Test func replaceUpcomingOnTheEngineKeepsTheTrackPlaying() async throws {
        let (paths, tracks, links) = try support.makeLibrary([("a", 4), ("b", 4), ("c", 4)])
        let engine = support.makeEngine(paths, links: links)
        await engine.play(Array(tracks[0..<2]), startAt: 0)
        await engine.settleEngine()
        await engine.replaceUpcoming(with: [.track(tracks[2]), QueueInsertTests.stream("r")])
        #expect(engine.queue.map(\.id) == ["a", "c", "youtube:r"])
        #expect(engine.upcomingIndices(after: 0) == [1])                   // за c — поток: движок на нём стоп
        #expect(engine.current?.id == "a")
        #expect(await switching.backend(engine) == .engine)
        #expect(await engine.local?.plannedTokens.count == 2)              // a и c
        #expect(links.prefetched.isEmpty)                                   // за a — c: поток ещё не следующий
        engine.pause()
        await engine.settleEngine()
    }
}
