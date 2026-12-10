import Foundation
import Testing
import Core
import Library
import Packer
import Recognizer
import Sourcing
@testable import Downloader

/// Источник для выбора при сохранении: отвечает на `lookup` заданным и записывает, кого искали. Звук идёт через
/// очередь (`ProviderSource`), поэтому resolve и поток здесь не нужны.
struct LookupSource: OfferSource {
    let provider: Provider
    var lookupOffers: [SourceOffer] = []
    let lookups = Recorder<String>()

    func searchOffers(_ query: String) async throws -> [SourceOffer] { [] }
    func lookup(_ candidate: Candidate) async throws -> [SourceOffer] {
        lookups.append(candidate.id)
        return lookupOffers
    }
    func resolve(providerID: String) async throws -> ResolvedStream { throw SourceAccessError.gone(provider) }
    func playableStream(providerID: String) async throws -> PlayableStream { throw SourceAccessError.gone(provider) }
}

/// Сохранение с Яндекса (план 29): MP3 сразу в Opus/CAF той же цепочкой, Яндекс первым, откат в обе стороны,
/// отрывок не сохраняется. Сеть подделана: MP3 — фикстура Packer `mp3-128-10s.mp3`, объявленная как MP3 320
/// (так её перекодирует любая ступень, как настоящий MP3 320 Яндекса).
@Suite(.cleansTemp)
struct YandexSaveTests {
    /// Строка YouTube из «Поиска» и тот же трек у Яндекса (подтверждён длительностью).
    static let row = Candidate.kino
    static let twin = Candidate(provider: .yandex, providerID: "38633712", title: "Звезда по имени Солнце",
                                artist: "КИНО", album: "Звезда по имени Солнце", durationSeconds: 10,
                                thumbnailURL: URL(string: "https://avatars.yandex.net/get-music-content/1/a/400x400"),
                                artists: [ArtistCredit(name: "КИНО")])
    static let twinOffer = SourceOffer(candidate: twin, saveQuality: .yandexExpected, streamQuality: .yandexExpected)
    /// Строка импорта Яндекса: свой точный id, метаданные каталога.
    static let imported = twin
    /// Тот же трек в YouTube Music — запасной для строки импорта.
    static let youtubeTwin = Candidate(provider: .youtube, providerID: "xK3pQ9mZ2aB", title: "Звезда по имени Солнце",
                                       artist: "Кино", album: nil, durationSeconds: 10,
                                       thumbnailURL: URL(string: "https://lh3.googleusercontent.com/abc=w544"))

    static func yandexStream(catalogSeconds: Double = 10, substitutedID: String? = nil) -> ResolvedStream {
        var stream = ResolvedStream(url: URL(string: "https://api.music.yandex.net/get-mp3/3b4cee5f/1a24d19ae92/U2FsdGVk/abc")!,
                       source: SourceInfo(codec: .mp3, container: .mp3, kbps: 320, lossless: false, sampleRate: 0),
                       formatID: "mp3-320", contentLength: nil, durationSeconds: catalogSeconds, fileExtension: "mp3")
        stream.substitutedProviderID = substitutedID
        return stream
    }

    struct Setup {
        let router: SaveRouter
        let store: LibraryStore
        let aliases: SourceAliases
        let youtubeLookups: LookupSource
        let yandexLookups: LookupSource
        let yandexRequests: Recorder<URLRequest>
        let youtubeRequests: Recorder<URL>
    }

    /// Библиотека, очередь Яндекса (по одной) и очередь YouTube над ней. offers — строка в книге поиска (nil — строка
    /// не из поиска); lookups — что найдут источники при выборе и после сбоя.
    func setup(display: Candidate, offers: [SourceOffer]?, yandexError: Error? = nil, youtubeError: Error? = nil,
               catalogSeconds: Double = 10, youtubeLookup: [SourceOffer] = [], yandexLookup: [SourceOffer] = [],
               prefs: SourcePreferences = SourcePreferences(yandex: .ready), youtubeBlocked: Bool = false,
               mappedYandexID: String? = nil, substitutedID: String? = nil) throws -> Setup {
        let root = TempFiles.url("yandex-save")
        let store = try LibraryStore(paths: StoragePaths(root: root))
        let covers = CoverStore(paths: store.paths)
        let mp3 = try Data(contentsOf: PackerFixture.url("mp3-128-10s.mp3"))
        let opus = try Data(contentsOf: PackerFixture.url("opus251-10s.webm"))
        let yandexRequests = Recorder<URLRequest>()
        let yandexFile: StreamFetcher.Transport = { request in
            yandexRequests.append(request)
            return (mp3, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let yandex = DownloadQueue(source: ProviderSource(provider: .yandex,
                                                          stream: Self.yandexStream(catalogSeconds: catalogSeconds, substitutedID: substitutedID),
                                                          error: yandexError),
                                   store: store, covers: covers, fetcher: StreamFetcher(transport: yandexFile),
                                   imageTransport: imageServer(redPNG()), step: .transparent, maxConcurrent: 1)
        let youtubeRequests = Recorder<URL>()
        let youtube = DownloadQueue(source: ProviderSource(provider: .youtube, stream: .test(length: Int64(opus.count)),
                                                           error: youtubeError),
                                    store: store, covers: covers,
                                    fetcher: StreamFetcher(transport: rangeServer(opus, log: youtubeRequests)),
                                    imageTransport: imageServer(redPNG()), step: .transparent)
        if let mappedYandexID {
            // Импорт плана 09 сопоставил трек Яндекса со строкой YouTube.
            let track = YandexTrack(id: mappedYandexID, albumID: "al1", title: "Звезда по имени Солнце", version: nil,
                                    artists: ["КИНО"], albumTitle: "Звезда по имени Солнце", year: 1989,
                                    durationMs: 10_000, coverURL: nil)
            try store.recordYandex(YandexLibrary(account: YandexAccount(uid: "1", login: "t"), tracks: [track],
                                                 liked: [], playlists: [], marks: [], skippedPlaylists: []))
            let row = StoredCandidate(provider: display.provider, providerID: display.providerID, title: display.title,
                                      artist: display.artist, album: display.album, durationSeconds: 10, thumbnailURL: nil)
            try store.setYandexMatch(id: mappedYandexID, state: .auto, candidates: [row], chosen: row)
        }
        let book = OfferBook()
        if let offers { book.record([MergedTrack(display: display, offers: offers)]) }
        let aliases = SourceAliases(file: root.appending(path: "source-aliases.json"))
        let youtubeLookups = LookupSource(provider: .youtube, lookupOffers: youtubeLookup)
        let yandexLookups = LookupSource(provider: .yandex, lookupOffers: yandexLookup)
        let picker = SourcePicker(sources: [youtubeLookups, yandexLookups], preferences: SourcePreferencesBox(prefs),
                                  book: book, lookupDeadline: 1)
        return Setup(router: SaveRouter(queues: [.yandex: yandex, .youtube: youtube], picker: picker, aliases: aliases,
                                        store: store, youtubeBlocked: { youtubeBlocked }),
                     store: store, aliases: aliases, youtubeLookups: youtubeLookups, yandexLookups: yandexLookups,
                     yandexRequests: yandexRequests, youtubeRequests: youtubeRequests)
    }

    func savedTrackID(_ states: [RoutedState]) -> String? {
        if case .done(let trackID)? = states.last?.state { return trackID }
        Issue.record("ожидали .done, получили \(String(describing: states.last))")
        return nil
    }

    // MARK: - Яндекс первым

    @Test func yandexSavesFirstAndPacksMP3IntoOpusCAF() async throws {
        let s = try setup(display: Self.row, offers: [YouTubeOffers.offer(Self.row), Self.twinOffer])
        let states = await collectRouted(await s.router.save(Self.row))
        let trackID = try #require(savedTrackID(states))
        #expect(states.last?.provider == .yandex)
        #expect(states.contains(RoutedState(state: .packing, provider: .yandex)))
        #expect(!states.contains { $0.provider == .youtube && $0.state != .resolving })   // YouTube не пробовали
        #expect(s.youtubeRequests.all.isEmpty)

        let details = try #require(try s.store.trackDetails(id: trackID))
        #expect(details.provider == .yandex)
        #expect(details.providerID == "38633712")
        #expect(details.source == SourceInfo(codec: .mp3, container: .mp3, kbps: 320, lossless: false, sampleRate: 0))
        #expect(details.codec == .opus)                                 // «сразу в наш формат»
        #expect(details.kbps == 128)                                    // ступень «прозрачно»
        #expect(details.mode == .encode)
        #expect(details.fileRelativePath.hasSuffix(".caf"))
        #expect(abs(details.durationMs - 10_000) <= 100)
        #expect(details.title == "Звезда по имени Солнце")              // как в строке, которую видел пользователь
        // MP3 не остался: в Staging пусто, в Music — только CAF.
        #expect(try files(in: s.store.paths.stagingDir).isEmpty)
        #expect(try files(in: s.store.paths.musicDir).allSatisfy { $0.hasSuffix(".caf") })
        #expect(s.aliases.target(of: Self.row.id) == Self.twin.id)
        // Файл Яндекса — без токена и без cookie: ссылку авторизует подпись.
        let request = try #require(s.yandexRequests.all.first)
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request.httpShouldHandleCookies == false)
    }

    /// Строка импорта: точный id Яндекса — сохраняется сразу с Яндекса, YouTube даже не спрашивают.
    @Test func importedYandexRowNeedsNoLookupWhenYandexWorks() async throws {
        let s = try setup(display: Self.imported, offers: nil, youtubeLookup: [YouTubeOffers.offer(Self.youtubeTwin)])
        let states = await collectRouted(await s.router.save(Self.imported))
        let trackID = try #require(savedTrackID(states))
        #expect(states.last?.provider == .yandex)
        #expect(s.youtubeLookups.lookups.all.isEmpty)
        let track = try #require(try s.store.allTracks().first { $0.id == trackID })
        #expect(track.provider == .yandex)
        #expect(track.artistName == "КИНО")
        #expect(track.artists == [ArtistCredit(name: "КИНО")])
        #expect(s.aliases.target(of: Self.imported.id) == nil)
    }

    // MARK: - Откат в обе стороны

    @Test func noPlusFallsThroughToYouTube() async throws {
        let s = try setup(display: Self.row, offers: [YouTubeOffers.offer(Self.row), Self.twinOffer],
                          yandexError: SourceAccessError.subscriptionRequired(.yandex))
        let states = await collectRouted(await s.router.save(Self.row))
        _ = try #require(savedTrackID(states))
        #expect(states.last?.provider == .youtube)
        #expect(try s.store.allTracks().map(\.provider) == [.youtube])
        #expect(s.aliases.target(of: Self.row.id) == nil)
        #expect(s.yandexRequests.all.isEmpty)                           // за отрывком не ходили
    }

    /// Поручение координатора: YouTube под проверкой на робота (LOGIN_REQUIRED), у строки поиска предложения Яндекса
    /// нет — после сбоя тот же трек ищется у Яндекса и сохраняется оттуда.
    @Test func youTubeBotCheckFallsThroughToYandex() async throws {
        let s = try setup(display: Self.row, offers: [YouTubeOffers.offer(Self.row)],
                          youtubeError: SourceError.youtubeExtraction("LOGIN_REQUIRED"),
                          yandexLookup: [Self.twinOffer])
        let states = await collectRouted(await s.router.save(Self.row))
        let trackID = try #require(savedTrackID(states))
        #expect(states.last?.provider == .yandex)
        #expect(s.yandexLookups.lookups.all == [Self.row.id])
        #expect(s.youtubeLookups.lookups.all.isEmpty)                   // YouTube уже пробовали — его не ищут
        let track = try #require(try s.store.allTracks().first { $0.id == trackID })
        #expect(track.provider == .yandex)
        #expect(track.title == Self.row.title)
        #expect(s.aliases.target(of: Self.row.id) == Self.twin.id)
        #expect(s.router.failedProvider(of: Self.row.id) == nil)
    }

    /// Стена сети YouTube (бот-проверка/429, `SourceError.youtubeBlocked`) — тот же откат на Яндекс.
    @Test func youTubeNetworkWallFallsThroughToYandex() async throws {
        let s = try setup(display: Self.row, offers: [YouTubeOffers.offer(Self.row)],
                          youtubeError: SourceError.youtubeBlocked, yandexLookup: [Self.twinOffer])
        let states = await collectRouted(await s.router.save(Self.row))
        let trackID = try #require(savedTrackID(states))
        #expect(states.last?.provider == .yandex)
        let track = try #require(try s.store.allTracks().first { $0.id == trackID })
        #expect(track.provider == .yandex)
        #expect(s.aliases.target(of: Self.row.id) == Self.twin.id)
    }

    /// Стена сети YouTube, а запасной Яндекс тоже упал — итог всё равно «YouTube не пускает»: фоновая задача
    /// отложится до конца паузы (`DownloadJobs`), а не сгорит на причине Яндекса.
    @Test func networkWallOutranksTheFallbackFailure() async throws {
        let s = try setup(display: Self.row, offers: [YouTubeOffers.offer(Self.row)],
                          yandexError: SourceAccessError.noUsableAudio(.yandex),
                          youtubeError: SourceError.youtubeBlocked, yandexLookup: [Self.twinOffer])
        let states = await collectRouted(await s.router.save(Self.row))
        #expect(states.last == RoutedState(state: .failed(.youtubeBlocked), provider: .youtube))
        #expect(s.router.failedProvider(of: Self.row.id) == .youtube)
        #expect(try s.store.allTracks().isEmpty)
    }

    /// Строка импорта, а Яндекс отказал (вход истёк) — тот же трек в YouTube, метаданные — Яндекса.
    @Test func importedYandexRowFallsBackToConfirmedYouTube() async throws {
        let s = try setup(display: Self.imported, offers: nil, yandexError: SourceAccessError.signInRequired(.yandex),
                          youtubeLookup: [YouTubeOffers.offer(Self.youtubeTwin)])
        let states = await collectRouted(await s.router.save(Self.imported))
        let trackID = try #require(savedTrackID(states))
        #expect(states.last?.provider == .youtube)
        #expect(s.youtubeLookups.lookups.all == [Self.imported.id])
        let track = try #require(try s.store.allTracks().first { $0.id == trackID })
        #expect(track.provider == .youtube)
        #expect(track.artistName == "КИНО")                             // как в строке импорта
        #expect(s.aliases.target(of: Self.imported.id) == Self.youtubeTwin.id)
    }

    /// Оба упали: причина — последнего, с его именем; в библиотеке пусто.
    @Test func bothFailedSaysTheLastReason() async throws {
        let s = try setup(display: Self.imported, offers: nil, yandexError: SourceAccessError.subscriptionRequired(.yandex),
                          youtubeError: SourceError.youtubeExtraction("LOGIN_REQUIRED"),
                          youtubeLookup: [YouTubeOffers.offer(Self.youtubeTwin)])
        let states = await collectRouted(await s.router.save(Self.imported))
        #expect(states.last == RoutedState(state: .failed(.youtubeExtraction), provider: .youtube))
        #expect(try s.store.allTracks().isEmpty)
    }

    // MARK: - Пауза сети YouTube: фоновая задача идёт в Яндекс (yfall)

    /// Известный id Яндекса (сопоставление импорта): YouTube не трогаем, ни поиска, ни запросов к нему; трек — Яндекса,
    /// строка обновляется на месте (тот же ключ, псевдоним на сохранённый трек).
    @Test func blockedJobWithMappedYandexIDSavesViaYandex() async throws {
        let s = try setup(display: Self.row, offers: nil, youtubeBlocked: true, mappedYandexID: "38633712")
        let states = await collectRouted(await s.router.save(Self.row, group: SaveRouter.backgroundGroup))
        let trackID = try #require(savedTrackID(states))
        #expect(states.last?.provider == .yandex)
        #expect(!states.contains { $0.provider == .youtube && $0.state != .resolving })
        #expect(s.youtubeRequests.all.isEmpty)
        #expect(s.yandexLookups.lookups.all.isEmpty && s.youtubeLookups.lookups.all.isEmpty)   // без поиска
        let details = try #require(try s.store.trackDetails(id: trackID))
        #expect(details.provider == .yandex)                            // провенанс — Яндекс
        #expect(details.providerID == "38633712")
        #expect(details.title == Self.row.title)                        // как в строке
        #expect(abs(details.durationMs - 10_000) <= 100)
        #expect(s.aliases.target(of: Self.row.id) == "yandex:38633712") // строка YouTube на месте → тот же трек
    }

    /// Сопоставления нет, но при входе есть уверенное совпадение (длительность) — сохраняем с Яндекса.
    @Test func blockedJobWithConfidentMatchSavesViaYandex() async throws {
        let s = try setup(display: Self.row, offers: nil, yandexLookup: [Self.twinOffer], youtubeBlocked: true)
        let states = await collectRouted(await s.router.save(Self.row, group: SaveRouter.backgroundGroup))
        let trackID = try #require(savedTrackID(states))
        #expect(states.last?.provider == .yandex)
        #expect(s.youtubeRequests.all.isEmpty)
        #expect(s.youtubeLookups.lookups.all.isEmpty)
        let track = try #require(try s.store.allTracks().first { $0.id == trackID })
        #expect(track.provider == .yandex)
        #expect(s.aliases.target(of: Self.row.id) == Self.twin.id)
    }

    /// Без альтернативы (нет сопоставления и нет уверенного совпадения) — как раньше: стена, отсрочка, YouTube не тронут.
    @Test func blockedJobWithoutAlternativeStaysDeferred() async throws {
        let s = try setup(display: Self.row, offers: nil, youtubeBlocked: true)
        let states = await collectRouted(await s.router.save(Self.row, group: SaveRouter.backgroundGroup))
        #expect(states.last == RoutedState(state: .failed(.youtubeBlocked), provider: .youtube))
        #expect(s.youtubeRequests.all.isEmpty)
        #expect(try s.store.allTracks().isEmpty)
        #expect(s.aliases.target(of: Self.row.id) == nil)
    }

    /// Не вошёл в Яндекс — альтернативы нет, даже если сопоставление есть: отсрочка, Яндекс не спрашиваем.
    @Test func blockedJobWhileSignedOutOfYandexStaysDeferred() async throws {
        let s = try setup(display: Self.row, offers: nil, prefs: SourcePreferences(yandex: .signedOut),
                          youtubeBlocked: true, mappedYandexID: "38633712")
        let states = await collectRouted(await s.router.save(Self.row, group: SaveRouter.backgroundGroup))
        #expect(states.last == RoutedState(state: .failed(.youtubeBlocked), provider: .youtube))
        #expect(s.yandexRequests.all.isEmpty)
    }

    /// Яндекс отдал только отрывок (длительность не сошлась) — не сохраняется, задача откладывается как при стене.
    @Test func blockedJobNeverSavesAPreview() async throws {
        let s = try setup(display: Self.row, offers: nil, catalogSeconds: 235.1, youtubeBlocked: true,
                          mappedYandexID: "38633712")
        let states = await collectRouted(await s.router.save(Self.row, group: SaveRouter.backgroundGroup))
        #expect(states.last == RoutedState(state: .failed(.youtubeBlocked), provider: .youtube))
        #expect(try s.store.allTracks().isEmpty)
        #expect(try files(in: s.store.paths.musicDir).isEmpty)
    }

    /// Пауза касается только фоновых задач: тап пользователя по-прежнему пробует YouTube.
    @Test func userSaveStillTriesYouTubeDuringTheWall() async throws {
        let s = try setup(display: Self.row, offers: [YouTubeOffers.offer(Self.row)], youtubeBlocked: true)
        let states = await collectRouted(await s.router.save(Self.row))
        _ = try #require(savedTrackID(states))
        #expect(states.last?.provider == .youtube)
    }

    /// YouTube упал настоящим сбоем (не стена), поиск пуст, но id Яндекса известен — берём его без поиска.
    @Test func extractionFailureUsesMappedYandexID() async throws {
        let s = try setup(display: Self.row, offers: [YouTubeOffers.offer(Self.row)],
                          youtubeError: SourceError.youtubeExtraction("x"), mappedYandexID: "38633712")
        let states = await collectRouted(await s.router.save(Self.row))
        _ = try #require(savedTrackID(states))
        #expect(states.last?.provider == .yandex)
        #expect(s.yandexLookups.lookups.all.isEmpty)
        #expect(s.aliases.target(of: Self.row.id) == "yandex:38633712")
    }

    // MARK: - Нет прав у Яндекса: другой выпуск (yfall)

    /// Источник отдал другой выпуск записи (`substitutedProviderID`): паспорт — id выпуска, ключи строки и
    /// предложения — псевдонимы на него, повторное сохранение не качает заново.
    @Test func substitutedReleaseIsSavedAndRecordedInProvenance() async throws {
        let s = try setup(display: Self.imported, offers: nil, substitutedID: "50000001")
        let states = await collectRouted(await s.router.save(Self.imported))
        let trackID = try #require(savedTrackID(states))
        let details = try #require(try s.store.trackDetails(id: trackID))
        #expect(details.provider == .yandex)
        #expect(details.providerID == "50000001")                       // в паспорте — заменивший выпуск
        #expect(s.aliases.target(of: Self.imported.id) == "yandex:50000001")
        let again = await collectRouted(await s.router.save(Self.imported))
        #expect(again.last?.state == .done(trackID: trackID))
        #expect(s.yandexRequests.all.count == 1)                        // второй раз файл не качали
    }

    /// Замены нет (источник сказал `gone`) — откат на YouTube, как раньше.
    @Test func noAlternativeReleaseFallsThroughToYouTube() async throws {
        let s = try setup(display: Self.imported, offers: nil, yandexError: SourceAccessError.gone(.yandex),
                          youtubeLookup: [YouTubeOffers.offer(Self.youtubeTwin)])
        let states = await collectRouted(await s.router.save(Self.imported))
        _ = try #require(savedTrackID(states))
        #expect(states.last?.provider == .youtube)
        #expect(s.yandexRequests.all.isEmpty)
    }

    // MARK: - Отрывок не сохраняется

    /// Файл короче каталога (30-секундный отрывок вместо трека): сбой, а не сохранение; файла не осталось.
    @Test func previewLengthIsRejectedNotSaved() async throws {
        let s = try setup(display: Self.imported, offers: nil, catalogSeconds: 235.1)
        let states = await collectRouted(await s.router.save(Self.imported))
        #expect(states.last == RoutedState(state: .failed(.corruptSource), provider: .yandex))
        #expect(try s.store.allTracks().isEmpty)
        #expect(try files(in: s.store.paths.musicDir).isEmpty)
        #expect(try files(in: s.store.paths.stagingDir).isEmpty)
        #expect(s.router.failedProvider(of: Self.imported.id) == .yandex)
        #expect(DownloadFailure.corruptSource.messageRU(provider: .yandex)
                == "Яндекс отдал не весь трек — длительность не совпала с каталогом")
    }

    /// Без Плюса (только отрывки) и без другого источника — честная причина, в библиотеке ничего.
    @Test func noPlusAloneSaysSo() async throws {
        let s = try setup(display: Self.imported, offers: nil, yandexError: SourceAccessError.subscriptionRequired(.yandex))
        let states = await collectRouted(await s.router.save(Self.imported))
        #expect(states.last == RoutedState(state: .failed(.subscriptionRequired), provider: .yandex))
        #expect(DownloadFailure.subscriptionRequired.messageRU(provider: .yandex)
                == "Нужна подписка Плюс — без неё Яндекс отдаёт только 30-секундный отрывок")
        #expect(try s.store.allTracks().isEmpty)
    }

    // MARK: - Бережно к аккаунту

    @Test func yandexQueueRunsOneAtATime() async throws {
        let root = TempFiles.url("yandex-one")
        let store = try LibraryStore(paths: StoragePaths(root: root))
        let mp3 = try Data(contentsOf: PackerFixture.url("mp3-128-10s.mp3"))
        let queue = DownloadQueue(source: ProviderSource(provider: .yandex, stream: Self.yandexStream(), delay: 0.2),
                                  store: store, covers: CoverStore(paths: store.paths),
                                  fetcher: StreamFetcher(transport: rangeServer(mp3)),
                                  imageTransport: imageServer(redPNG()), step: .economy, maxConcurrent: 1)
        var second = Self.twin
        second.providerID = "38633713"
        let a = await queue.save(Self.twin)
        let b = await queue.save(second)
        let statesB = await collect(b)
        let statesA = await collect(a)
        #expect(statesB.first == .queued)                               // второй ждёт, пока идёт первый
        guard case .done? = statesA.last, case .done? = statesB.last else {
            Issue.record("ожидали два .done: \(String(describing: statesA.last)), \(String(describing: statesB.last))")
            return
        }
    }

    // MARK: - Тексты и обложка

    @Test func reasonsAreHonestAndRussian() {
        #expect(DownloadFailure(access: .subscriptionRequired(.yandex)) == .subscriptionRequired)
        #expect(DownloadFailure(access: .signInRequired(.yandex)) == .signInRequired)
        #expect(DownloadFailure(SourceAccessError.signInRequired(.yandex), provider: .yandex) == .signInRequired)
        #expect(DownloadFailure.signInRequired.messageRU(provider: .yandex) == "Войди в Яндекс в Настройках")
        #expect(DownloadFailure.sourceUnavailable.messageRU(provider: .yandex) == "Яндекс не отдал трек — попробуй позже")
        #expect(DownloadFailure.network.messageRU(provider: .yandex) == "Яндекс Музыка не отвечает — проверь сеть")
        #expect(DownloadFailure.signInRequired.rawValue == "sign_in_required")
        #expect(DownloadFailure.subscriptionRequired.rawValue == "subscription_required")
        #expect(CoverSource.forThumbnail(URL(string: "https://avatars.yandex.net/get-music-content/1/a/400x400")!) == .yandex)
        #expect(CoverSource.forThumbnail(URL(string: "https://music-avatars.music.yandex.net/x/400x400")!) == .yandex)
        #expect(CoverSource.forThumbnail(URL(string: "https://lh3.googleusercontent.com/abc")!) == .youtubeFrame)
    }
}
