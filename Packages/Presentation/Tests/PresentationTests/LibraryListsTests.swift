import Foundation
import Testing
import Core
import Downloader
import Library
import Sourcing
@testable import Presentation

/// ♥ и плейлисты поверх настоящей библиотеки и подделки очереди загрузок (план 16, решения 3–7).
@MainActor
@Suite(.cleansTemp)
struct LibraryListsTests {
    static let t0 = Date(timeIntervalSince1970: 1_796_493_700)

    struct Rig {
        let store: LibraryStore
        let fake: FakeDownloads
        let board: SaveBoard
        let lists: LibraryLists
    }

    func rig(libraryKey: @escaping @MainActor (Candidate) -> String = { $0.id }) throws -> Rig {
        let root = TempFiles.url("lists")
        let store = try LibraryStore(paths: StoragePaths(root: root))
        let fake = FakeDownloads()
        let board = SaveBoard(downloads: fake.downloads)
        let t0 = Self.t0
        let lists = LibraryLists(store: store, board: board, libraryKey: libraryKey, now: { t0 })
        lists.observe()
        return Rig(store: store, fake: fake, board: board, lists: lists)
    }

    /// Скачанный трек — как его оставляет DownloadQueue.
    func commit(_ store: LibraryStore, _ providerID: String, provider: Provider = .youtube) throws -> String {
        let name = UUID().uuidString.lowercased()
        let url = FileNaming.temporaryURL(base: store.paths.musicDir.appending(path: name), ext: "caf")
        try Data(repeating: 7, count: 1_000).write(to: url)
        let version = PackedVersion(id: name, temporaryURL: url, codec: .opus, kbps: 137, mode: .remux, step: .transparent,
                                    sizeBytes: 1_000, loudnessLUFS: -9, peakDB: -0.5, gainDB: -5)
        let passport = Passport(provider: provider, providerID: providerID,
                                source: SourceInfo(codec: .opus, container: .webm, kbps: 137, lossless: false,
                                                   sampleRate: 48_000),
                                fetchedAt: Self.t0)
        return try store.commitVersion(version, newTrack: NewTrack(title: "Airbag", artistName: "Radiohead",
                                                                   albumTitle: "OK Computer", durationMs: 200_000,
                                                                   passport: passport, cover: nil))
    }

    /// Решение 3: ♥ на несохранённой строке — сразу ожидающей в «Мне нравится» и на скачивание тем же путём, что ⤓;
    /// скачалась — та же строка уже скачанная.
    @Test func likingAnUnsavedRowSavesItAndSettles() async throws {
        let r = try rig()
        let row = song("v9")
        await r.lists.like(.candidate(row))
        #expect(r.lists.actionError == nil)
        #expect(r.board.status(of: row) == .active(.queued))
        #expect(await eventually { r.lists.isLiked(.candidate(row)) && r.fake.hasStream("v9") })
        #expect(r.lists.shelf.liked.first?.isPending == true)
        let trackID = try commit(r.store, "v9")
        r.fake.send("v9", .done(trackID: trackID), finish: true)
        #expect(await eventually { r.lists.shelf.liked.map(\.id) == [trackID] })
        #expect(r.lists.shelf.liked.first?.savedTrack?.title == "Airbag")
        #expect(try r.store.pendingTracks().isEmpty)
        #expect(r.lists.isLiked(.track(trackID)))
    }

    /// Сбой: лайк остаётся, причина — в базе и на строке; «Повторить» ставит заново.
    @Test func failedSaveKeepsTheLikeWithAReasonAndRetries() async throws {
        let r = try rig()
        let row = song("v9")
        await r.lists.like(.candidate(row))
        #expect(await eventually { r.fake.hasStream("v9") })
        r.fake.send("v9", .failed(.network), finish: true)
        #expect(await eventually { r.lists.shelf.liked.first?.pendingTrack?.failReason == "network" })
        let pending = try #require(r.lists.shelf.liked.first?.pendingTrack)
        #expect(r.lists.status(of: pending) == .failed(DownloadFailure.network.messageRU))
        await r.lists.retry(pending)
        #expect(r.board.status(of: row) == .active(.queued))
        #expect(await eventually { r.fake.calls == ["save:v9", "save:v9"] })
        #expect(try r.store.pendingTracks().first?.failReason == nil)
    }

    /// После перезапуска хода нет — строка показывает сохранённую причину.
    @Test func storedReasonsAfterRestart() {
        #expect(LibraryLists.status(board: nil, stored: nil) == .active(.queued))
        #expect(LibraryLists.status(board: nil, stored: "stopped") == .stopped)
        #expect(LibraryLists.status(board: nil, stored: "interrupted") == .failed(SaveStatus.interruptedMessage))
        #expect(LibraryLists.status(board: nil, stored: "no_space") == .failed(DownloadFailure.noSpace.messageRU))
        #expect(LibraryLists.status(board: .active(.packing), stored: "network") == .active(.packing))
    }

    /// Решение 4: снятый лайк у ожидающего — загрузка остановлена, строки нет.
    @Test func unlikingAPendingRowStopsItsSave() async throws {
        let r = try rig()
        let row = song("v9")
        await r.lists.like(.candidate(row))
        #expect(await eventually { r.fake.hasStream("v9") && r.lists.isLiked(.candidate(row)) })
        await r.lists.unlike(.candidate(row))
        #expect(r.board.status(of: row) == .stopped)
        #expect(await eventually { r.fake.calls.contains("cancel:youtube:v9") && r.lists.shelf.liked.isEmpty })
        #expect(try r.store.pendingTracks().isEmpty)
    }

    /// Решение 6: повтор — «Уже в плейлисте»; строка скачанного трека — тот же трек, без скачивания.
    @Test func addingTwiceSaysAlreadyThere() async throws {
        let r = try rig()
        let a = try commit(r.store, "v1")
        let created = await r.lists.createPlaylist(named: "Дорога")
        let id = try #require(created)
        let first = await r.lists.add(.track(a), to: id)
        let again = await r.lists.add(.track(a), to: id)
        let row = await r.lists.add(.candidate(song("v1")), to: id)
        #expect([first, again, row] == [.added, .alreadyThere, .alreadyThere])
        #expect(r.fake.calls.isEmpty)
        #expect(await eventually { r.lists.playlistIDs(containing: .candidate(song("v1"))) == [id] })
        #expect(r.lists.isListed(trackID: a))
        let empty = await r.lists.createPlaylist(named: "  ")
        #expect(empty == nil)
        #expect(r.lists.actionError == "Не удалось создать плейлист: у плейлиста нет названия")
    }

    /// Строка, сохранённая с другого источника (SourceAliases), лайкает скачанный трек и не качается.
    @Test func aliasedRowLikesTheSavedTrack() async throws {
        let r = try rig(libraryKey: { $0.id == "youtube:v1" ? "archive:item/airbag.flac" : $0.id })
        let a = try commit(r.store, "item/airbag.flac", provider: .archive)
        await r.lists.like(.candidate(song("v1")))
        #expect(await eventually { r.lists.shelf.liked.map(\.id) == [a] })
        #expect(r.lists.isLiked(.candidate(song("v1"))))
        #expect(r.fake.calls.isEmpty)
        await r.lists.unlike(.candidate(song("v1")))
        #expect(await eventually { r.lists.shelf.liked.isEmpty })
        #expect(try r.store.allTracks().map(\.id) == [a])
    }

    /// Перетаскивание: порядок на экране — сразу, в базе — следом.
    @Test func moveReordersAtOnce() async throws {
        let r = try rig()
        let ids = try ["v1", "v2", "v3"].map { try commit(r.store, $0) }
        let created = await r.lists.createPlaylist(named: "Дорога")
        let list = try #require(created)
        for id in ids { _ = await r.lists.add(.track(id), to: list) }
        #expect(await eventually { r.lists.shelf.playlist(list)?.items.count == 3 })
        await r.lists.move(in: list, from: [2], to: 0)
        #expect(r.lists.shelf.playlist(list)?.items.map(\.id) == [ids[2], ids[0], ids[1]])
        #expect(try r.store.shelf().playlist(list)?.items.map(\.id) == [ids[2], ids[0], ids[1]])
    }

    /// При запуске снова качаются только ожидающие без причины.
    @Test func resumeRestartsOnlyPendingWithoutReason() async throws {
        let r = try rig()
        try r.store.place(PendingTrack(song("v1")), in: .liked, at: Self.t0)
        try r.store.place(PendingTrack(song("v2")), in: .liked, at: Self.t0)
        try r.store.markPending(provider: .youtube, providerID: "v2", failReason: "network")
        await r.lists.resumePending()
        #expect(await eventually { r.fake.calls == ["save:v1"] })
    }

    @Test func pendingTrackRoundTripsTheRow() {
        var row = song("v9")
        row.albumBrowseID = "MPREb_x"
        row.artists = [ArtistCredit(name: "Radiohead", browseID: "UCr_iyUANcn9OX_yy9piYoLw")]
        let pending = PendingTrack(row)
        #expect(pending.sourceKey == row.id)
        #expect(pending.durationMs == 200_000)
        #expect(pending.candidate == row)
    }

    @Test func playlistOrderMovesOneRow() {
        typealias Move = PlaylistOrder.Move
        #expect(PlaylistOrder.move(["a", "b", "c"], from: [2], to: 0) == Move(trackID: "c", after: nil, before: "a"))
        #expect(PlaylistOrder.move(["a", "b", "c"], from: [0], to: 3) == Move(trackID: "a", after: "c", before: nil))
        #expect(PlaylistOrder.move(["a", "b", "c"], from: [0], to: 2) == Move(trackID: "a", after: "b", before: "c"))
        #expect(PlaylistOrder.move(["a", "b", "c"], from: [0], to: 1) == nil)          // на своё место
        #expect(PlaylistOrder.reordered(["a", "b", "c"], from: [0], to: 3) == ["b", "c", "a"])
    }

    /// Решение 7: первые четыре разные обложки; разных меньше четырёх — одна.
    @Test func collageTakesFourDistinctCoversOrOne() {
        func item(_ id: String, cover: String?) -> ListedTrack {
            var track = libraryTrack(id, title: id, video: id)
            track.coverSHA256 = cover
            return ListedTrack(id: id, content: .saved(track), likedAt: nil)
        }
        let seven = ["a", "b", "a", "c", nil, "d", "e"].enumerated().map { item("t\($0.offset)", cover: $0.element) }
        #expect(Collage.covers(seven) == ["a", "b", "c", "d"].map { ListCover.library(sha256: $0) })
        #expect(Collage.covers([item("t1", cover: "a"), item("t2", cover: "b")]) == [ListCover.library(sha256: "a")])
        #expect(Collage.covers([item("t1", cover: nil)]).isEmpty)
    }
}

/// Своя обложка плейлиста через `LibraryLists`: ставится, снимается, уходит вместе с плейлистом.
extension LibraryListsTests {
    @Test func customCoverLivesWithThePlaylist() async throws {
        let r = try rig()
        let id = try #require(await r.lists.createPlaylist(named: "Дорога"))
        await r.lists.setCover(try PlaylistCoversTests.png(width: 640, height: 480), for: id)
        #expect(r.lists.customCovers[id] != nil)
        #expect(FileManager.default.fileExists(atPath: r.store.paths.playlistCoverURL(id: id).path(percentEncoded: false)))

        await r.lists.removeCover(of: id)
        #expect(r.lists.customCovers[id] == nil)
        #expect(!FileManager.default.fileExists(atPath: r.store.paths.playlistCoverURL(id: id).path(percentEncoded: false)))

        await r.lists.setCover(try PlaylistCoversTests.png(width: 640, height: 480), for: id)
        await r.lists.deletePlaylist(id)
        #expect(r.lists.customCovers[id] == nil)
        #expect(!FileManager.default.fileExists(atPath: r.store.paths.playlistCoverURL(id: id).path(percentEncoded: false)))
    }

    @Test func brokenPictureGivesReasonAndNoCover() async throws {
        let r = try rig()
        let id = try #require(await r.lists.createPlaylist(named: "Дорога"))
        await r.lists.setCover(Data("x".utf8), for: id)
        #expect(r.lists.actionError != nil)
        #expect(r.lists.customCovers[id] == nil)
    }
}
