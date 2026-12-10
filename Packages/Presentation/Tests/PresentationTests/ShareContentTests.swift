import Foundation
import Testing
import Core
import Library
import Sourcing
@testable import Presentation

/// «Поделиться» (план 28): ссылки на источник по провайдеру, причины, когда ссылки нет, текст трека.
struct ShareContentTests {
    private func libraryTrack(provider: Provider, providerID: String, title: String = "Airbag",
                              artist: String? = "Radiohead", album: String? = "OK Computer") -> LibraryTrack {
        LibraryTrack(id: "t1", title: title, artistName: artist, albumTitle: album, durationMs: 284_000, gainDB: 0,
                     createdAt: "2026-12-06T10:00:00Z", provider: provider, providerID: providerID,
                     fileRelativePath: "Music/f1.caf", codec: .opus, kbps: 128, sizeBytes: 4_500_000,
                     coverSHA256: nil, coverTintHex: nil)
    }

    // MARK: - Ссылки трека

    @Test func youTubeLinkIsYouTubeMusicWatch() {
        #expect(ShareLinks.track(provider: .youtube, providerID: "4n0cDUJR1eM")?.absoluteString
                == "https://music.youtube.com/watch?v=4n0cDUJR1eM")
        #expect(ShareLinks.missingReason(provider: .youtube, providerID: "4n0cDUJR1eM") == nil)
    }

    @Test func archiveLinkIsItemPage() {
        #expect(ShareLinks.track(provider: .archive, providerID: "gd1977-05-08/track01.mp3")?.absoluteString
                == "https://archive.org/details/gd1977-05-08")
    }

    @Test func jamendoLinkIsTrackPage() {
        #expect(ShareLinks.track(provider: .jamendo, providerID: "1532771")?.absoluteString
                == "https://www.jamendo.com/track/1532771")
    }

    @Test func bandcampLinkOnlyWhenIDIsURL() {
        let page = "https://artist.bandcamp.com/track/song"
        #expect(ShareLinks.track(provider: .bandcamp, providerID: page)?.absoluteString == page)
        #expect(ShareLinks.track(provider: .bandcamp, providerID: "12345") == nil)
        #expect(ShareLinks.missingReason(provider: .bandcamp, providerID: "12345")
                == "У этого трека с Bandcamp не сохранилась ссылка на страницу.")
    }

    @Test func importedFileHasNoLink() {
        #expect(ShareLinks.track(provider: .fileImport, providerID: "a1b2") == nil)
        #expect(ShareLinks.missingReason(provider: .fileImport, providerID: "a1b2")
                == "Трек добавлен из файла — публичной ссылки у него нет.")
    }

    @Test func mashupHasNoLink() {
        #expect(ShareLinks.track(provider: .mashup, providerID: "p1#2") == nil)
        #expect(ShareLinks.missingReason(provider: .mashup, providerID: "p1#2")
                == "Это миксап, собранный в Н.Музыке, — публичной ссылки у него нет.")
    }

    /// Версия трека («Сделать версию…», план 24): паспорт `mashup`, id `<трек>~<стиль>#n`.
    @Test func styleVersionHasNoLink() {
        #expect(ShareLinks.track(provider: .mashup, providerID: "t9~nightcore#1") == nil)
        #expect(ShareLinks.missingReason(provider: .mashup, providerID: "t9~nightcore#1")
                == "Это версия трека, сделанная в Н.Музыке, — публичной ссылки у неё нет.")
    }

    @Test func albumAndArtistLinks() {
        #expect(ShareLinks.album(browseID: "MPREb_abc")?.absoluteString == "https://music.youtube.com/browse/MPREb_abc")
        #expect(ShareLinks.album(browseID: nil) == nil)
        #expect(ShareLinks.album(browseID: "") == nil)
        #expect(ShareLinks.artist(browseID: "UCq19-LqvG35A-30oyAiPiqA")?.absoluteString
                == "https://music.youtube.com/channel/UCq19-LqvG35A-30oyAiPiqA")
        #expect(ShareLinks.artist(browseID: nil) == nil)
    }

    // MARK: - Текст

    @Test func lineIsArtistDashTitle() {
        #expect(ShareText.line(artist: "Radiohead", title: "Airbag") == "Radiohead — Airbag")
        #expect(ShareText.line(artist: nil, title: "Airbag") == "Airbag")
        #expect(ShareText.line(artist: "  ", title: "Airbag") == "Airbag")
    }

    @Test func trackTextPutsLinkOnNextLine() {
        let link = URL(string: "https://music.youtube.com/watch?v=4n0cDUJR1eM")
        #expect(ShareText.track(artist: "Radiohead", title: "Airbag", link: link)
                == "Radiohead — Airbag\nhttps://music.youtube.com/watch?v=4n0cDUJR1eM")
        #expect(ShareText.track(artist: "Radiohead", title: "Airbag", link: nil) == "Radiohead — Airbag")
    }

    // MARK: - Трек для листа

    @Test func libraryTrackSharesLinkAndFile() {
        let share = ShareTrack.library(libraryTrack(provider: .youtube, providerID: "4n0cDUJR1eM"))
        #expect(share.title == "Airbag")
        #expect(share.artist == "Radiohead")
        #expect(share.album == "OK Computer")
        #expect(share.link?.absoluteString == "https://music.youtube.com/watch?v=4n0cDUJR1eM")
        #expect(share.missingLinkReason == nil)
        #expect(share.hasFile)
        #expect(share.text == "Radiohead — Airbag\nhttps://music.youtube.com/watch?v=4n0cDUJR1eM")
        #expect(share.fileName == "Radiohead — Airbag")
    }

    @Test func importedTrackSharesFileWithoutLink() {
        let share = ShareTrack.library(libraryTrack(provider: .fileImport, providerID: "x", artist: nil, album: nil))
        #expect(share.link == nil)
        #expect(share.missingLinkReason == "Трек добавлен из файла — публичной ссылки у него нет.")
        #expect(share.hasFile)
        #expect(share.text == "Airbag")
        #expect(share.fileName == "Airbag")
    }

    @Test func streamSharesLinkWithoutFile() {
        let stream = Candidate(provider: .youtube, providerID: "xK3pQ9mZ2aB", title: "Звезда по имени Солнце",
                               artist: "Кино", album: nil, durationSeconds: 225, thumbnailURL: nil)
        let share = ShareTrack.stream(stream)
        #expect(share.link?.absoluteString == "https://music.youtube.com/watch?v=xK3pQ9mZ2aB")
        #expect(!share.hasFile)
        #expect(share.text == "Кино — Звезда по имени Солнце\nhttps://music.youtube.com/watch?v=xK3pQ9mZ2aB")
    }
}
