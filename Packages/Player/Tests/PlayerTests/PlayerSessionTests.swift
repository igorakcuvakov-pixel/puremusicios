import Foundation
import os
import Testing
import Core
import Library
@testable import Player

/// Перезапуск приложения: снимок сессии плеера в файл и обратно — на паузе, без автоигры, с той же секунды.
/// Трек, которого больше нет в библиотеке, выпадает; битый файл удаляется и не роняет запуск.
@MainActor @Suite(.serialized, .cleansTemp)
struct PlayerSessionTests {
    static let streamRequest = StreamRequest(id: "youtube:abc", title: "Поток", artist: "Кто-то", album: nil,
                                             durationSeconds: 200, artworkURL: URL(string: "https://i.ytimg.com/x.jpg"))

    func makeEngine(_ paths: StoragePaths) -> (PlayerEngine, Published) {
        let engine = PlayerEngine(paths: paths)
        let published = Published()
        engine.nowPlayingSink = { info, elapsed, rate in published.items.append((info?.id, elapsed, rate)) }
        engine.sessionActivator = { published.activations += 1 }
        return (engine, published)
    }

    @MainActor final class Published {
        var items: [(id: String?, elapsed: Double, rate: Double)] = []
        var activations = 0
        var resolves = 0
    }

    func session(_ ids: [String], current: Int, position: Double, shuffled: [UUID]? = nil,
                 repeatMode: RepeatMode = .off) -> PlayerSession {
        PlayerSession(entries: ids.map { PlayerSession.Entry(slot: UUID(), item: .track(id: $0)) }, currentIndex: current,
                      originalOrder: shuffled, isShuffled: shuffled != nil, repeatMode: repeatMode, position: position,
                      savedAt: Date(timeIntervalSince1970: 1_800_000_000))
    }

    func wait(_ seconds: Double, until condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .milliseconds(Int(seconds * 1_000))
        while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(20)) }
    }

    // MARK: - Файл

    @Test func snapshotRoundTripsThroughFile() throws {
        let url = TempFiles.url("session", suffix: ".json")
        let file = PlayerSessionFile(url: url)
        var saved = session(["a", "b"], current: 1, position: 42.5, repeatMode: .all)
        saved.entries.append(PlayerSession.Entry(slot: UUID(), item: .stream(request: Self.streamRequest)))
        saved.originalOrder = saved.entries.reversed().map(\.slot)
        saved.isShuffled = true
        try file.save(saved)
        let loaded = try #require(file.load(PlayerSession.self, isCurrent: \.isValid))
        #expect(loaded == saved)
        // Человекочитаемый JSON: id трека и поток без ссылки.
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.contains("\"track\"") && text.contains("youtube:abc") && !text.contains("googlevideo"))
    }

    @Test func corruptOrOldFileIsDeletedAndIgnored() throws {
        let lines = OSAllocatedUnfairLock<[String]>(initialState: [])
        let url = TempFiles.url("session", suffix: ".json")
        let file = PlayerSessionFile(url: url, log: { line in lines.withLock { $0.append(line) } })
        // Нет файла — молча nil.
        #expect(file.load(PlayerSession.self) == nil)
        #expect(lines.withLock { $0.isEmpty })
        // Мусор — nil, файл удалён, строка в журнал.
        try Data("{\"version\":1,\"entries\":[{".utf8).write(to: url)
        #expect(file.load(PlayerSession.self, isCurrent: \.isValid) == nil)
        #expect(!FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))
        #expect(lines.withLock { $0.count } == 1)
        // Старый формат (другая версия) — так же.
        var old = session(["a"], current: 0, position: 1)
        old.version = 0
        try file.save(old)
        #expect(file.load(PlayerSession.self, isCurrent: \.isValid) == nil)
        #expect(!FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))
        // Текущий за пределами очереди — неверные данные.
        try file.save(session(["a"], current: 3, position: 1))
        #expect(file.load(PlayerSession.self, isCurrent: \.isValid) == nil)
        #expect(lines.withLock { $0.count } == 3)
    }

    @Test func writerKeepsLastAndRemovesOnNil() throws {
        let url = TempFiles.url("session", suffix: ".json")
        let file = PlayerSessionFile(url: url)
        let writer = PlayerSessionWriter<PlayerSession>(file: file)
        for position in [1.0, 2, 3] { writer.send(session(["a"], current: 0, position: position)) }
        writer.wait()
        #expect(file.load(PlayerSession.self)?.position == 3)
        writer.send(nil)
        writer.wait()
        #expect(!FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))
    }

    @Test func windowKeepsAtMost500AroundCurrent() {
        #expect(PlayerSession.window(count: 40, around: 39) == 0..<40)
        #expect(PlayerSession.window(count: 1_200, around: 50) == 0..<500)
        #expect(PlayerSession.window(count: 1_200, around: 600) == 500..<1_000)
        #expect(PlayerSession.window(count: 1_200, around: 1_150) == 700..<1_200)
    }

    @Test func scheduleSavesChangesAtOnceAndPositionEveryInterval() {
        var schedule = PlayerSessionSchedule(interval: .seconds(5))
        let t0 = ContinuousClock.now
        func due(_ mark: PlayerSessionSchedule.Mark, _ seconds: Double) -> Bool {
            schedule.isDue(mark, at: t0 + .milliseconds(Int(seconds * 1_000)))
        }
        let paused = PlayerSessionSchedule.Mark(current: UUID(), count: 3, last: UUID(), stream: nil, isPlaying: false,
                                                isShuffled: false, repeatMode: .off, seeks: 0)
        #expect(due(paused, 0))
        #expect(!due(paused, 60), "на паузе без перемен — ничего")
        var seeked = paused
        seeked.seeks = 1
        #expect(due(seeked, 61), "перемотка — сразу")
        var playing = seeked
        playing.isPlaying = true
        #expect(due(playing, 62), "игра пошла — сразу")
        #expect(!due(playing, 64))
        #expect(due(playing, 67), "играет — раз в 5 с")
        #expect(due(seeked, 67.5), "пауза — сразу")
    }

    // MARK: - Снимок плеера

    @Test func engineSnapshotRestoresIntoFreshEngine() async throws {
        let (paths, tracks) = try PlayerEngineTests().makeLibrary()
        let (engine, _) = makeEngine(paths)
        engine.shuffler = { $0.reverse() }
        engine.setShuffle(true)
        engine.setRepeat(.all)
        await engine.play(tracks + [tracks[0]], startAt: 1)      // «b», за ним — перемешанные «a», «a»
        await engine.seek(to: 3)
        engine.pause()
        let snapshot = try #require(engine.sessionSnapshot())
        #expect(snapshot.entries.count == 3)
        #expect(snapshot.currentIndex == 0)
        #expect(snapshot.isShuffled && snapshot.repeatMode == .all)
        #expect(snapshot.originalOrder?.count == 3)
        #expect(abs(snapshot.position - 3) < 0.5)

        let (fresh, published) = makeEngine(paths)
        let byID = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0) })
        let outcome = fresh.restore(snapshot, tracks: byID, stream: { _ in nil })
        #expect(outcome == .init(restored: 3, dropped: 0, currentDropped: false))
        #expect(fresh.queue.map(\.slot) == engine.queue.map(\.slot))
        #expect(fresh.current?.id == "b")
        #expect(fresh.isShuffled && fresh.repeatMode == .all)
        // Выключить перемешивание — исходный порядок прошлого запуска: a, b, a.
        fresh.setShuffle(false)
        #expect(fresh.queue.map(\.id) == ["a", "b", "a"])
        #expect(fresh.currentIndex == 1)
        #expect(published.activations == 0)
    }

    @Test func restoreIsPausedWithoutAutoplayOrAudioSession() async throws {
        let (paths, tracks) = try PlayerEngineTests().makeLibrary()
        let (engine, published) = makeEngine(paths)
        let byID = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0) })
        engine.restore(session(["a", "b"], current: 1, position: 4), tracks: byID, stream: { _ in nil })
        #expect(engine.current?.id == "b")
        #expect(!engine.isPlaying)
        #expect(!engine.isIdle, "очередь стоит на паузе: «следующим» встаёт за текущим, а не играет сразу")
        #expect(engine.currentPlayerItem == nil, "ничего не собрано")
        #expect(engine.restoredPosition == 4)
        #expect(engine.elapsedSeconds == 4)
        #expect(published.activations == 0, "аудиосессия не тронута — чужой звук играет")
        // Экран блокировки: текущий, 4 с, на паузе.
        let last = try #require(published.items.last)
        #expect(last.id == "b" && last.elapsed == 4 && last.rate == 0)
        // Конец очереди ещё не зазвучал — радио при запуске не добирает.
        #expect(engine.lastEntryKey == nil)
        // Прошло время — ничего не заиграло само.
        try await Task.sleep(for: .milliseconds(600))
        #expect(!engine.isPlaying && engine.currentPlayerItem == nil && published.activations == 0)
        // «Играть следующим» на паузе — за текущим, ничего не играет.
        await engine.playNext(.track(tracks[0]))
        #expect(engine.queue.map(\.id) == ["a", "b", "a"])
        #expect(!engine.isPlaying && published.activations == 0)
    }

    @Test func playResumesFromSavedPosition() async throws {
        let (paths, tracks) = try PlayerEngineTests().makeLibrary()
        let (engine, published) = makeEngine(paths)
        let byID = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0) })
        engine.restore(session(["a", "b"], current: 0, position: 6), tracks: byID, stream: { _ in nil })
        // Перемотка до игры — запоминается.
        await engine.seek(to: 5)
        #expect(engine.elapsedSeconds == 5 && engine.restoredPosition == 5)
        #expect(engine.seekCount == 1)
        engine.togglePlayPause()
        #expect(engine.isPlaying)
        await wait(3) { published.activations == 1 }
        engine.sync()
        #expect(engine.current?.id == "a")
        #expect(engine.elapsedSeconds >= 4.9 && engine.elapsedSeconds < 6.5, "с 5 с, а не с начала: \(engine.elapsedSeconds)")
        #expect(engine.restoredPosition == nil)
        #expect(published.activations == 1, "аудиосессия — когда звук пошёл")
        engine.pause()
        #expect(!engine.isPlaying)
    }

    @Test func positionPastTheEndStartsFromZero() throws {
        let (paths, tracks) = try PlayerEngineTests().makeLibrary()
        let (engine, _) = makeEngine(paths)
        let byID = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0) })
        engine.restore(session(["a"], current: 0, position: 10.5), tracks: byID, stream: { _ in nil })   // трек 10 с
        #expect(engine.elapsedSeconds == 0 && engine.restoredPosition == 0)
    }

    @Test func missingTracksDropOutCurrentFallsToNextFromZero() throws {
        let (paths, tracks) = try PlayerEngineTests().makeLibrary()
        let byID = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0) })
        // Удалён один из следующих — просто выпал, текущий с той же секунды.
        let (kept, _) = makeEngine(paths)
        let first = kept.restore(session(["a", "gone", "b"], current: 0, position: 3), tracks: byID, stream: { _ in nil })
        #expect(first == .init(restored: 2, dropped: 1, currentDropped: false))
        #expect(kept.queue.map(\.id) == ["a", "b"])
        #expect(kept.current?.id == "a" && kept.elapsedSeconds == 3)
        // Удалён текущий — следующий уцелевший с нуля.
        let (next, _) = makeEngine(paths)
        let second = next.restore(session(["a", "gone", "b"], current: 1, position: 7), tracks: byID, stream: { _ in nil })
        #expect(second == .init(restored: 2, dropped: 1, currentDropped: true))
        #expect(next.current?.id == "b" && next.elapsedSeconds == 0)
        // После удалённого текущего — никого: плеер пуст.
        let (empty, published) = makeEngine(paths)
        let third = empty.restore(session(["a", "gone"], current: 1, position: 7), tracks: byID, stream: { _ in nil })
        #expect(third.restored == 0 && third.currentDropped)
        #expect(empty.queue.isEmpty && empty.current == nil && empty.isIdle)
        #expect(published.items.isEmpty)
        // Повтор всего — с начала очереди.
        let (wrap, _) = makeEngine(paths)
        wrap.restore(session(["a", "gone"], current: 1, position: 7, repeatMode: .all), tracks: byID,
                     stream: { _ in nil })
        #expect(wrap.current?.id == "a" && wrap.elapsedSeconds == 0)
    }

    @Test func streamsRestoreOnlyIfResolvableAndAreNotResolvedAtLaunch() throws {
        let (paths, tracks) = try PlayerEngineTests().makeLibrary()
        let (engine, published) = makeEngine(paths)
        engine.streamLinks = StreamLinks(resolve: { request in
            published.resolves += 1
            throw PlayerError.streamFailed(id: request.id, network: true)
        }, forget: { _ in })
        let other = StreamRequest(id: "file:x", title: "Свой файл", artist: nil, durationSeconds: 30, artworkURL: nil)
        var saved = session(["a"], current: 0, position: 0)
        saved.entries = [PlayerSession.Entry(slot: UUID(), item: .stream(request: Self.streamRequest)),
                         PlayerSession.Entry(slot: UUID(), item: .stream(request: other))] + saved.entries
        saved.position = 33
        let byID = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0) })
        let outcome = engine.restore(saved, tracks: byID) { request in
            request.id.hasPrefix("youtube:") ? .stream(request) : nil
        }
        #expect(outcome == .init(restored: 2, dropped: 1, currentDropped: false))
        #expect(engine.queue.map(\.id) == ["youtube:abc", "a"])
        #expect(engine.nowPlaying?.isStream == true && engine.elapsedSeconds == 33)
        #expect(published.items.last?.id == "youtube:abc")
        #expect(published.resolves == 0, "ссылка — когда поток заиграет, не при запуске")
    }

    @Test func podcastKeepsItsOwnResumePosition() throws {
        let (paths, tracks) = try PlayerEngineTests().makeLibrary()
        var talk = tracks[0]
        talk.kind = .podcast
        let (engine, _) = makeEngine(paths)
        engine.resumeOffset = { $0.id == "a" ? 2.5 : nil }
        engine.restore(session(["a"], current: 0, position: 7), tracks: ["a": talk], stream: { _ in nil })
        #expect(engine.elapsedSeconds == 2.5, "у подкаста продолжение — его, а не снимка")
    }

    @Test func busyEngineIsNotOverwritten() async throws {
        let (paths, tracks) = try PlayerEngineTests().makeLibrary()
        let (engine, _) = makeEngine(paths)
        await engine.play(tracks, startAt: 1)
        let byID = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0) })
        let outcome = engine.restore(session(["a"], current: 0, position: 3), tracks: byID, stream: { _ in nil })
        #expect(outcome.skipped)
        #expect(engine.current?.id == "b")
        engine.pause()
    }
}

/// То же на своём движке (план 10b — путь сохранённых треков по умолчанию): «Играть» после восстановления — с той же
/// секунды. Реальный вывод Mac, громкость 0; по одному.
@MainActor @Suite(.serialized, .realOutput, .cleansTemp)
struct PlayerSessionEngineTests {
    @Test func localEngineResumesFromSavedPosition() async throws {
        let (paths, tracks) = try EngineFixtures.makeLibrary([("one", 8, 48_000), ("two", 3, 48_000)])
        let engine = PlayerEngine(paths: paths, savedTracks: .engine(nil, outputVolume: 0))
        engine.nowPlayingSink = { _, _, _ in }
        let saved = PlayerSession(entries: tracks.map { PlayerSession.Entry(slot: UUID(), item: .track(id: $0.id)) },
                                  currentIndex: 0, position: 4, savedAt: Date())
        engine.restore(saved, tracks: Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0) }), stream: { _ in nil })
        #expect(!engine.isPlaying && engine.elapsedSeconds == 4)
        engine.resume()
        let deadline = ContinuousClock.now + .seconds(3)
        while engine.elapsedSeconds < 4.05, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
            engine.sync()
        }
        await engine.settleEngine()
        engine.sync()
        #expect(engine.isPlaying)
        #expect(engine.current?.id == "one")
        #expect(engine.elapsedSeconds >= 3.95 && engine.elapsedSeconds < 5, "с 4 с: \(engine.elapsedSeconds)")
        engine.pause()
        await engine.settleEngine()
    }
}
