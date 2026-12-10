import AVFoundation
import Foundation
import Testing
import Core
import Library
@testable import Player

/// Радио (план 14) в очереди AVQueuePlayer: файлы и потоки вперемешку, несколько в конец одним разом, замена всего
/// после текущего, ключ «последний элемент зазвучал». По одному, как QueueInsertTests: AVQueuePlayer в параллель
/// сдвигает тайминги соседей.
@MainActor @Suite(.serialized, .cleansTemp)
struct RadioQueueTests {
    let support = ShuffleRepeatRemoveTests()

    @MainActor final class Box {
        var keys: [String] = []
    }

    @Test func playsAMixedQueueFromTheFirst() async throws {
        let (paths, tracks) = try support.makeLibrary(2)
        let engine = support.makeEngine(paths)
        let links = QueueInsertTests.Links()
        engine.streamLinks = links.links
        let slots = await engine.play([.track(tracks[0]), QueueInsertTests.stream("a"), .track(tracks[1])], startAt: 0)
        #expect(support.ids(engine) == ["t0", "youtube:a", "t1"])
        #expect(slots == engine.queue.map(\.slot))
        #expect(engine.current?.id == "t0" && engine.isPlaying)
        try await support.waitUntil { engine.playerQueueIDs == ["t0", "youtube:a", "t1"] }
        #expect(links.calls == ["resolve:youtube:a"])                     // поток следующий — ссылка сейчас, один раз
        engine.pause()
    }

    @Test func enqueueContentsOfAppendsTheBlockInOrder() async throws {
        let (paths, tracks) = try support.makeLibrary(2)
        let engine = support.makeEngine(paths)
        let links = QueueInsertTests.Links()
        engine.streamLinks = links.links
        await engine.play([tracks[0]], startAt: 0)
        let slots = await engine.enqueue(contentsOf: [QueueInsertTests.stream("a"), QueueInsertTests.stream("b"),
                                                      .track(tracks[1])])
        #expect(support.ids(engine) == ["t0", "youtube:a", "youtube:b", "t1"])
        #expect(slots == engine.queue.dropFirst().map(\.slot))
        try await support.waitUntil { engine.playerQueueIDs == ["t0", "youtube:a"] }
        #expect(links.calls == ["resolve:youtube:a"])                     // b — когда станет следующим
        #expect(await engine.enqueue(contentsOf: []) == [])
        #expect(engine.queue.count == 4)
        engine.pause()
    }

    @Test func enqueueContentsOfWhenIdlePlaysTheFirst() async throws {
        let (paths, tracks) = try support.makeLibrary(2)
        let engine = support.makeEngine(paths)
        await engine.enqueue(contentsOf: [.track(tracks[0]), .track(tracks[1])])
        #expect(support.ids(engine) == ["t0", "t1"])
        #expect(engine.current?.id == "t0" && engine.isPlaying)
        engine.pause()
    }

    @Test func replaceUpcomingKeepsTheCurrentWhereItIs() async throws {
        let (paths, tracks) = try support.makeLibrary(5)
        let engine = support.makeEngine(paths)
        let links = QueueInsertTests.Links()
        engine.streamLinks = links.links
        await engine.play(Array(tracks[0..<4]), startAt: 1)
        await engine.seek(to: 3)
        let slots = await engine.replaceUpcoming(with: [.track(tracks[4]), QueueInsertTests.stream("r")])
        #expect(support.ids(engine) == ["t0", "t1", "t4", "youtube:r"])
        #expect(slots == engine.queue.suffix(2).map(\.slot))
        #expect(engine.current?.id == "t1" && engine.elapsedSeconds >= 2.5)  // не начался заново
        try await support.waitUntil { engine.playerQueueIDs == ["t1", "t4"] }
        engine.next()
        #expect(engine.current?.id == "t4")
        try await support.waitUntil { engine.playerQueueIDs == ["t4", "youtube:r"] }
        #expect(links.calls == ["resolve:youtube:r"])
        engine.pause()
    }

    @Test func replaceUpcomingWhileShuffledKeepsWhatAlreadyPlayed() async throws {
        let (paths, tracks) = try support.makeLibrary(5)
        let engine = support.makeEngine(paths)                            // «перемешивание» — разворот
        await engine.play(Array(tracks[0..<4]), startAt: 0)
        engine.setShuffle(true)
        #expect(support.ids(engine) == ["t0", "t3", "t2", "t1"])
        try await support.waitUntil { engine.playerQueueIDs == ["t0", "t3", "t2", "t1"] }
        engine.next()
        #expect(engine.current?.id == "t3")
        await engine.replaceUpcoming(with: [.track(tracks[4])])
        #expect(support.ids(engine) == ["t0", "t3", "t4"])
        engine.setShuffle(false)                                           // исходный: сыгранные, текущий, новые
        #expect(support.ids(engine) == ["t0", "t3", "t4"])
        #expect(engine.current?.id == "t3")
        engine.pause()
    }

    @Test func replaceUpcomingAdoptsTheListenedStream() async throws {
        let (paths, tracks) = try support.makeLibrary(1)
        let engine = support.makeEngine(paths)
        await engine.playStream(StreamPlaybackTests.item(artworkURL: nil))
        await engine.seek(to: 3)
        await engine.replaceUpcoming(with: [.track(tracks[0])])
        #expect(support.ids(engine) == ["youtube:xK3pQ9mZ2aB", "t0"])
        #expect(engine.currentIndex == 0 && engine.nowPlaying?.isStream == true)
        #expect(engine.elapsedSeconds >= 2.5)                              // поток не начался заново
        try await support.waitUntil { engine.playerQueueIDs == ["youtube:xK3pQ9mZ2aB", "t0"] }
        engine.pause()
    }

    @Test func lastEntryKeyComesOnceTheLastEntrySounds() async throws {
        let (paths, tracks) = try support.makeLibrary(3)
        let engine = support.makeEngine(paths)
        await engine.play(Array(tracks[0..<2]), startAt: 0)
        #expect(engine.lastEntryKey == nil)                                // играет не последний
        try await support.waitUntil { engine.playerQueueIDs == ["t0", "t1"] }
        engine.next()
        let last = engine.queue[1].slot.uuidString
        try await support.waitUntil { engine.lastEntryKey == last }        // зазвучал — а не тишина после конца
        await engine.enqueue(contentsOf: [.track(tracks[2])])
        #expect(engine.lastEntryKey == nil)                                // очередь снова длиннее
        engine.setRepeat(.all)
        engine.next()
        #expect(engine.current?.id == "t2")
        try await support.waitUntil { engine.elapsedSeconds > 0.3 }
        #expect(engine.lastEntryKey == nil)                                // повтор: очередь не кончается
        engine.pause()
    }

    @Test func lastEntryKeyOfTheListenedStream() async throws {
        let (paths, tracks) = try support.makeLibrary(1)
        let engine = support.makeEngine(paths)
        await engine.playStream(StreamPlaybackTests.item(artworkURL: nil))
        try await support.waitUntil { engine.lastEntryKey == "youtube:xK3pQ9mZ2aB" }
        await engine.enqueue(contentsOf: [.track(tracks[0])])             // радио за ним: поток — первый элемент
        #expect(support.ids(engine) == ["youtube:xK3pQ9mZ2aB", "t0"])
        #expect(engine.lastEntryKey == nil)
        engine.pause()
    }

    @Test func lastEntryKeyStaysNilWhenTheLastEntryFailed() async throws {
        let (paths, tracks) = try support.makeLibrary(1)
        try FileManager.default.removeItem(at: paths.musicDir.appending(path: "t0.m4a"))
        let engine = support.makeEngine(paths)
        await engine.play(tracks, startAt: 0)
        #expect(engine.failure?.trackID == "t0")
        #expect(engine.currentIndex == 0)
        #expect(engine.lastEntryKey == nil)                                // упавший конец не продолжаем
    }

    /// Последний поток не собрался (ссылки нет), перед ним звучит трек: конец очереди — он, радио продолжит.
    @Test func unresolvableLastStreamHandsTheEndToThePlayingTrack() async throws {
        let (paths, tracks) = try support.makeLibrary(1)
        let engine = support.makeEngine(paths)
        engine.streamLinks = StreamLinks(
            resolve: { request in throw PlayerError.streamUnavailable(id: request.id, reason: "Нет сети") },
            forget: { _ in })
        await engine.play(tracks, startAt: 0)
        let slots = await engine.enqueue(contentsOf: [QueueInsertTests.stream("x")])
        #expect(engine.failure == .streamUnavailable(id: "youtube:x", reason: "Нет сети"))
        try await support.waitUntil { engine.lastEntryKey == slots.first?.uuidString }
        engine.pause()
    }

    /// Приложение следит за ключом через Observations (AppModel.connectRadio).
    @Test func lastEntryKeyIsObservable() async throws {
        guard #available(macOS 26, *) else { return }                    // Observations — с macOS 26
        let (paths, tracks) = try support.makeLibrary(1)
        let engine = support.makeEngine(paths)
        let box = Box()
        let watcher = Task {
            for await key in Observations({ engine.lastEntryKey }) {
                if let key { box.keys.append(key) }
            }
        }
        defer { watcher.cancel() }
        await engine.play(tracks, startAt: 0)
        try await support.waitUntil { !box.keys.isEmpty }
        #expect(Set(box.keys) == [engine.queue[0].slot.uuidString])
        engine.pause()
    }
}
