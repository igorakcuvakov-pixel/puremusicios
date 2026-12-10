import AVFoundation
import Foundation
import Testing
import Core
import Library
@testable import Player

/// «Играть следующим» и «В конец очереди» (план 16, решение 12): порядок с перемешиванием и без, повторы,
/// пустая очередь, поток в очереди — ссылка, только когда он следующий; ссылка из кэша не заиграла — заново, один раз.
/// По одному: 11 AVQueuePlayer в параллель с остальными наборами сдвигают тайминги перемотки у соседей.
@MainActor @Suite(.serialized, .cleansTemp)
struct QueueInsertTests {
    let support = ShuffleRepeatRemoveTests()

    /// Ссылки потоков: журнал вызовов; id из stale в первый раз отдаёт битую ссылку «из кэша».
    @MainActor final class Links {
        var calls: [String] = []
        var stale: Set<String> = []

        var links: StreamLinks {
            StreamLinks(resolve: { [self] request in
                calls.append("resolve:\(request.id)")
                if stale.remove(request.id) != nil {
                    return StreamLink(url: URL(filePath: "/nonexistent-\(UUID().uuidString)/s.m4a"),
                                      durationSeconds: nil, fromCache: true)
                }
                return StreamLink(url: StreamPlaybackTests.fixture, durationSeconds: 10, fromCache: false)
            }, forget: { [self] request in
                calls.append("forget:\(request.id)")
            })
        }
    }

    static func stream(_ id: String) -> QueueEntry.Content {
        .stream(StreamRequest(id: "youtube:\(id)", title: "Поток \(id)", artist: "Кино", durationSeconds: 225,
                              artworkURL: nil))
    }

    @Test func playNextGoesRightAfterCurrentAndEnqueueToTheEnd() async throws {
        let (paths, tracks) = try support.makeLibrary(5)
        let engine = support.makeEngine(paths)
        await engine.play(Array(tracks[0..<3]), startAt: 0)
        await engine.playNext(.track(tracks[3]))
        await engine.playNext(.track(tracks[4]))                        // последний «следующим» — ближе
        await engine.enqueue(.track(tracks[3]))                         // тот же трек ещё раз — можно
        #expect(support.ids(engine) == ["t0", "t4", "t3", "t1", "t2", "t3"])
        #expect(engine.current?.id == "t0" && engine.isPlaying)         // текущий играет дальше
        try await support.waitUntil { engine.playerQueueIDs == ["t0", "t4", "t3", "t1", "t2", "t3"] }
        engine.next()
        #expect(engine.current?.id == "t4")
        engine.pause()
    }

    @Test func playNextWhileShuffledIsNextInBothOrders() async throws {
        let (paths, tracks) = try support.makeLibrary(5)
        let engine = support.makeEngine(paths)                           // «перемешивание» — разворот
        await engine.play(Array(tracks[0..<4]), startAt: 1)
        engine.setShuffle(true)
        #expect(support.ids(engine) == ["t0", "t1", "t3", "t2"])
        await engine.playNext(.track(tracks[4]))
        #expect(support.ids(engine) == ["t0", "t1", "t4", "t3", "t2"])
        engine.setShuffle(false)                                         // исходный порядок: всё равно следующий
        #expect(support.ids(engine) == ["t0", "t1", "t4", "t2", "t3"])
        #expect(engine.current?.id == "t1")
        try await support.waitUntil { engine.playerQueueIDs == ["t1", "t4", "t2", "t3"] }
        engine.next()
        #expect(engine.current?.id == "t4")
        engine.pause()
    }

    @Test func repeatOneKeepsTheTrackUntilSkipped() async throws {
        let (paths, tracks) = try support.makeLibrary(3)
        let engine = support.makeEngine(paths)
        await engine.play(Array(tracks[0..<2]), startAt: 0)
        engine.setRepeat(.one)
        await engine.playNext(.track(tracks[2]))
        try await support.waitUntil { engine.playerQueueIDs == ["t0", "t2", "t1"] }
        await engine.seek(to: 6)
        engine.itemDidPlayToEnd(engine.currentPlayerItem)                // повтор одного: тот же трек заново
        try await support.waitUntil { engine.elapsedSeconds < 1 }
        #expect(engine.current?.id == "t0")
        engine.next()                                                    // «вперёд» — поставленный
        #expect(engine.current?.id == "t2")
        engine.pause()
    }

    @Test func repeatAllWrapsAfterTheEnqueuedTrack() async throws {
        let (paths, tracks) = try support.makeLibrary(3)
        let engine = support.makeEngine(paths)
        await engine.play(Array(tracks[0..<2]), startAt: 1)
        engine.setRepeat(.all)
        await engine.enqueue(.track(tracks[2]))
        try await support.waitUntil { engine.playerQueueIDs == ["t1", "t2"] }
        engine.next()
        #expect(engine.current?.id == "t2")
        engine.next()                                                    // после последнего — с первого
        try await support.waitUntil { engine.current?.id == "t0" }
        engine.pause()
    }

    @Test func nothingPlayingStartsTheQueuedTrack() async throws {
        let (paths, tracks) = try support.makeLibrary(2)
        let engine = support.makeEngine(paths)
        #expect(engine.isIdle)
        await engine.enqueue(.track(tracks[1]))
        #expect(support.ids(engine) == ["t1"])
        #expect(engine.current?.id == "t1" && engine.isPlaying)
        engine.pause()
        let other = support.makeEngine(paths)
        await other.playNext(.track(tracks[0]))
        #expect(other.current?.id == "t0" && other.isPlaying)
        other.pause()
    }

    @Test func finishedQueuePlaysTheQueuedTrack() async throws {
        let (paths, tracks) = try support.makeLibrary(2)
        let engine = support.makeEngine(paths)
        await engine.play([tracks[0]], startAt: 0)
        await engine.seek(to: 9.6)
        try await support.waitUntil { engine.isIdle }                    // доиграла: в плеере пусто
        await engine.playNext(.track(tracks[1]))
        #expect(support.ids(engine) == ["t1"])
        #expect(engine.current?.id == "t1" && engine.isPlaying)
        engine.pause()
    }

    @Test func queuedStreamResolvesOnlyWhenItIsNext() async throws {
        let (paths, tracks) = try support.makeLibrary(2)
        let engine = support.makeEngine(paths)
        let links = Links()
        engine.streamLinks = links.links
        await engine.play(tracks, startAt: 0)
        await engine.enqueue(Self.stream("a"))                           // t0 t1 a: до «a» ещё трек — ссылку не трогаем
        try await support.waitUntil { engine.playerQueueIDs == ["t0", "t1"] }
        #expect(links.calls.isEmpty)
        engine.next()                                                    // играет t1 — «a» теперь следующий
        try await support.waitUntil { engine.playerQueueIDs == ["t1", "youtube:a"] }
        #expect(links.calls == ["resolve:youtube:a"])
        engine.next()
        #expect(engine.nowPlaying?.id == "youtube:a" && engine.nowPlaying?.isStream == true)
        #expect(engine.current == nil)                                   // не трек библиотеки
        #expect(engine.nowPlaying?.durationSeconds == 10)                // точная — из ссылки
        engine.pause()
    }

    @Test func staleCachedLinkIsForgottenAndResolvedOnce() async throws {
        let (paths, tracks) = try support.makeLibrary(1)
        let engine = support.makeEngine(paths)
        let links = Links()
        links.stale = ["youtube:b"]
        engine.streamLinks = links.links
        await engine.play(tracks, startAt: 0)
        await engine.playNext(Self.stream("b"))
        try await support.waitUntil { engine.playerQueueIDs == ["t0", "youtube:b"] }
        #expect(links.calls == ["resolve:youtube:b", "forget:youtube:b", "resolve:youtube:b"])
        #expect(engine.failure == nil)
        engine.pause()
    }

    @Test func unresolvableStreamIsSkippedWithItsReason() async throws {
        let (paths, tracks) = try support.makeLibrary(2)
        let engine = support.makeEngine(paths)
        engine.streamLinks = StreamLinks(
            resolve: { request in throw PlayerError.streamUnavailable(id: request.id, reason: "Нет сети") },
            forget: { _ in })
        await engine.play(tracks, startAt: 0)
        await engine.playNext(Self.stream("c"))
        #expect(engine.failure == .streamUnavailable(id: "youtube:c", reason: "Нет сети"))
        #expect(engine.failure?.message == "Нет сети")
        try await support.waitUntil { engine.playerQueueIDs == ["t0", "t1"] }    // пропущен, следом — t1
        engine.pause()
    }

    @Test func listenedStreamBecomesTheFirstEntry() async throws {
        let (paths, tracks) = try support.makeLibrary(1)
        let engine = support.makeEngine(paths)
        await engine.playStream(StreamPlaybackTests.item(artworkURL: nil))
        await engine.seek(to: 3)
        await engine.enqueue(.track(tracks[0]))
        #expect(support.ids(engine) == ["youtube:xK3pQ9mZ2aB", "t0"])
        #expect(engine.currentIndex == 0 && engine.nowPlaying?.isStream == true)
        #expect(engine.elapsedSeconds >= 2.5)                            // поток не начался заново
        try await support.waitUntil { engine.playerQueueIDs == ["youtube:xK3pQ9mZ2aB", "t0"] }
        engine.next()
        #expect(engine.current?.id == "t0")
        engine.pause()
    }

    /// Эквалайзер переключили, пока играет поток очереди: он не пересобирается (тот же элемент, та же позиция,
    /// ссылку заново не просят), а трек за ним собирается уже с новым ответом фабрики.
    @Test func queuedStreamIsNeverRebuiltOnToggle() async throws {
        let (paths, tracks) = try support.makeLibrary(2)
        let mixes = AudioMixFactoryTests()
        let calls = AudioMixFactoryTests.Calls()
        let engine = PlayerEngine(paths: paths, audioMix: mixes.factory(calls), streamAudioMix: mixes.factory(calls))
        let links = Links()
        engine.streamLinks = links.links
        await engine.play([tracks[0]], startAt: 0)
        await engine.enqueue(.track(tracks[1]))
        await engine.playNext(Self.stream("d"))                          // t0 d t1
        try await support.waitUntil { engine.playerQueueIDs == ["t0", "youtube:d", "t1"] }
        engine.next()
        try await support.waitUntil { engine.playerQueueIDs == ["youtube:d", "t1"] }
        let tapped = try #require(engine.currentPlayerItem)
        #expect(calls.made(tapped.audioMix))
        engine.pause()
        await engine.seek(to: 4)
        calls.enabled = false
        let asked = calls.items.count
        #expect(await engine.reloadAudioMix() == .streamKept(hasMix: true))
        #expect(engine.currentPlayerItem === tapped)
        #expect(abs(tapped.currentTime().seconds - 4) < 0.3)
        #expect(links.calls == ["resolve:youtube:d"])                    // ссылку заново не просили
        #expect(calls.items.dropFirst(asked).map(\.id) == ["t1"])        // трек за потоком — с новым ответом
        #expect(engine.playerQueueIDs == ["youtube:d", "t1"])
        #expect(!engine.isPlaying)
    }
}
