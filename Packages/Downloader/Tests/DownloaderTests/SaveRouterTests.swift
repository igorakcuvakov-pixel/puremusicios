import Foundation
import Testing
import Core
import Library
import Packer
import Recognizer
import Sourcing
@testable import Downloader

/// MusicSource-заглушка любого источника: resolve отдаёт поток или бросает.
struct ProviderSource: MusicSource {
    let provider: Provider
    var stream: ResolvedStream? = nil
    var error: Error? = nil
    /// Resolve отвечает не раньше, чем через столько секунд (остановка посреди попытки).
    var delay: Double = 0
    func search(_ query: String) async throws -> [Candidate] { [] }
    func resolve(providerID: String) async throws -> ResolvedStream {
        if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
        if let error { throw error }
        return stream!
    }
}

func collectRouted(_ stream: AsyncStream<RoutedState>) async -> [RoutedState] {
    var states: [RoutedState] = []
    for await state in stream { states.append(state) }
    return states
}

struct SaveRouterTests {
    /// Строка YouTube «Звезда по имени Солнце» (10 с) и тот же трек FLAC на Archive.
    static let display = Candidate.kino
    static let twin = Candidate(provider: .archive, providerID: "kino-1988/01 Zvezda.flac", title: "Zvezda po imeni Solntse",
                                artist: "Кино", album: nil, durationSeconds: 10,
                                thumbnailURL: URL(string: "https://archive.org/services/img/kino-1988"))
    static let flacOffer = SourceOffer(candidate: twin, saveQuality: SourceQuality(codec: .flac, kbps: 900, lossless: true),
                                       streamQuality: SourceQuality(codec: .mp3, kbps: 185))
    static let flacStream = ResolvedStream(url: URL(string: "https://archive.org/download/kino-1988/01%20Zvezda.flac")!,
                                           source: SourceInfo(codec: .flac, container: .flac, kbps: 0, lossless: true,
                                                              sampleRate: 0),
                                           formatID: "flac", contentLength: nil, durationSeconds: nil,
                                           fileExtension: "flac")

    struct Setup {
        let router: SaveRouter
        let store: LibraryStore
        let aliases: SourceAliases
    }

    /// Библиотека и две очереди над ней: Archive отдаёт flac-10s.flac, YouTube — opus251-10s.webm.
    /// offers — строка в книге поиска (nil — строка не из поиска); archiveDelay — resolve Archive отвечает не сразу.
    func setup(display: Candidate = SaveRouterTests.display, offers: [SourceOffer]?, archiveError: Error? = nil,
               archiveDelay: Double = 0, youtubeError: Error? = nil,
               prefs: SourcePreferences = SourcePreferences()) throws -> Setup {
        let root = FileManager.default.temporaryDirectory.appending(path: "router-\(UUID().uuidString)", directoryHint: .isDirectory)
        let store = try LibraryStore(paths: StoragePaths(root: root))
        let covers = CoverStore(paths: store.paths)
        let flac = try Data(contentsOf: PackerFixture.url("flac-10s.flac"))
        let opus = try Data(contentsOf: PackerFixture.url("opus251-10s.webm"))
        let archive = DownloadQueue(source: ProviderSource(provider: .archive, stream: Self.flacStream, error: archiveError,
                                                           delay: archiveDelay),
                                    store: store, covers: covers, fetcher: StreamFetcher(transport: rangeServer(flac)),
                                    imageTransport: imageServer(redPNG()))
        let youtube = DownloadQueue(source: ProviderSource(provider: .youtube, stream: .test(length: Int64(opus.count)),
                                                           error: youtubeError),
                                    store: store, covers: covers, fetcher: StreamFetcher(transport: rangeServer(opus)),
                                    imageTransport: imageServer(redPNG()))
        let book = OfferBook()
        if let offers { book.record([MergedTrack(display: display, offers: offers)]) }
        let aliases = SourceAliases(file: root.appending(path: "source-aliases.json"))
        let picker = SourcePicker(sources: [], preferences: SourcePreferencesBox(prefs), book: book)
        return Setup(router: SaveRouter(queues: [.archive: archive, .youtube: youtube], picker: picker, aliases: aliases,
                                        store: store),
                     store: store, aliases: aliases)
    }

    @Test func losslessFromArchiveWinsAndRowRemembersIt() async throws {
        let s = try setup(offers: [Self.flacOffer, YouTubeOffers.offer(Self.display)])
        let states = await collectRouted(await s.router.save(Self.display))
        #expect(states.first == RoutedState(state: .resolving, provider: .youtube))
        #expect(states.contains(RoutedState(state: .packing, provider: .archive)))
        guard case .done(let trackID) = states.last?.state else {
            Issue.record("ожидали .done, получили \(String(describing: states.last))")
            return
        }
        #expect(states.last?.provider == .archive)
        let t = try #require(try s.store.allTracks().first)
        #expect(t.id == trackID)
        #expect(t.provider == .archive)
        #expect(t.providerID == Self.twin.providerID)
        #expect(t.title == "Звезда по имени Солнце")          // как в строке, а не транслит Archive
        #expect(t.codec == .opus)
        #expect(t.kbps == 128)                                 // FLAC → Opus на ступени «прозрачно»
        #expect(abs(t.durationMs - 10_000) <= 50)
        #expect(t.coverSHA256 != nil)
        #expect(s.aliases.target(of: Self.display.id) == Self.twin.id)
        // Второй раз — сразу «готово», по ключу строки.
        #expect(await collectRouted(await s.router.save(Self.display)) == [RoutedState(state: .done(trackID: trackID), provider: .archive)])
    }

    @Test func archiveFailureFallsBackToYouTube() async throws {
        let s = try setup(offers: [Self.flacOffer, YouTubeOffers.offer(Self.display)], archiveError: SourceAccessError.gone(.archive))
        let states = await collectRouted(await s.router.save(Self.display))
        guard case .done = states.last?.state else {
            Issue.record("ожидали .done, получили \(String(describing: states.last))")
            return
        }
        #expect(states.last?.provider == .youtube)
        #expect(try s.store.allTracks().map(\.provider) == [.youtube])
        #expect(s.aliases.target(of: Self.display.id) == nil)
    }

    @Test func allFailedSaysTheLastReasonWithItsSource() async throws {
        let s = try setup(offers: [Self.flacOffer, YouTubeOffers.offer(Self.display)], archiveError: SourceAccessError.gone(.archive),
                          youtubeError: SourceError.youtubeExtraction("signature"))
        let states = await collectRouted(await s.router.save(Self.display))
        #expect(states.last == RoutedState(state: .failed(.youtubeExtraction), provider: .youtube))
        #expect(try s.store.allTracks().isEmpty)
        #expect(s.router.failedProvider(of: Self.display.id) == .youtube)   // доска назовёт YouTube
    }

    @Test func listenOnlyRowSaysSoHonestly() async throws {
        let jam = Candidate(provider: .jamendo, providerID: "1532771", title: "Song", artist: "X", album: nil,
                            durationSeconds: 10, thumbnailURL: nil)
        // Строка Jamendo бывает в поиске только с ключом: без него причина была бы «нужен ключ», а не запрет автора.
        let s = try setup(display: jam, offers: [SourceOffer(candidate: jam, saveQuality: nil,
                                                             streamQuality: SourceQuality(codec: .mp3, kbps: 0))],
                          prefs: SourcePreferences(jamendoClientID: "k"))
        #expect(await collectRouted(await s.router.save(jam)) == [RoutedState(state: .resolving, provider: .jamendo),
                                                                  RoutedState(state: .failed(.downloadNotAllowed), provider: .jamendo)])
        // Доске сохранений — те же состояния без источника; чей сбой — отдельно.
        #expect(await collect(await s.router.states(jam)) == [.resolving, .failed(.downloadNotAllowed)])
        #expect(s.router.failedProvider(of: jam.id) == .jamendo)
    }

    @Test func switchedOffSourceIsNamed() async throws {
        let s = try setup(offers: nil, prefs: SourcePreferences(disabled: [.youtube]))
        let states = await collectRouted(await s.router.save(Self.display))
        #expect(states.last == RoutedState(state: .failed(.sourcesDisabled), provider: .youtube))
        #expect(DownloadFailure.sourcesDisabled.messageRU(provider: .youtube) == "YouTube Music выключен — включи его в Настройках")
    }

    @Test func orphanAliasIsForgotten() async throws {
        let s = try setup(offers: [Self.flacOffer, YouTubeOffers.offer(Self.display)])
        let states = await collectRouted(await s.router.save(Self.display))
        guard case .done(let trackID) = states.last?.state else {
            Issue.record("ожидали .done")
            return
        }
        try s.store.deleteTrack(id: trackID)
        #expect(await s.router.existing(Self.display).map(\.trackID) == nil)
        #expect(s.aliases.target(of: Self.display.id) == nil)
    }

    /// «Остановить» посреди попытки Archive: «Остановлено», YouTube не пробуется, в библиотеке пусто.
    @Test func stopDoesNotFallBackToTheNextSource() async throws {
        let s = try setup(offers: [Self.flacOffer, YouTubeOffers.offer(Self.display)], archiveDelay: 10)
        var states: [RoutedState] = []
        for await state in await s.router.save(Self.display) {
            states.append(state)
            if state == RoutedState(state: .resolving, provider: .archive) {
                await s.router.cancel(candidateID: Self.display.id)
            }
        }
        #expect(states.last == RoutedState(state: .cancelled, provider: .archive))
        #expect(states.filter { $0.provider == .youtube } == [RoutedState(state: .resolving, provider: .youtube)])
        #expect(try s.store.allTracks().isEmpty)
        #expect(s.router.failedProvider(of: Self.display.id) == nil)   // остановка — не сбой
    }

    /// «Остановить» альбом: строка группы останавливается так же, без отката.
    @Test func stopGroupStopsItsRows() async throws {
        let s = try setup(offers: [Self.flacOffer, YouTubeOffers.offer(Self.display)], archiveDelay: 10)
        var states: [RoutedState] = []
        for await state in await s.router.save(Self.display, group: "album") {
            states.append(state)
            if state == RoutedState(state: .resolving, provider: .archive) {
                await s.router.cancel(group: "album")
            }
        }
        #expect(states.last == RoutedState(state: .cancelled, provider: .archive))
        #expect(try s.store.allTracks().isEmpty)
    }
}
