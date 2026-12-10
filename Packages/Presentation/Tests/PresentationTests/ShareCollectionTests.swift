import Foundation
import Testing
import Core
import Library
import Sourcing
@testable import Presentation

/// «Поделиться» альбомом, плейлистом, исполнителем (план 28): список текстом и что ляжет на карточку.
struct ShareCollectionTests {
    private func candidate(_ id: String, _ title: String, artist: String? = "Radiohead") -> Candidate {
        Candidate(provider: .youtube, providerID: id, title: title, artist: artist, album: nil, durationSeconds: 200,
                  thumbnailURL: URL(string: "https://i.ytimg.com/\(id).jpg"))
    }

    private func saved(_ id: String, _ title: String, artist: String?, provider: Provider = .youtube,
                       cover: String? = nil) -> LibraryTrack {
        LibraryTrack(id: id, title: title, artistName: artist, albumTitle: "OK Computer", durationMs: 200_000,
                     gainDB: 0, createdAt: "2026-12-06T10:00:0\(id.count)Z", provider: provider, providerID: "v-\(id)",
                     fileRelativePath: "Music/\(id).caf", codec: .opus, kbps: 128, sizeBytes: 1, coverSHA256: cover,
                     coverTintHex: nil, albumID: "a1")
    }

    private var okComputer: AlbumDetails {
        let ref = AlbumRef(browseID: "MPREb_ok", title: "OK Computer", artist: "Radiohead", year: 1997, kind: .album,
                           thumbnailURL: URL(string: "https://lh3/ok-544"))
        return AlbumDetails(ref: ref, artist: "Radiohead", year: 1997, trackCount: 3, totalSeconds: 900,
                            coverURL: URL(string: "https://lh3/ok-1200"),
                            tracks: [AlbumTrack(number: 1, title: "Airbag", durationSeconds: 284,
                                                candidate: candidate("a1", "Airbag"), matchedBySearch: false),
                                     AlbumTrack(number: 2, title: "Paranoid Android", durationSeconds: 386,
                                                candidate: candidate("a2", "Paranoid Android"), matchedBySearch: false),
                                     AlbumTrack(number: 3, title: "Lucky", artist: "Radiohead & Co",
                                                durationSeconds: 230, candidate: nil, matchedBySearch: false)])
    }

    // MARK: - Формат списка

    @Test func listNumbersLinesAndPutsLinksUnderThem() {
        let text = ShareText.list(header: "Radiohead — OK Computer",
                                  link: URL(string: "https://music.youtube.com/browse/MPREb_ok"), caption: nil,
                                  lines: [ShareLine(artist: "Radiohead", title: "Airbag",
                                                    link: URL(string: "https://music.youtube.com/watch?v=a1")),
                                          ShareLine(artist: nil, title: "Lucky", link: nil)])
        #expect(text == """
            Radiohead — OK Computer
            https://music.youtube.com/browse/MPREb_ok

            1. Radiohead — Airbag
            https://music.youtube.com/watch?v=a1
            2. Lucky
            """)
    }

    @Test func listWithCaptionAndNoHeaderLink() {
        let text = ShareText.list(header: "Плейлист «В дорогу»", link: nil, caption: "Популярное:",
                                  lines: [ShareLine(artist: "Кино", title: "Кукушка", link: nil)])
        #expect(text == "Плейлист «В дорогу»\n\nПопулярное:\n1. Кино — Кукушка")
    }

    @Test func emptyListIsJustHeader() {
        #expect(ShareText.list(header: "Пусто", link: nil, caption: nil, lines: []) == "Пусто")
    }

    // MARK: - Альбом

    @Test func albumFromYouTubeMusic() {
        let share = ShareCollection.album(okComputer)
        #expect(share.kind == .album)
        #expect(share.title == "OK Computer")
        #expect(share.artist == "Radiohead")
        #expect(share.subtitle == "Альбом · 1997 · 3 трека · 15 мин")
        #expect(share.link?.absoluteString == "https://music.youtube.com/browse/MPREb_ok")
        #expect(share.covers == [.remote(URL(string: "https://lh3/ok-1200")!)])
        #expect(share.text == """
            Radiohead — OK Computer
            https://music.youtube.com/browse/MPREb_ok

            1. Radiohead — Airbag
            https://music.youtube.com/watch?v=a1
            2. Radiohead — Paranoid Android
            https://music.youtube.com/watch?v=a2
            3. Radiohead & Co — Lucky
            """)
        #expect(share.fileName == "Radiohead — OK Computer")
    }

    /// Альбом из «Моё» без сети: скачанные треки, ссылки — по паспортам, импорт — без ссылки.
    @Test func albumFromLibrary() {
        let album = LibraryAlbum(id: "a1", title: "OK Computer", artistName: "Radiohead", year: 1997,
                                 browseID: "MPREb_ok", coverSHA256: "sha-ok", coverTintHex: nil, trackCount: 2,
                                 totalDurationMs: 400_000, lastAddedAt: "2026-12-06T10:00:00Z")
        let share = ShareCollection.album(album, tracks: [saved("t1", "Airbag", artist: "Radiohead"),
                                                          saved("t2", "Lucky", artist: "Radiohead",
                                                                provider: .fileImport)])
        #expect(share.subtitle == "Альбом · 1997 · 2 трека · 6 мин")
        #expect(share.link?.absoluteString == "https://music.youtube.com/browse/MPREb_ok")
        #expect(share.covers == [.library(sha256: "sha-ok")])
        #expect(share.lines.map(\.link?.absoluteString) == ["https://music.youtube.com/watch?v=v-t1", nil])
    }

    // MARK: - Плейлист

    @Test func playlistListsSavedAndPendingTracks() {
        let pending = PendingTrack(provider: .youtube, providerID: "p1", title: "Кукушка", artistName: "Кино",
                                   albumTitle: nil, durationMs: 0, thumbnailURL: URL(string: "https://i.ytimg.com/p1"))
        let items = [ListedTrack(id: "t1", content: .saved(saved("t1", "Airbag", artist: "Radiohead", cover: "sha1")),
                                 likedAt: nil),
                     ListedTrack(id: "t2", content: .pending(pending), likedAt: nil)]
        let share = ShareCollection.playlist(name: "В дорогу", items: items)
        #expect(share.kind == .playlist)
        #expect(share.title == "В дорогу")
        #expect(share.subtitle == "Плейлист · 2 трека")
        #expect(share.link == nil)
        #expect(share.covers == [.library(sha256: "sha1")])
        #expect(share.text == """
            Плейлист «В дорогу»

            1. Radiohead — Airbag
            https://music.youtube.com/watch?v=v-t1
            2. Кино — Кукушка
            https://music.youtube.com/watch?v=p1
            """)
    }

    // MARK: - Исполнитель

    @Test func artistSharesChannelAndPopularTracks() {
        let page = ArtistPage(browseID: "UCradio", name: "Radiohead", audience: "12 млн слушателей в месяц",
                              photoURL: nil, topTracks: [candidate("c1", "Creep"), candidate("c2", "No Surprises")],
                              albums: [], singles: [])
        let collage = [URL(string: "https://lh3/a")!, URL(string: "https://lh3/b")!]
        let share = ShareCollection.artist(page, collage: collage)
        #expect(share.kind == .artist)
        #expect(share.title == "Radiohead")
        #expect(share.artist == nil)
        #expect(share.subtitle == "12 млн слушателей в месяц")
        #expect(share.link?.absoluteString == "https://music.youtube.com/channel/UCradio")
        #expect(share.covers == collage.map { .remote($0) })
        #expect(share.text == """
            Radiohead
            https://music.youtube.com/channel/UCradio

            Популярное:
            1. Radiohead — Creep
            https://music.youtube.com/watch?v=c1
            2. Radiohead — No Surprises
            https://music.youtube.com/watch?v=c2
            """)
    }

    @Test func artistWithoutAudienceOrTracks() {
        let page = ArtistPage(browseID: "UCx", name: "Тишина", audience: nil, photoURL: nil, topTracks: [],
                              albums: [], singles: [])
        let share = ShareCollection.artist(page, collage: [])
        #expect(share.subtitle == "Исполнитель")
        #expect(share.text == "Тишина\nhttps://music.youtube.com/channel/UCx")
    }

    /// Коллаж карточки — не больше четырёх обложек.
    @Test func coversAreCappedAtFour() {
        let urls = (0..<7).map { URL(string: "https://lh3/\($0)")! }
        let page = ArtistPage(browseID: "UCx", name: "Много", audience: nil, photoURL: nil, topTracks: [],
                              albums: [], singles: [])
        #expect(ShareCollection.artist(page, collage: urls).covers.count == 4)
    }
}
