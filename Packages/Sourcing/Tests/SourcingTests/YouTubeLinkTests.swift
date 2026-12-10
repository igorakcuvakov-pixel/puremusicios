import Testing
@testable import Sourcing

/// Разбор ссылок YouTube из поля поиска: все формы из брифа раунда 4 и мусор.
struct YouTubeLinkTests {
    static let id = "jNY_wLukVW0"

    @Test(arguments: [
        "https://www.youtube.com/watch?v=jNY_wLukVW0",
        "https://youtube.com/watch?v=jNY_wLukVW0",
        "http://youtube.com/watch?v=jNY_wLukVW0",
        "youtube.com/watch?v=jNY_wLukVW0",
        "www.youtube.com/watch?v=jNY_wLukVW0",
        "https://m.youtube.com/watch?v=jNY_wLukVW0",
        "m.youtube.com/watch?v=jNY_wLukVW0",
        "https://music.youtube.com/watch?v=jNY_wLukVW0",
        "music.youtube.com/watch?v=jNY_wLukVW0",
        // list, t, si и прочие параметры не мешают (list альбома тоже игнорируется)
        "https://music.youtube.com/watch?v=jNY_wLukVW0&list=OLAK5uy_nc6afxSnmK8OFML8dF9q_0D1MBMXsGnL4",
        "https://www.youtube.com/watch?list=PLx0sYbCqOb8TBPRdmBHs5Iftvv9TPboYG&v=jNY_wLukVW0&t=42s",
        "https://youtube.com/watch?v=jNY_wLukVW0&si=AbCdEfGh12345678",
        "https://youtu.be/jNY_wLukVW0",
        "youtu.be/jNY_wLukVW0",
        "https://youtu.be/jNY_wLukVW0?si=AbCdEfGh12345678",
        "https://youtu.be/jNY_wLukVW0?t=42",
        "https://www.youtube.com/shorts/jNY_wLukVW0",
        "https://youtube.com/shorts/jNY_wLukVW0?si=AbCdEfGh12345678",
        "https://www.youtube.com/live/jNY_wLukVW0",
        "https://www.youtube.com/live/jNY_wLukVW0?feature=share",
        "https://www.youtube.com/embed/jNY_wLukVW0",
        // вставили с пробелами и переводом строки вокруг; хост в верхнем регистре
        "  https://youtu.be/jNY_wLukVW0 \n",
        "HTTPS://WWW.YOUTUBE.COM/watch?v=jNY_wLukVW0",
    ])
    func videoLinks(_ text: String) {
        #expect(YouTubeLink.parse(text) == .video(id: Self.id))
    }

    @Test func albumBrowseLink() {
        #expect(YouTubeLink.parse("https://music.youtube.com/browse/MPREb_yXhSI4FCUo6")
                == .album(browseID: "MPREb_yXhSI4FCUo6"))
        #expect(YouTubeLink.parse("music.youtube.com/browse/MPREb_yXhSI4FCUo6?si=xyz")
                == .album(browseID: "MPREb_yXhSI4FCUo6"))
    }

    /// Канал исполнителя (раунд 5): channel/UC… и browse/UC… — страница исполнителя.
    @Test(arguments: [
        "https://music.youtube.com/channel/UCr_iyUANcn9OX_yy9piYoLw",
        "music.youtube.com/channel/UCr_iyUANcn9OX_yy9piYoLw?si=xyz",
        "https://music.youtube.com/browse/UCr_iyUANcn9OX_yy9piYoLw",
        "https://www.youtube.com/channel/UCr_iyUANcn9OX_yy9piYoLw",
    ])
    func artistChannelLinks(_ text: String) {
        #expect(YouTubeLink.parse(text) == .artist(browseID: "UCr_iyUANcn9OX_yy9piYoLw"))
    }

    @Test(arguments: [
        "https://music.youtube.com/channel/",
        "https://music.youtube.com/channel/UCr_iyUANcn9OX_yy9piYo",     // короче 24
        "https://music.youtube.com/channel/UCr_iyUANcn9OX_yy9piYoL!",
        "https://music.youtube.com/channel/XXr_iyUANcn9OX_yy9piYoLw",   // не UC
    ])
    func brokenChannelLinks(_ text: String) {
        #expect(YouTubeLink.parse(text) == .invalid)
    }

    @Test func albumPlaylistLinks() {
        let list = "OLAK5uy_nc6afxSnmK8OFML8dF9q_0D1MBMXsGnL4"
        #expect(YouTubeLink.parse("https://music.youtube.com/playlist?list=\(list)") == .albumPlaylist(id: list))
        #expect(YouTubeLink.parse("https://music.youtube.com/playlist?list=\(list)&si=xyz") == .albumPlaylist(id: list))
        #expect(YouTubeLink.parse("https://www.youtube.com/playlist?list=\(list)") == .albumPlaylist(id: list))
    }

    @Test func ordinaryPlaylistLinks() {
        let list = "PLx0sYbCqOb8TBPRdmBHs5Iftvv9TPboYG"
        #expect(YouTubeLink.parse("https://music.youtube.com/playlist?list=\(list)") == .playlist(id: list))
        #expect(YouTubeLink.parse("https://www.youtube.com/playlist?list=\(list)&si=xyz") == .playlist(id: list))
        // watch без v — тоже плейлист
        #expect(YouTubeLink.parse("https://www.youtube.com/watch?list=\(list)") == .playlist(id: list))
    }

    @Test(arguments: [
        "https://youtu.be/",
        "https://youtu.be/jNY_wLukVW",            // 10 знаков
        "https://youtu.be/jNY_wLukVW0x",          // 12 знаков
        "https://www.youtube.com/watch?v=jNY_wLukV!0",
        "https://www.youtube.com/watch",
        "https://www.youtube.com/watch?v=",
        "https://www.youtube.com/shorts/",
        "https://www.youtube.com/playlist",
        "https://www.youtube.com/playlist?list=",
        "https://music.youtube.com/browse/MPREb_",
        "https://",
    ])
    func brokenYouTubeLinks(_ text: String) {
        #expect(YouTubeLink.parse(text) == .invalid)
    }

    @Test(arguments: [
        "https://www.youtube.com/",
        "https://music.youtube.com",
        "https://www.youtube.com/@radiohead",
        "https://www.youtube.com/results?search_query=radiohead",
        "https://music.youtube.com/browse/FEmusic_home",
    ])
    func youTubePagesWeDoNotOpen(_ text: String) {
        #expect(YouTubeLink.parse(text) == .unsupported)
    }

    @Test(arguments: [
        "https://open.spotify.com/track/6rqhFgbbKwnb9MLmUQDhG6",
        "http://example.com/watch?v=jNY_wLukVW0",
        "https://notyoutube.com/watch?v=jNY_wLukVW0",
        "https://youtube.com.evil.example/watch?v=jNY_wLukVW0",
    ])
    func foreignLinks(_ text: String) {
        #expect(YouTubeLink.parse(text) == .foreign)
    }

    /// Не ссылка — обычный поиск по тексту.
    @Test(arguments: [
        "", "   ", "radiohead", "ok computer", "t.A.T.u", "youtube", "youtube music", "jNY_wLukVW0",
        "youtube.com radiohead", "кино звезда по имени солнце", "AC/DC", "ftp://youtube.com/watch?v=jNY_wLukVW0",
        "https:// youtu.be/jNY_wLukVW0",
    ])
    func plainText(_ text: String) {
        #expect(YouTubeLink.parse(text) == nil)
    }
}
