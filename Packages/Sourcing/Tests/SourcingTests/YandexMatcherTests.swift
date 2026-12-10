import Testing
import Core
@testable import Sourcing

/// Трек Яндекса → строка «Песен» YouTube Music (план 09, решение 3).
struct YandexMatcherTests {
    static let blood = YandexTrack(id: "1710811", albumID: "192737", title: "Группа крови", version: nil,
                                   artists: ["Кино"], albumTitle: "Группа крови", year: 1988, durationMs: 285_000,
                                   coverURL: nil)
    static let airbag = YandexTrack(id: "51385674", albumID: "7019257", title: "Airbag", version: "Remastered",
                                    artists: ["Radiohead"], albumTitle: "OK Computer OKNOTOK 1997 2017", year: 2017,
                                    durationMs: 287_000, coverURL: nil)

    func row(_ id: String, _ title: String, _ artist: String, _ seconds: Int?) -> Candidate {
        Candidate(provider: .youtube, providerID: id, title: title, artist: artist, album: nil, durationSeconds: seconds,
                  thumbnailURL: nil)
    }

    @Test func queryIsFirstArtistThenTitle() {
        #expect(YandexMatcher.query(Self.blood) == "Кино Группа крови")
    }

    @Test func sameTitleArtistAndDurationIsAuto() {
        let live = row("live", "Группа крови", "Кино", 315)
        let studio = row("studio", "Группа крови", "Кино", 286)
        #expect(YandexMatcher.verdict(Self.blood, rows: [live, studio]) == .auto(studio))
    }

    @Test func remasterAndCoArtistsStillMatch() {
        let a = row("a", "Airbag (Remastered)", "Radiohead", 287)
        #expect(YandexMatcher.verdict(Self.airbag, rows: [a]) == .auto(a))
        let b = row("b", "Airbag", "Radiohead & Thom Yorke", 289)
        #expect(YandexMatcher.verdict(Self.airbag, rows: [b]) == .auto(b))
    }

    @Test func nearMissesGoToReviewBestFirst() {
        let longer = row("longer", "Группа крови", "Кино", 293)      // 2 + 2 + 1
        let unknown = row("unknown", "Группа крови", "Кино", nil)    // 2 + 2
        let cover = row("cover", "Группа крови", "Би-2", 285)       // 2 + 0 + 2
        let other = row("other", "Кукушка", "Кино", 285)             // 0 + 2 + 2
        let far = row("far", "Группа крови", "Кино", 400)            // 2 + 2 + 0
        #expect(YandexMatcher.verdict(Self.blood, rows: [unknown, cover, other, longer, far])
                == .review([longer, unknown, cover]))
    }

    @Test func unknownYandexDurationIsNeverAuto() {
        var blood = Self.blood
        blood.durationMs = 0
        let studio = row("studio", "Группа крови", "Кино", 286)
        #expect(YandexMatcher.verdict(blood, rows: [studio]) == .review([studio]))
    }

    @Test func strangersAreNotFound() {
        let rows = [row("x", "Группа крови", "Би-2", 340), row("y", "Звезда", "Кино", 225)]
        #expect(YandexMatcher.verdict(Self.blood, rows: rows) == .notFound)
        #expect(YandexMatcher.verdict(Self.blood, rows: []) == .notFound)
    }
}
