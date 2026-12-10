import Foundation
import GRDB
import Testing
import Core
@testable import Library

/// План 04: правка метаданных и обложки готового трека.
@Suite(.cleansTemp)
struct MetadataTests {
    static func makeStore() throws -> LibraryStore {
        try LibraryStore(paths: StoragePaths(root: TempFiles.url("lib-meta")))
    }

    /// Обложка с файлами на диске (как после CoverStore.ingest).
    static func cover(_ store: LibraryStore, _ tag: String, source: CoverSource = .itunes,
                      width: Int = 1_200, height: Int = 1_200) throws -> CoverRecord {
        let sha = String(repeating: tag, count: 64 / tag.count)
        try Data("heic".utf8).write(to: store.paths.coverURL(sha256: sha))
        try Data("thumb".utf8).write(to: store.paths.coverThumbURL(sha256: sha))
        return CoverRecord(sha256: sha, source: source, width: width, height: height, tintHex: "#6b2f17")
    }

    /// Видео YouTube, как его сохраняет очередь: шумное название, канал вместо артиста, кадр 16:9, без альбома.
    static func video(_ store: LibraryStore, id: String = "xK3pQ9mZ2aB", title: String = "КИНО – Звезда по имени Солнце (Official Video) [HD 1080p]",
                      channel: String = "KINO official", frame: CoverRecord?) throws -> String {
        var track = NewTrack.kino(videoID: id, artist: channel, album: nil, cover: frame)
        track.title = title
        return try store.commitVersion(.sample(id: "v-\(id)", temporaryURL: makeTemporaryFile(store, name: "v-\(id)")),
                                       newTrack: track)
    }

    static func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) }

    static func count(_ store: LibraryStore, _ sql: String) throws -> Int {
        try store.db.read { db in try Int.fetchOne(db, sql: sql) ?? -1 }
    }

    static func ftsHits(_ store: LibraryStore, _ word: String) throws -> [String] {
        try store.db.read { db in
            try String.fetchAll(db, sql: "SELECT track_id FROM track_fts WHERE track_fts MATCH ?", arguments: ["\(word)*"])
        }
    }

    static let kino = MetadataEdit(title: "Звезда по имени Солнце", artistName: "Кино", albumTitle: "Звезда по имени Солнце",
                                   year: 1989)

    @Test func applyMetadataRewritesFieldsSearchAndDropsOrphans() throws {
        let store = try Self.makeStore()
        let frame = try Self.cover(store, "f0", source: .youtubeFrame, width: 1_280, height: 720)
        let id = try Self.video(store, frame: frame)
        let art = try Self.cover(store, "a1")

        try store.applyMetadata(trackID: id, Self.kino, cover: art)

        let track = try #require(try store.allTracks().first)
        #expect(track.title == "Звезда по имени Солнце" && track.artistName == "Кино")
        #expect(track.albumTitle == "Звезда по имени Солнце" && track.coverSHA256 == art.sha256)
        let album = try #require(try store.albums().first)
        #expect(album.year == 1989 && album.coverSHA256 == art.sha256)
        #expect(try Self.count(store, "SELECT year FROM track") == 1989)
        // поиск: по новому — находит, по старому — нет
        #expect(try Self.ftsHits(store, "звезда") == [id])
        #expect(try Self.ftsHits(store, "official").isEmpty)
        #expect(try Self.ftsHits(store, "кино") == [id])
        // канал «KINO official» больше никому не нужен, кадр видео — тоже (и с диска)
        #expect(try Self.count(store, "SELECT COUNT(*) FROM artist") == 1)
        #expect(try Self.count(store, "SELECT COUNT(*) FROM cover") == 1)
        #expect(!Self.exists(store.paths.coverURL(sha256: frame.sha256)))
        #expect(!Self.exists(store.paths.coverThumbURL(sha256: frame.sha256)))
        #expect(Self.exists(store.paths.coverURL(sha256: art.sha256)))
        #expect(try store.trackDetails(id: id)?.albumYear == 1989)
    }

    @Test func applyMetadataWithoutCoverKeepsTheFrameAndClearsStaleCredits() throws {
        let store = try Self.makeStore()
        let frame = try Self.cover(store, "f0", source: .youtubeFrame, width: 1_280, height: 720)
        let id = try Self.video(store, frame: frame)
        try store.db.write { db in
            try db.execute(sql: #"UPDATE track SET artists = '[{"name":"KINO official"}]' WHERE id = ?"#, arguments: [id])
        }

        try store.applyMetadata(trackID: id, Self.kino)

        let track = try #require(try store.allTracks().first)
        #expect(track.coverSHA256 == frame.sha256)   // обложки нет — прежняя остаётся
        #expect(track.artists.isEmpty)               // исполнители канала больше не про этот трек
        #expect(Self.exists(store.paths.coverURL(sha256: frame.sha256)))
    }

    @Test func applyMetadataIntoAnExistingAlbumKeepsItsCover() throws {
        let store = try Self.makeStore()
        let albumArt = try Self.cover(store, "b2")
        try store.commitVersion(.sample(id: "song", temporaryURL: makeTemporaryFile(store, name: "song")),
                                newTrack: .kino(videoID: "songsongson", cover: albumArt))
        let id = try Self.video(store, frame: try Self.cover(store, "f0", source: .youtubeFrame, width: 1_280, height: 720))
        let other = try Self.cover(store, "a1")

        try store.applyMetadata(trackID: id, Self.kino, cover: other)

        #expect(try store.albums().count == 1)
        #expect(try store.allTracks().allSatisfy { $0.coverSHA256 == albumArt.sha256 })
        // новая картинка никому не понадобилась — ни строки, ни файла
        #expect(try Self.count(store, "SELECT COUNT(*) FROM cover") == 1)
        #expect(!Self.exists(store.paths.coverURL(sha256: other.sha256)))
    }

    @Test func applyMetadataLeavesSharedArtistAndUnknownTrackThrows() throws {
        let store = try Self.makeStore()
        _ = try Self.video(store, id: "aaaaaaaaaaa", frame: nil)
        let second = try Self.video(store, id: "bbbbbbbbbbb", frame: nil)
        try store.applyMetadata(trackID: second, Self.kino)
        #expect(try Self.count(store, "SELECT COUNT(*) FROM artist") == 2)   // канал ещё у первого видео
        #expect(throws: LibraryError.trackNotFound("nope")) { try store.applyMetadata(trackID: "nope", Self.kino) }
    }

    @Test func setCoverOnTrackAndOnWholeAlbum() throws {
        let store = try Self.makeStore()
        let first = try Self.cover(store, "c1")
        let a = try store.commitVersion(.sample(id: "va", temporaryURL: makeTemporaryFile(store, name: "va")),
                                        newTrack: .kino(videoID: "aaaaaaaaaaa", cover: first))
        let b = try store.commitVersion(.sample(id: "vb", temporaryURL: makeTemporaryFile(store, name: "vb")),
                                        newTrack: .kino(videoID: "bbbbbbbbbbb", cover: first))
        let albumID = try #require(try store.allTracks().first?.albumID)

        // только трек: у него своя, у соседа — альбомная
        let mine = try Self.cover(store, "d2", source: .photos)
        try store.setCover(mine, scope: .track(a))
        var covers = Dictionary(uniqueKeysWithValues: try store.allTracks().map { ($0.id, $0.coverSHA256) })
        #expect(covers[a] == mine.sha256 && covers[b] == first.sha256)

        // весь альбом: обложка альбома новая, свои у треков сняты; прежние никому не нужны — удалены с диска
        let web = try Self.cover(store, "e3", source: .web)
        try store.setCover(web, scope: .album(albumID))
        covers = Dictionary(uniqueKeysWithValues: try store.allTracks().map { ($0.id, $0.coverSHA256) })
        #expect(covers[a] == web.sha256 && covers[b] == web.sha256)
        #expect(try Self.count(store, "SELECT COUNT(*) FROM track WHERE cover_id IS NOT NULL") == 0)
        #expect(try Self.count(store, "SELECT COUNT(*) FROM cover") == 1)
        for old in [first, mine] {
            #expect(!Self.exists(store.paths.coverURL(sha256: old.sha256)))
            #expect(!Self.exists(store.paths.coverThumbURL(sha256: old.sha256)))
        }
        #expect(throws: LibraryError.trackNotFound("nope")) { try store.setCover(web, scope: .track("nope")) }
    }

    @Test func samePictureForTwoAlbumsIsOneFile() throws {
        let store = try Self.makeStore()
        try store.commitVersion(.sample(id: "va", temporaryURL: makeTemporaryFile(store, name: "va")),
                                newTrack: .kino(videoID: "aaaaaaaaaaa", album: "Звезда по имени Солнце", cover: nil))
        try store.commitVersion(.sample(id: "vb", temporaryURL: makeTemporaryFile(store, name: "vb")),
                                newTrack: .kino(videoID: "bbbbbbbbbbb", album: "Легенда", cover: nil))
        let art = try Self.cover(store, "a1")
        for album in try store.albums() { try store.setCover(art, scope: .album(album.id)) }
        #expect(try Self.count(store, "SELECT COUNT(*) FROM cover") == 1)
        #expect(try store.albums().allSatisfy { $0.coverSHA256 == art.sha256 })
    }

    @Test func videoFrameCoversAreOnlyNonSquareFrames() throws {
        let store = try Self.makeStore()
        let frame = try Self.cover(store, "f0", source: .youtubeFrame, width: 1_280, height: 720)
        let squareThumb = try Self.cover(store, "f1", source: .youtubeFrame, width: 544, height: 544)
        let video = try Self.video(store, id: "aaaaaaaaaaa", frame: frame)
        _ = try Self.video(store, id: "bbbbbbbbbbb", frame: squareThumb)
        _ = try Self.video(store, id: "ccccccccccc", frame: try Self.cover(store, "a1", width: 1_000, height: 800))
        _ = try Self.video(store, id: "ddddddddddd", frame: nil)
        // альбом с кадром вместо обложки: выбирается его трек, а менять — обложку альбома
        let inAlbum = try store.commitVersion(.sample(id: "ve", temporaryURL: makeTemporaryFile(store, name: "ve")),
                                              newTrack: .kino(videoID: "eeeeeeeeeee", cover: frame))
        let albumID = try #require(try store.allTracks().first { $0.id == inAlbum }?.albumID)

        let found = try store.tracksWithVideoFrameCovers()
        #expect(Set(found.map(\.track.id)) == [video, inAlbum])
        #expect(found.first { $0.track.id == video }?.scope == .track(video))
        #expect(found.first { $0.track.id == inAlbum }?.scope == .album(albumID))
    }

    /// Квадратные обложки: новый средний цвет у обложки по sha256; форма исходника остаётся (кадр — по-прежнему кадр).
    @Test func coverTintsAreUpdatedBySHA() throws {
        let store = try Self.makeStore()
        let frame = try Self.cover(store, "f0", source: .youtubeFrame, width: 1_280, height: 720)
        let id = try Self.video(store, frame: frame)
        try store.updateCoverTints([frame.sha256: "#e08c28", String(repeating: "9", count: 64): "#000000"])
        #expect(try store.allTracks().first { $0.id == id }?.coverTintHex == "#e08c28")
        #expect(try store.tracksWithVideoFrameCovers().map(\.track.id) == [id])
        try store.updateCoverTints([:])
    }

    @Test func needsReviewKeepsTheTrackVisible() throws {
        let store = try Self.makeStore()
        let id = try Self.video(store, frame: nil)
        try store.markNeedsReview(id)
        #expect(try store.allTracks().map(\.id) == [id])
        #expect(try store.tracksNeedingReview().map(\.id) == [id])
        try store.markReviewed(id)
        #expect(try store.tracksNeedingReview().isEmpty)
        #expect(try Self.count(store, "SELECT COUNT(*) FROM track WHERE status = 'ok'") == 1)
        // распознанный трек — снова ok
        try store.markNeedsReview(id)
        try store.applyMetadata(trackID: id, Self.kino)
        #expect(try store.tracksNeedingReview().isEmpty)
    }

    @Test func pendingTracksAreNotMarked() throws {
        let store = try Self.makeStore()
        let placed = try store.place(PendingTrack(provider: .youtube, providerID: "ppppppppppp", title: "Ожидает",
                                                  artistName: nil, albumTitle: nil, albumBrowseID: nil, durationMs: 1_000,
                                                  thumbnailURL: nil),
                                     in: .liked)
        try store.markNeedsReview(placed.trackID)
        #expect(try Self.count(store, "SELECT COUNT(*) FROM track WHERE status = 'pending'") == 1)
    }
}
