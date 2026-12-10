import Foundation
import Synchronization
import Testing
import Core
import Library
import Packer
import Recognizer
import Sourcing
@testable import Downloader

/// «Скачать из другого источника…» через очередь: тот же путь сохранения (resolve → загрузка → упаковка с проверкой),
/// но файл заменяет звук трека. Сеть подделана: файлы — фикстуры Packer, «SoundCloud» — подставной источник.
@Suite(.serialized, .cleansTemp)
struct ReplaceAudioSaveTests {
    /// Тот же трек на «SoundCloud» (10 с, как трек библиотеки).
    static let twin = Candidate(provider: .soundcloud, providerID: "777/kino/zvezda", title: "Звезда по имени Солнце",
                                artist: "Кино", album: nil, durationSeconds: 10,
                                thumbnailURL: URL(string: "https://i1.sndcdn.com/artworks-x-t500x500.jpg"))

    struct Setup {
        let store: LibraryStore
        let router: SaveRouter
        let aliases: SourceAliases
        let youtube: DownloadQueue
        let soundcloud: DownloadQueue
        let trackID: String
        let playlist: String
    }

    /// Библиотека с треком YouTube (лайк, плейлист); очередь «SoundCloud» отдаёт opus251-10s.webm под длительность
    /// `twinSeconds` или падает с `twinError`.
    func setup(twinError: Error? = nil, twinSeconds: Double = 10, twinDelay: Double = 0) async throws -> Setup {
        let root = TempFiles.url("replace-save")
        let store = try LibraryStore(paths: StoragePaths(root: root))
        let covers = CoverStore(paths: store.paths)
        let opus = try Data(contentsOf: PackerFixture.url("opus251-10s.webm"))
        let youtube = DownloadQueue(source: ProviderSource(provider: .youtube, stream: .test(length: Int64(opus.count))),
                                    store: store, covers: covers, fetcher: StreamFetcher(transport: rangeServer(opus)),
                                    imageTransport: imageServer(redPNG()))
        let stream = ResolvedStream.test(length: Int64(opus.count), duration: twinSeconds)
        let soundcloud = DownloadQueue(source: ProviderSource(provider: .soundcloud, stream: stream, error: twinError,
                                                              delay: twinDelay),
                                       store: store, covers: covers, fetcher: StreamFetcher(transport: rangeServer(opus)),
                                       imageTransport: imageServer(redPNG()))
        let aliases = SourceAliases(file: root.appending(path: "source-aliases.json"))
        let picker = SourcePicker(sources: [], preferences: SourcePreferencesBox(SourcePreferences()), book: OfferBook())
        let router = SaveRouter(queues: [.youtube: youtube, .soundcloud: soundcloud], picker: picker, aliases: aliases,
                                store: store)
        guard case .done(let trackID) = await collect(await youtube.save(.kino)).last else {
            Issue.record("трек библиотеки не сохранился")
            throw CancellationError()
        }
        try store.place(trackID: trackID, in: .liked)
        let playlist = try store.createPlaylist(name: "Дорога")
        try store.place(trackID: trackID, in: .playlist(playlist))
        return Setup(store: store, router: router, aliases: aliases, youtube: youtube, soundcloud: soundcloud,
                     trackID: trackID, playlist: playlist)
    }

    func exists(_ store: LibraryStore, _ relative: String) -> Bool {
        FileManager.default.fileExists(atPath: store.paths.url(forRelativePath: relative).path(percentEncoded: false))
    }

    @Test func replaceKeepsTheTrackAndSwapsItsSource() async throws {
        let s = try await setup()
        let before = try #require(try s.store.allTracks().first)
        let states = await collect(await s.soundcloud.replace(Self.twin, trackID: s.trackID))

        #expect(Array(states.dropLast()).contains(.packing))
        #expect(states.last == .done(trackID: s.trackID))
        let tracks = try s.store.allTracks()
        #expect(tracks.count == 1)
        let after = try #require(tracks.first)
        #expect(after.id == s.trackID && after.title == before.title && after.artistName == before.artistName)
        #expect(after.createdAt == before.createdAt && after.coverSHA256 == before.coverSHA256)
        #expect(after.provider == .soundcloud && after.providerID == Self.twin.providerID)
        #expect(after.fileRelativePath != before.fileRelativePath)
        #expect(!exists(s.store, before.fileRelativePath))                   // старый файл убран после записи
        #expect(exists(s.store, after.fileRelativePath))
        #expect(try s.store.shelf().liked.map(\.id) == [s.trackID])
        #expect(try s.store.shelf().playlist(s.playlist)?.items.map(\.id) == [s.trackID])
        let analysis = try #require(try s.store.currentAnalysis(trackID: s.trackID))  // анализ — нового звука
        #expect("Music/\(analysis.fileVersionID).caf" == after.fileRelativePath)
        #expect(try files(in: s.store.paths.stagingDir).isEmpty)
    }

    /// Плеер держит старый файл: замена отдаётся ему ДО удаления — в обработчике старый файл ещё на месте, трек уже
    /// новый; «Готово» — после того, как обработчик вернулся, и только тогда старого файла нет.
    @Test func oldFileIsRemovedOnlyAfterThePlayerLetsGo() async throws {
        let s = try await setup()
        let before = try #require(try s.store.allTracks().first)
        let seen = Mutex<[ReplacedAudio]>([])
        let oldExisted = Mutex(false)
        let store = s.store
        s.store.audioSwaps.connect { replaced in
            oldExisted.withLock {
                $0 = FileManager.default.fileExists(
                    atPath: store.paths.url(forRelativePath: replaced.oldRelativePath).path(percentEncoded: false))
            }
            try? await Task.sleep(for: .milliseconds(100))           // плеер переключается
            seen.withLock { $0.append(replaced) }
        }
        let states = await collect(await s.soundcloud.replace(Self.twin, trackID: s.trackID))
        #expect(states.last == .done(trackID: s.trackID))
        let replaced = try #require(seen.withLock { $0 }.first)
        #expect(oldExisted.withLock { $0 })
        #expect(replaced.track == (try s.store.allTracks().first))
        #expect(replaced.track.provider == .soundcloud)
        #expect(replaced.oldRelativePath == before.fileRelativePath)
        #expect(replaced.oldDurationMs == before.durationMs)
        #expect(replaced.oldSourceKey == Candidate.kino.id)
        #expect(!exists(s.store, before.fileRelativePath))
    }

    /// Обработчик не отпустил файл вовремя — замена готова, но старый файл не трогается (подберёт StartupSweep).
    @Test func heldOldFileIsLeftForTheSweep() async throws {
        let s = try await setup()
        let before = try #require(try s.store.allTracks().first)
        s.store.audioSwaps.connect(within: .milliseconds(100)) { _ in try? await Task.sleep(for: .seconds(30)) }
        let states = await collect(await s.soundcloud.replace(Self.twin, trackID: s.trackID))
        #expect(states.last == .done(trackID: s.trackID))
        #expect(exists(s.store, before.fileRelativePath))
        #expect(try s.store.allTracks().first?.fileRelativePath != before.fileRelativePath)
    }

    /// Источник упал — трек как был: тот же файл, тот же паспорт.
    @Test func failedSourceLeavesTheTrackUntouched() async throws {
        let s = try await setup(twinError: SourceAccessError.gone(.soundcloud))
        let before = try #require(try s.store.allTracks().first)
        let states = await collect(await s.soundcloud.replace(Self.twin, trackID: s.trackID))
        #expect(states.last == .failed(.sourceUnavailable))
        #expect(try s.store.allTracks() == [before])
        #expect(exists(s.store, before.fileRelativePath))
    }

    /// Скачалось не всё (длительность не сошлась с источником) — проверка не прошла, трек как был.
    @Test func unverifiedFileLeavesTheTrackUntouched() async throws {
        let s = try await setup(twinSeconds: 30)
        let before = try #require(try s.store.allTracks().first)
        let states = await collect(await s.soundcloud.replace(Self.twin, trackID: s.trackID))
        #expect(states.last == .failed(.corruptSource))
        #expect(try s.store.allTracks() == [before])
        #expect(try files(in: s.store.paths.musicDir) == [String(before.fileRelativePath.dropFirst("Music/".count))])
    }

    /// Эта версия уже лежит отдельным треком — чужой трек не трогаем; уже и есть источник трека — сразу готово.
    @Test func versionOfAnotherTrackIsRefusedOwnSourceIsDone() async throws {
        let s = try await setup()
        guard case .done(let other) = await collect(await s.soundcloud.save(Self.twin)).last else {
            Issue.record("второй трек не сохранился")
            return
        }
        #expect(other != s.trackID)
        #expect(await collect(await s.soundcloud.replace(Self.twin, trackID: s.trackID)) == [.failed(.alreadyInLibrary)])
        #expect(await collect(await s.youtube.replace(.kino, trackID: s.trackID)) == [.done(trackID: s.trackID)])
        #expect(Set(try s.store.allTracks().map(\.provider)) == [.youtube, .soundcloud])
    }

    @Test func goneTrackIsReported() async throws {
        let s = try await setup()
        try s.store.deleteTrack(id: s.trackID)
        #expect(await collect(await s.soundcloud.replace(Self.twin, trackID: s.trackID)) == [.failed(.trackGone)])
    }

    /// Через `SaveRouter.exact`: ровно этот источник (без отката), прежний ключ трека и его строки ведут к новому.
    @Test func exactRouteRetargetsAliases() async throws {
        let s = try await setup()
        s.aliases.set("yandex:38633712", to: Candidate.kino.id)
        let states = await collect(await s.router.exact(Self.twin, replacing: s.trackID))
        #expect(states.last == .done(trackID: s.trackID))
        #expect(s.aliases.target(of: Candidate.kino.id) == Self.twin.id)
        #expect(s.aliases.target(of: "yandex:38633712") == Self.twin.id)
        #expect(s.router.failedProvider(of: Self.twin.id) == nil)
    }

    /// Выбранный источник упал — другие не пробуются (выбрал пользователь), причина — его.
    @Test func exactRouteNeverFallsBack() async throws {
        let s = try await setup(twinError: SourceAccessError.gone(.soundcloud))
        let states = await collect(await s.router.exact(Self.twin, replacing: s.trackID))
        #expect(states.last == .failed(.sourceUnavailable))
        #expect(s.router.failedProvider(of: Self.twin.id) == .soundcloud)
        #expect(try s.store.allTracks().map(\.provider) == [.youtube])
    }

    /// «Остановить» посреди замены — «Остановлено», трек как был.
    @Test func exactRouteCanBeStopped() async throws {
        let s = try await setup(twinDelay: 2)
        let before = try #require(try s.store.allTracks().first)
        let stream = await s.router.exact(Self.twin, replacing: s.trackID)
        try await Task.sleep(for: .milliseconds(200))
        await s.router.cancel(candidateID: Self.twin.id)
        #expect(await collect(stream).last == .cancelled)
        #expect(try s.store.allTracks() == [before])
    }

    /// Ожидающий, чья собственная загрузка уже записалась (опоздавший «стоп»): выбранный звук заменяет звук того
    /// трека — трек один, лайк и плейлист на месте, прежний ключ ведёт к новому источнику.
    @Test func exactForPendingThatSavedItselfReplacesItsAudio() async throws {
        let s = try await setup()
        let before = try #require(try s.store.allTracks().first)
        let states = await collect(await s.router.exact(Self.twin, replacing: nil, anchor: Candidate.kino.id))
        #expect(states.last == .done(trackID: s.trackID))
        let tracks = try s.store.allTracks()
        #expect(tracks.map(\.id) == [s.trackID])
        #expect(tracks.first?.provider == .soundcloud)
        #expect(!exists(s.store, before.fileRelativePath))
        #expect(try files(in: s.store.paths.musicDir).count == 1)
        #expect(try s.store.shelf().liked.map(\.id) == [s.trackID])
        #expect(s.aliases.target(of: Candidate.kino.id) == Self.twin.id)
    }

    /// Гонка: ожидающий записался сам, пока выбранный ещё качался, — проверка в транзакции записи, второго трека нет.
    @Test func pendingSavedDuringTheChosenDownloadStaysOneTrack() async throws {
        let s = try await setup(twinDelay: 1)
        let pending = Candidate(provider: .youtube, providerID: "pendingVid01", title: "Группа крови", artist: "Кино",
                                album: nil, durationSeconds: 10, thumbnailURL: nil)
        let chosen = await s.router.exact(Self.twin, replacing: nil, anchor: pending.id)
        guard case .done(let ownID) = await collect(await s.youtube.save(pending)).last else {
            Issue.record("ожидающий не записался сам")
            return
        }
        #expect(await collect(chosen).last == .done(trackID: ownID))
        let tracks = try s.store.allTracks()
        #expect(tracks.count == 2)                                       // трек библиотеки и бывший ожидающий
        #expect(tracks.first { $0.id == ownID }?.provider == .soundcloud)
        #expect(try s.store.trackID(provider: .youtube, providerID: pending.providerID) == nil)
        #expect(try files(in: s.store.paths.musicDir).count == 2)
    }

    /// Ожидающий (nil): обычное сохранение кандидата новым треком, прежний ключ строки ведёт к нему.
    @Test func exactWithoutTrackSavesAndAliasesTheAnchor() async throws {
        let s = try await setup()
        guard case .done(let saved) = await collect(await s.router.exact(Self.twin, replacing: nil,
                                                                         anchor: "yandex:555")).last else {
            Issue.record("кандидат не сохранился")
            return
        }
        #expect(saved != s.trackID)
        #expect(s.aliases.target(of: "yandex:555") == Self.twin.id)
    }
}
