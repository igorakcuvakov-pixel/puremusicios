import Foundation
import Synchronization
import Testing
import Core
import Downloader
import Library
import Sourcing
@testable import Presentation

/// Токен в памяти вместо Keychain.
final class MemoryVault: YandexTokenVault {
    private let value: Mutex<String?>

    init(_ token: String?) { value = Mutex(token) }

    func token() throws -> String? { value.withLock { $0 } }
    func save(_ token: String) throws { value.withLock { $0 = token } }
    func remove() throws { value.withLock { $0 = nil } }
}

/// Яндекс и «Песни» YouTube Music: библиотека и строки по запросу задаёт тест; журнал запросов поиска.
final class FakeYandex: Sendable {
    struct State {
        var library: YandexLibrary
        var songs: [String: [Candidate]]
        var failing: Set<String> = []
        var queries: [String] = []
        var tokenRejected = false
    }

    private let state: Mutex<State>

    init(library: YandexLibrary, songs: [String: [Candidate]]) {
        state = Mutex(State(library: library, songs: songs))
    }

    var queries: [String] { state.withLock { $0.queries } }

    func set(library: YandexLibrary? = nil, song query: String, rows: [Candidate]) {
        state.withLock {
            if let library { $0.library = library }
            $0.songs[query] = rows
        }
    }

    func fail(_ query: String) { state.withLock { _ = $0.failing.insert(query) } }
    func heal() { state.withLock { $0.failing = [] } }
    func rejectToken(_ rejected: Bool = true) { state.withLock { $0.tokenRejected = rejected } }

    var services: YandexServices {
        YandexServices(
            account: { [self] _ in
                let (rejected, account) = state.withLock { ($0.tokenRejected, $0.library.account) }
                if rejected { throw YandexError.unauthorized }
                return account
            },
            library: { [self] _, progress in
                let (rejected, library) = state.withLock { ($0.tokenRejected, $0.library) }
                if rejected { throw YandexError.unauthorized }
                progress("Забираю «Мне нравится»")
                return library
            },
            search: { [self] query in
                let (rows, fails) = state.withLock { s -> ([Candidate], Bool) in
                    s.queries.append(query)
                    return (s.songs[query] ?? [], s.failing.contains(query))
                }
                if fails { throw URLError(.notConnectedToInternet) }
                return rows
            })
    }
}

/// Импорт из Яндекса поверх настоящей библиотеки, доски и очереди (план 09, решения 1–5).
@MainActor
@Suite(.serialized, .cleansTemp)
struct YandexImportTests {
    static let t0 = Date(timeIntervalSince1970: 1_796_493_700)

    static func track(_ id: String, _ title: String, seconds: Int) -> YandexTrack {
        YandexTrack(id: id, albumID: "al-\(id)", title: title, version: nil, artists: ["Кино"], albumTitle: "Альбом \(id)",
                    year: nil, durationMs: seconds * 1_000,
                    coverURL: URL(string: "https://avatars.yandex.net/get-music-content/\(id)/400x400"))
    }

    /// Лайки: A (авто), B (проверь), C (не найдено); плейлист «Дорога»: D (авто), A.
    static let library = YandexLibrary(
        account: YandexAccount(uid: "1001", login: "plastinka.test"),
        tracks: [track("A", "Группа крови", seconds: 285), track("B", "Кукушка", seconds: 400),
                 track("C", "Пачка сигарет", seconds: 268), track("D", "Последний герой", seconds: 240)],
        liked: [YandexTrackRef(id: "A", albumID: nil, addedAt: Date(timeIntervalSince1970: 1_796_069_703)),
                YandexTrackRef(id: "B", albumID: nil, addedAt: Date(timeIntervalSince1970: 1_790_841_600)),
                YandexTrackRef(id: "C", albumID: nil, addedAt: Date(timeIntervalSince1970: 1_747_742_400))],
        playlists: [YandexPlaylist(ref: YandexPlaylistRef(ownerUID: "1001", kind: 1003, title: "Дорога", isOwn: true),
                                   items: [YandexTrackRef(id: "D", albumID: nil, addedAt: nil),
                                           YandexTrackRef(id: "A", albumID: nil, addedAt: nil)])],
        marks: [YandexMark(kind: .album, yandexID: "7019257", title: "OK Computer OKNOTOK 1997 2017",
                           artist: "Radiohead", coverURL: nil, at: t0)],
        skippedPlaylists: ["Скрытый"])

    static func yt(_ id: String, _ title: String, _ artist: String, _ seconds: Int) -> Candidate {
        Candidate(provider: .youtube, providerID: id, title: title, artist: artist, album: nil, durationSeconds: seconds,
                  thumbnailURL: nil)
    }

    static let songs: [String: [Candidate]] = [
        "Кино Группа крови": [yt("ytA", "Группа крови", "Кино", 286)],
        "Кино Кукушка": [yt("ytB", "Кукушка", "Кино", 408), yt("ytB2", "Кукушка", "Полина Гагарина", 400)],
        "Кино Пачка сигарет": [],
        "Кино Последний герой": [yt("ytD", "Последний герой", "Кино", 241)],
    ]

    struct Rig {
        let store: LibraryStore
        let fake: FakeDownloads
        /// Держит подписку списков на доску (как в приложении: сначала списки, потом очередь).
        let lists: LibraryLists
        let yandex: FakeYandex
        let vault: MemoryVault
        let importer: YandexImport
    }

    func rig(token: String? = "y0_FIXTURE", youtube: Bool = true) throws -> Rig {
        let store = try LibraryStore(paths: StoragePaths(root: TempFiles.url("yandex-import")))
        let fake = FakeDownloads()
        let board = SaveBoard(downloads: fake.downloads)
        let t0 = Self.t0
        let lists = LibraryLists(store: store, board: board, now: { t0 })
        let jobs = DownloadJobs(store: store, board: board, now: { t0 })
        let yandex = FakeYandex(library: Self.library, songs: Self.songs)
        let vault = MemoryVault(token)
        let importer = YandexImport(store: store, jobs: jobs, vault: vault, services: yandex.services,
                                    youtubeEnabled: { youtube }, matchConcurrency: 1, now: { t0 })
        return Rig(store: store, fake: fake, lists: lists, yandex: yandex, vault: vault, importer: importer)
    }

    @Test func signInChecksTheAccountBeforeKeepingTheToken() async throws {
        let r = try rig(token: nil)
        #expect(!r.importer.isSignedIn)
        r.yandex.rejectToken()
        await r.importer.signIn(token: "y0_BAD")
        #expect(try r.vault.token() == nil)
        #expect(r.importer.phase == .failed("Вход в Яндекс истёк или отозван — войди снова"))
        r.yandex.rejectToken(false)
        await r.importer.signIn(token: "y0_GOOD")
        #expect(try r.vault.token() == "y0_GOOD")
        #expect(r.importer.isSignedIn && r.importer.login == "plastinka.test")
        r.importer.signOut()
        #expect(try r.vault.token() == nil)
        #expect(!r.importer.isSignedIn)
    }

    @Test func importLaysOutLikesAndPlaylistsAndQueuesDownloads() async throws {
        let r = try rig()
        await r.importer.run()
        #expect(r.importer.phase == .finished("Готово. Треков: 4, в «Мне нравится»: 3, плейлистов: 1. "
                                              + "Сразу: 2, проверь: 1, не найдено: 1. Не открылись плейлисты: «Скрытый»."))
        let shelf = try r.store.shelf()
        #expect(shelf.liked.map(\.title) == ["Группа крови"])                    // B — на проверке, C — не найден
        #expect(shelf.liked.first?.likedAt == LibraryStore.likeStamp(Date(timeIntervalSince1970: 1_796_069_703)))
        #expect(shelf.liked.first?.pendingTrack?.thumbnailURL?.absoluteString
                == "https://avatars.yandex.net/get-music-content/A/400x400")
        #expect(shelf.playlists.map(\.name) == ["Дорога"])
        #expect(shelf.playlists.first?.items.map(\.title) == ["Последний герой", "Группа крови"])
        #expect(r.importer.review.map(\.id) == ["B"])
        #expect(r.importer.review.first?.candidates.map(\.sourceKey) == ["youtube:ytB", "youtube:ytB2"])
        #expect(r.importer.notFound.map(\.id) == ["C"])
        #expect(r.importer.albums.map(\.title) == ["OK Computer OKNOTOK 1997 2017"])
        #expect(await eventually { Set(r.fake.calls) == ["save:ytA@download-jobs", "save:ytD@download-jobs"] })
    }

    @Test func pullingNewAddsOnlyNewAndKeepsALocalUnlike() async throws {
        let r = try rig()
        await r.importer.run()
        let blood = try #require(try r.store.shelf().liked.first)
        try r.store.unlike(trackID: blood.id, at: Self.t0)
        var next = Self.library
        next.tracks.append(Self.track("E", "Звезда по имени Солнце", seconds: 225))
        next.liked.insert(YandexTrackRef(id: "E", albumID: nil, addedAt: Self.t0), at: 0)
        r.yandex.set(library: next, song: "Кино Звезда по имени Солнце",
                     rows: [Self.yt("ytE", "Звезда по имени Солнце", "Кино", 226)])
        let before = r.yandex.queries.count
        await r.importer.run()
        #expect(Array(r.yandex.queries.dropFirst(before)) == ["Кино Звезда по имени Солнце"])   // старое не ищется
        #expect(try r.store.shelf().liked.map(\.title) == ["Звезда по имени Солнце"])        // снятый лайк не вернулся
        #expect(r.importer.summary.tracks == 5)
    }

    @Test func pickedRowLandsWithItsYandexDate() async throws {
        let r = try rig()
        await r.importer.run()
        let row = try #require(r.importer.review.first)
        await r.importer.pick(row, row.candidates[0])
        let liked = try r.store.shelf().liked
        #expect(liked.map(\.title) == ["Группа крови", "Кукушка"])
        #expect(liked.last?.likedAt == LibraryStore.likeStamp(Date(timeIntervalSince1970: 1_790_841_600)))
        #expect(r.importer.review.isEmpty && r.importer.summary.picked == 1)
        #expect(await eventually { r.fake.calls.contains("save:ytB@download-jobs") })
    }

    @Test func rejectedGoesToNotFoundAndSearchAgainRetries() async throws {
        let r = try rig()
        await r.importer.run()
        await r.importer.reject(try #require(r.importer.review.first))
        #expect(r.importer.notFound.map(\.id) == ["B", "C"])
        r.yandex.set(song: "Кино Пачка сигарет", rows: [Self.yt("ytC", "Пачка сигарет", "Кино", 268)])
        await r.importer.searchAgain()
        #expect(r.importer.notFound.isEmpty)
        #expect(r.importer.review.map(\.id) == ["B"])                              // те же кандидаты — снова на проверку
        #expect(try r.store.shelf().liked.map(\.title) == ["Группа крови", "Пачка сигарет"])
    }

    @Test func searchFailureStopsHonestlyAndTheNextRunContinues() async throws {
        let r = try rig()
        r.yandex.fail("Кино Кукушка")
        await r.importer.run()
        #expect(r.importer.phase == .failed("Сопоставлено 1 из 4 — Нет сети; «Подтянуть новое» продолжит"))
        #expect(try r.store.shelf().liked.map(\.title) == ["Группа крови"])      // найденное уже в «Моё»
        #expect(r.importer.summary.waiting == 3)
        r.yandex.heal()
        await r.importer.run()
        #expect(r.importer.summary.waiting == 0)
        #expect(r.importer.summary.review == 1)
    }

    @Test func revokedTokenSignsOutAndYouTubeOffIsHonest() async throws {
        let r = try rig()
        r.yandex.rejectToken()
        await r.importer.run()
        #expect(r.importer.phase == .failed("Вход в Яндекс истёк или отозван — войди снова"))
        #expect(!r.importer.isSignedIn)
        #expect(try r.vault.token() == nil)
        let off = try rig(youtube: false)
        await off.importer.run()
        #expect(off.importer.phase == .failed(YandexImport.youtubeOff))
    }
}
