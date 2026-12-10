import AVFoundation
import Foundation
import Testing
import Core
import Library
@testable import Player

/// «Скачать из другого источника…» у трека, который играет или стоит в очереди (altfix): плеер переходит на новый
/// файл раньше, чем старый удаляют. Текущий — с той же секунды (длительности разошлись больше чем на 2 с — с 0:00),
/// игра и пауза сохраняются; места очереди с ним (прошлые, следующие, исходный порядок) — на новом файле; следующие
/// в движке и в AVQueuePlayer собираются заново; сессия пишется сразу и ведёт к новому файлу. Файлы — тишина
/// (AVQueuePlayer играет в реальный вывод Mac), движок — с громкостью 0.
@MainActor @Suite(.serialized, .realOutput, .cleansTemp)
struct AudioSwapTests {
    func makeLibrary() throws -> (StoragePaths, [LibraryTrack]) {
        try EngineFixtures.makeLibrary([("a", 4, 48_000), ("b", 4, 48_000), ("c", 4, 48_000)], amplitude: 0)
    }

    func makeEngine(_ paths: StoragePaths, useLocalEngine: Bool) -> PlayerEngine {
        let engine = PlayerEngine(paths: paths, savedTracks: .engine(nil, outputVolume: 0), useLocalEngine: useLocalEngine)
        engine.nowPlayingSink = { _, _, _ in }
        engine.sessionActivator = {}
        return engine
    }

    /// Новая версия трека: тот же id, другой файл ("Music/<id>-new.caf") и длительность seconds.
    func newVersion(of track: LibraryTrack, seconds: Double, paths: StoragePaths) throws -> LibraryTrack {
        let relative = "Music/\(track.id)-new.caf"
        try EngineFixtures.writeTone(paths.url(forRelativePath: relative), seconds: seconds, amplitude: 0)
        var fresh = track
        fresh.fileRelativePath = relative
        fresh.durationMs = Int(seconds * 1_000)
        fresh.provider = .soundcloud
        fresh.providerID = "777/\(track.id)"
        return fresh
    }

    func wait(_ seconds: Double, until condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .milliseconds(Int(seconds * 1_000))
        while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(20)) }
    }

    /// Файлы, которые плеер держит: план движка или элементы AVQueuePlayer.
    func heldFiles(_ engine: PlayerEngine) async -> [String] {
        await engine.settleEngine()
        if engine.useLocalEngine {
            return (await engine.local?.plannedURLs ?? []).map(\.lastPathComponent)
        }
        return engine.playerItemURLs.map(\.lastPathComponent)
    }

    func removeFile(_ paths: StoragePaths, _ track: LibraryTrack) throws {
        try FileManager.default.removeItem(at: paths.url(forRelativePath: track.fileRelativePath))
    }

    // MARK: - Позиция

    @Test func positionMapsOnlyForCloseDurations() {
        #expect(PlayerEngine.positionAfterSwap(95, oldDuration: 210, newDuration: 211.5) == 95)
        #expect(PlayerEngine.positionAfterSwap(209.5, oldDuration: 210, newDuration: 208.5) == 208.5)   // не за концом
        #expect(PlayerEngine.positionAfterSwap(95, oldDuration: 210, newDuration: 212) == 95)            // ровно 2 с
        #expect(PlayerEngine.positionAfterSwap(95, oldDuration: 210, newDuration: 212.5) == 0)           // больше 2 с
        #expect(PlayerEngine.positionAfterSwap(95, oldDuration: 210, newDuration: 180) == 0)
        #expect(PlayerEngine.positionAfterSwap(95, oldDuration: nil, newDuration: 210) == 0)
        #expect(PlayerEngine.positionAfterSwap(.nan, oldDuration: 210, newDuration: 210) == 0)
    }

    // MARK: - Текущий

    /// Играет заменённый: тот же трек с той же секунды, но уже из нового файла; старый можно удалить — пауза,
    /// «Играть» и перемотка его больше не открывают.
    @Test(arguments: [true, false])
    func replacingCurrentContinuesFromSamePointOnNewFile(useLocalEngine: Bool) async throws {
        let (paths, tracks) = try makeLibrary()
        let engine = makeEngine(paths, useLocalEngine: useLocalEngine)
        await engine.play(tracks, startAt: 0)
        await engine.seek(to: 2)
        engine.sync()
        #expect(abs(engine.elapsedSeconds - 2) < 0.2)
        let fresh = try newVersion(of: tracks[0], seconds: 4.5, paths: paths)
        let before = engine.queue.map(\.slot)
        await engine.replaceAudio(with: fresh, previousDurationMs: tracks[0].durationMs)
        #expect(engine.queue.map(\.slot) == before)
        #expect(engine.current == fresh)
        #expect(engine.isPlaying)
        engine.sync()
        #expect(abs(engine.elapsedSeconds - 2) < 0.3)                   // та же секунда
        #expect(await heldFiles(engine).first == "a-new.caf")
        #expect(!(await heldFiles(engine)).contains("a.caf"))
        try removeFile(paths, tracks[0])                                 // старый удалили — плееру не нужен
        engine.pause()
        await engine.settleEngine()
        engine.resume()
        await engine.settleEngine()
        await wait(2) { engine.isPlaying && engine.elapsedSeconds > 2.2 }
        #expect(engine.failure == nil)
        #expect(engine.current?.id == "a")
        #expect(engine.elapsedSeconds > 2.2)                            // играет дальше из нового файла
        await engine.seek(to: 4.2)                                      // новый длиннее старого — место есть
        await engine.settleEngine()
        engine.sync()
        #expect(engine.failure == nil)
        #expect(engine.current?.id == "a")
        engine.pause()
        await engine.settleEngine()
    }

    /// Длительность разошлась больше чем на 2 с — с 0:00; пауза остаётся паузой, ничего не звучит само.
    @Test(arguments: [true, false])
    func replacingCurrentWithDifferentLengthRestartsFromZero(useLocalEngine: Bool) async throws {
        let (paths, tracks) = try makeLibrary()
        let engine = makeEngine(paths, useLocalEngine: useLocalEngine)
        await engine.play(tracks, startAt: 0)
        await engine.seek(to: 2)
        engine.pause()
        await engine.settleEngine()
        let fresh = try newVersion(of: tracks[0], seconds: 8, paths: paths)
        await engine.replaceAudio(with: fresh, previousDurationMs: tracks[0].durationMs)
        #expect(!engine.isPlaying)
        #expect(engine.elapsedSeconds == 0)
        #expect(engine.current == fresh)
        #expect(await heldFiles(engine).first == "a-new.caf")
        try removeFile(paths, tracks[0])
        engine.resume()
        await engine.settleEngine()
        await wait(2) { engine.isPlaying && engine.elapsedSeconds > 0.1 }
        #expect(engine.isPlaying)
        #expect(engine.failure == nil)
        #expect(engine.current?.id == "a")
        #expect(engine.elapsedSeconds < 1.5)                            // с начала новой записи
        engine.pause()
        await engine.settleEngine()
    }

    // MARK: - Очередь

    /// Не текущий: все его места (прошлое и следующее, исходный порядок перемешанного) — на новом файле, места те же;
    /// следующие в плеере собраны заново, текущий звучит дальше без перезапуска.
    @Test(arguments: [true, false])
    func queueEntriesAndPreloadedNextPointAtNewFile(useLocalEngine: Bool) async throws {
        let (paths, tracks) = try makeLibrary()
        let (a, b, c) = (tracks[0], tracks[1], tracks[2])
        let engine = makeEngine(paths, useLocalEngine: useLocalEngine)
        await engine.play([a, b, c, a], startAt: 1)
        await engine.seek(to: 1)
        if !useLocalEngine { await wait(3) { engine.playerQueueIDs == ["b", "c", "a"] } }
        #expect(await heldFiles(engine).contains("a.caf"))              // a стоит следующим за c
        engine.sync()
        let position = engine.elapsedSeconds
        let slots = engine.queue.map(\.slot)
        let fresh = try newVersion(of: a, seconds: 6, paths: paths)
        await engine.replaceAudio(with: fresh, previousDurationMs: a.durationMs)
        #expect(engine.queue.map(\.slot) == slots)
        #expect(engine.queue.map(\.track?.fileRelativePath)
                == ["Music/a-new.caf", "Music/b.caf", "Music/c.caf", "Music/a-new.caf"])
        #expect(engine.current?.id == "b")
        engine.sync()
        #expect(engine.elapsedSeconds >= position - 0.05)               // текущий не перезапускался
        if !useLocalEngine { await wait(3) { engine.playerQueueIDs == ["b", "c", "a"] } }
        let held = await heldFiles(engine)
        #expect(held == ["b.caf", "c.caf", "a-new.caf"])
        #expect(engine.isPlaying)
        // Исходный порядок: перемешали и вернули — места те же, файл новый.
        engine.setShuffle(true)
        engine.setShuffle(false)
        #expect(engine.queue.map(\.slot) == slots)
        #expect(engine.queue.compactMap(\.track).filter { $0.id == "a" }.allSatisfy { $0 == fresh })
        engine.pause()
        await engine.settleEngine()
    }

    /// Трека нет в очереди — ничего не трогается: ни звук, ни метка сессии.
    @Test func trackOutsideTheQueueChangesNothing() async throws {
        let (paths, tracks) = try makeLibrary()
        let engine = makeEngine(paths, useLocalEngine: true)
        await engine.play([tracks[1], tracks[2]], startAt: 0)
        let mark = engine.sessionMark
        let queue = engine.queue
        await engine.replaceAudio(with: try newVersion(of: tracks[0], seconds: 4, paths: paths), previousDurationMs: 4_000)
        #expect(engine.queue == queue)
        #expect(engine.sessionMark == mark)
        engine.pause()
        await engine.settleEngine()
    }

    // MARK: - Сессия

    /// Сессия после замены: снимок — с новой секундой и пишется сразу (метка сменилась); восстановленный из него
    /// плеер ставит трек с новым файлом.
    @Test func sessionIsRewrittenAndRestoresTheNewFile() async throws {
        let (paths, tracks) = try makeLibrary()
        let engine = makeEngine(paths, useLocalEngine: true)
        await engine.play([tracks[0], tracks[1]], startAt: 0)
        await engine.seek(to: 2)
        engine.pause()
        await engine.settleEngine()
        var schedule = PlayerSessionSchedule()
        let first = schedule.isDue(engine.sessionMark, at: .now)
        #expect(first)
        let fresh = try newVersion(of: tracks[0], seconds: 8, paths: paths)
        await engine.replaceAudio(with: fresh, previousDurationMs: tracks[0].durationMs)
        let afterSwap = schedule.isDue(engine.sessionMark, at: .now)
        #expect(afterSwap)                                              // пишется сразу, хоть и на паузе
        let snapshot = try #require(engine.sessionSnapshot())
        #expect(snapshot.position == 0)                                 // другая длина — с начала
        #expect(snapshot.entries.map(\.item) == [.track(id: "a"), .track(id: "b")])
        let file = PlayerSessionFile(url: TempFiles.url("session", suffix: ".json"))
        try file.save(snapshot)
        let saved = try #require(file.load(PlayerSession.self, isCurrent: { $0.isValid }))
        let next = makeEngine(paths, useLocalEngine: true)
        next.restore(saved, tracks: ["a": fresh, "b": tracks[1]], stream: { _ in nil })
        #expect(next.current == fresh)
        #expect(next.restoredPosition == 0)
    }

    /// Сессия прошлого запуска ещё не собрана (на паузе после запуска): меняется только её секунда; «Играть» собирает
    /// уже новый файл.
    @Test(arguments: [4.5, 8.0])
    func restoredSessionTakesTheNewFile(newSeconds: Double) async throws {
        let (paths, tracks) = try makeLibrary()
        let engine = makeEngine(paths, useLocalEngine: true)
        let session = PlayerSession(entries: [.init(slot: UUID(), item: .track(id: "a")),
                                              .init(slot: UUID(), item: .track(id: "b"))],
                                    currentIndex: 0, position: 2, savedAt: Date())
        engine.restore(session, tracks: ["a": tracks[0], "b": tracks[1]], stream: { _ in nil })
        #expect(engine.restoredPosition == 2)
        let fresh = try newVersion(of: tracks[0], seconds: newSeconds, paths: paths)
        let mark = engine.sessionMark
        await engine.replaceAudio(with: fresh, previousDurationMs: tracks[0].durationMs)
        let expected = newSeconds == 8 ? 0.0 : 2.0
        #expect(engine.restoredPosition == expected)
        #expect(engine.sessionSnapshot()?.position == expected)
        #expect(engine.sessionMark != mark)
        #expect(engine.current == fresh)
        #expect(await heldFiles(engine).isEmpty)                        // ничего не собрано
        try removeFile(paths, tracks[0])
        engine.resume()
        await wait(3) { engine.isPlaying && engine.elapsedSeconds > expected + 0.1 }
        #expect(engine.failure == nil)
        #expect(engine.current?.id == "a")
        #expect(await heldFiles(engine).first == "a-new.caf")
        engine.pause()
        await engine.settleEngine()
    }
}
