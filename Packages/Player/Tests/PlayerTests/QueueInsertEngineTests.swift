import AVFoundation
import Foundation
import Testing
import Core
import Library
@testable import Player

/// «Играть следующим» и «В конец очереди» на своём движке (план 16 поверх плана 10b): операции очереди — в общем
/// слое, движку достаются только треки. Поток очереди движок обходит: он играет путём AVQueuePlayer, когда до него
/// дошла очередь. Файлы — тишина: AVQueuePlayer играет в реальный вывод Mac на полной громкости, движок — с громкостью 0.
@MainActor @Suite(.serialized, .realOutput, .cleansTemp)
struct QueueInsertEngineTests {
    let switching = EngineSwitchTests()

    /// Ссылки потоков: тишина из той же временной библиотеки.
    @MainActor final class Links {
        var calls: [String] = []
        /// Пре-резолвы (`StreamLinks.prefetch`) — отдельно от ссылок для игры.
        var prefetched: [String] = []
        let url: URL

        init(url: URL) {
            self.url = url
        }

        var links: StreamLinks {
            StreamLinks(resolve: { [self] request in
                calls.append("resolve:\(request.id)")
                return StreamLink(url: url, durationSeconds: 2, fromCache: false)
            }, forget: { [self] request in
                calls.append("forget:\(request.id)")
            }, prefetch: { [self] request in
                prefetched.append(request.id)
            })
        }
    }

    func makeLibrary(_ spec: [(String, Double)]) throws -> (StoragePaths, [LibraryTrack], Links) {
        let (paths, tracks) = try EngineFixtures.makeLibrary(spec.map { ($0.0, $0.1, 48_000) }, amplitude: 0)
        let streamURL = paths.musicDir.appending(path: "stream.caf")
        try EngineFixtures.writeTone(streamURL, seconds: 2, amplitude: 0)
        return (paths, tracks, Links(url: streamURL))
    }

    func makeEngine(_ paths: StoragePaths, links: Links) -> PlayerEngine {
        let engine = PlayerEngine(paths: paths, savedTracks: .engine(nil, outputVolume: 0))
        engine.nowPlayingSink = { _, _, _ in }
        engine.streamLinks = links.links
        return engine
    }

    /// «Следующим» встаёт в движок сразу за текущим; поток в конце — в движок не попадает, ссылку не трогаем.
    @Test func playNextAndEnqueueOnTheEngine() async throws {
        let (paths, tracks, links) = try makeLibrary([("a", 4), ("b", 4), ("c", 4)])
        let engine = makeEngine(paths, links: links)
        await engine.play(Array(tracks[0..<2]), startAt: 0)
        await engine.playNext(.track(tracks[2]))
        #expect(engine.queue.map(\.id) == ["a", "c", "b"])
        #expect(engine.upcomingIndices(after: 0) == [1, 2])
        #expect(await switching.backend(engine) == .engine)
        #expect(await engine.local?.plannedTokens.count == 3)               // a и два следующих: c, b
        await engine.enqueue(QueueInsertTests.stream("s"))
        #expect(engine.queue.map(\.id) == ["a", "c", "b", "youtube:s"])
        #expect(engine.upcomingIndices(after: 2) == [])                     // за b — поток: движок на нём стоп
        #expect(links.calls.isEmpty)
        engine.next()
        #expect(engine.current?.id == "c")
        await engine.settleEngine()
        await switching.wait(1) { engine.isPlaying && engine.elapsedSeconds > 0.1 }
        #expect(engine.current?.id == "c")
        #expect(await switching.backend(engine) == .engine)
        engine.pause()
        await engine.settleEngine()
    }

    /// Движок доиграл трек, за ним поток очереди: он играет путём AVQueuePlayer, ссылка добыта один раз.
    /// Переключатель движка поток не пересобирает.
    @Test func queuedStreamAfterTheEngineQueuePlaysOnTheQueuePlayer() async throws {
        let (paths, tracks, links) = try makeLibrary([("a", 0.6)])
        let engine = makeEngine(paths, links: links)
        await engine.play(tracks, startAt: 0)
        await engine.enqueue(QueueInsertTests.stream("s"))
        #expect(engine.queue.map(\.id) == ["a", "youtube:s"])
        // Поток собран и стоит в AVQueuePlayer (пока ссылка добывается, экран уже показывает его).
        await switching.wait(5) { engine.nowPlaying?.id == "youtube:s" && engine.currentPlayerItem != nil }
        #expect(engine.isPlaying)
        #expect(engine.nowPlaying?.isStream == true)
        #expect(engine.current == nil)                                      // не трек библиотеки
        #expect(engine.nowPlaying?.durationSeconds == 2)                    // точная — из ссылки
        #expect(await switching.backend(engine) == .queuePlayer)
        #expect(links.calls == ["resolve:youtube:s"])
        let item = try #require(engine.currentPlayerItem)
        await engine.setUseLocalEngine(false)
        await engine.setUseLocalEngine(true)
        #expect(engine.currentPlayerItem === item)
        #expect(links.calls == ["resolve:youtube:s"])
        engine.pause()
        await engine.settleEngine()
    }

    /// За текущим треком движка — поток очереди: его ссылка добывается заранее (пре-резолв прослушки, кэш ссылок),
    /// пока трек играет, — стык не ждёт сети. Один раз на место в очереди; ссылка для игры — на стыке, как раньше.
    @Test func streamAfterTheCurrentTrackIsPrefetchedWhileItPlays() async throws {
        let (paths, tracks, links) = try makeLibrary([("a", 4), ("b", 1.5)])
        let engine = makeEngine(paths, links: links)
        await engine.play(tracks, startAt: 0)
        await engine.enqueue(QueueInsertTests.stream("s"))
        #expect(engine.queue.map(\.id) == ["a", "b", "youtube:s"])
        await engine.settleEngine()
        #expect(links.prefetched.isEmpty)                                   // за a — b: рано
        engine.next()                                                       // b, за ним — поток
        await switching.wait(1) { !links.prefetched.isEmpty }
        #expect(links.prefetched == ["youtube:s"])
        #expect(engine.current?.id == "b")
        #expect(links.calls.isEmpty)                                        // b ещё играет
        engine.setRepeat(.off)                                              // следующие пересобраны — второй раз нет
        await engine.settleEngine()
        await switching.wait(5) { engine.nowPlaying?.id == "youtube:s" && engine.currentPlayerItem != nil }
        #expect(engine.nowPlaying?.id == "youtube:s" && engine.isPlaying)
        #expect(links.prefetched == ["youtube:s"])
        #expect(links.calls == ["resolve:youtube:s"])
        engine.pause()
        await engine.settleEngine()
    }

    /// «Следующим» — поток сразу за играющим треком: пре-резолв тут же, трек играет дальше.
    @Test func streamPlayedNextIsPrefetchedAtOnce() async throws {
        let (paths, tracks, links) = try makeLibrary([("a", 4), ("b", 4)])
        let engine = makeEngine(paths, links: links)
        await engine.play(tracks, startAt: 0)
        await engine.playNext(QueueInsertTests.stream("s"))
        #expect(engine.queue.map(\.id) == ["a", "youtube:s", "b"])
        await switching.wait(1) { !links.prefetched.isEmpty }
        #expect(links.prefetched == ["youtube:s"])
        #expect(engine.current?.id == "a" && engine.isPlaying)
        #expect(links.calls.isEmpty)
        #expect(await switching.backend(engine) == .engine)
        engine.pause()
        await engine.settleEngine()
    }

    /// Движок пропускает битый трек, а за ним — поток: поток играет путём AVQueuePlayer.
    @Test func brokenTrackBeforeAStreamHandsOverToTheQueuePlayer() async throws {
        let (paths, tracks, links) = try makeLibrary([("a", 4), ("x", 1)])
        try FileManager.default.removeItem(at: paths.musicDir.appending(path: "x.caf"))
        let engine = makeEngine(paths, links: links)
        await engine.play(tracks, startAt: 0)
        await engine.enqueue(QueueInsertTests.stream("s"))
        #expect(engine.upcomingIndices(after: 0) == [1])
        engine.next()
        await switching.wait(5) { engine.nowPlaying?.id == "youtube:s" && engine.currentPlayerItem != nil }
        #expect(engine.nowPlaying?.id == "youtube:s" && engine.isPlaying)
        #expect(engine.failure == .missingFile(trackID: "x"))
        #expect(await switching.backend(engine) == .queuePlayer)
        engine.pause()
        await engine.settleEngine()
    }

    /// Очередь движка доиграла: ничего не звучит — поставленный трек сразу играет, очередь — из него одного.
    @Test func finishedEngineQueuePlaysTheQueuedTrack() async throws {
        let (paths, tracks, links) = try makeLibrary([("a", 0.6), ("b", 4)])
        let engine = makeEngine(paths, links: links)
        await engine.play([tracks[0]], startAt: 0)
        #expect(!engine.isIdle)
        await switching.wait(4) { !engine.isPlaying }
        #expect(engine.isIdle)
        await engine.enqueue(.track(tracks[1]))
        #expect(engine.queue.map(\.id) == ["b"])
        #expect(engine.current?.id == "b" && engine.isPlaying)
        #expect(await switching.backend(engine) == .engine)
        engine.pause()
        await engine.settleEngine()
    }
}
