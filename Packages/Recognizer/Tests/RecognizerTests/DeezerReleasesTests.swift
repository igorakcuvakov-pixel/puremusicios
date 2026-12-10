import Foundation
import Testing
@testable import Recognizer

/// План 20: точные даты новых релизов из Deezer — на фикстурах, без сети.
struct DeezerReleasesTests {
    func net() -> FakeNet {
        FakeNet([
            "api.deezer.com/search/artist": .fixture("deezer-artist-search"),
            "api.deezer.com/artist/216093/albums": .fixture("deezer-artist-albums"),
        ])
    }

    @Test func parsesArtistAndHisReleasesSkippingBrokenDates() async throws {
        let net = net()
        let releases = try await MetadataLookup(transport: net.transport).deezerReleases(artist: "КИНО")
        #expect(releases.count == 4)
        #expect(releases.first == DeezerRelease(title: "Новая", releaseDate: "2026-11-27", recordType: "single"))
        let paths = net.requests.compactMap { $0.request.url?.path() }
        #expect(paths == ["/search/artist", "/artist/216093/albums"])
        // Без cookie, User-Agent общий.
        #expect(net.requests.allSatisfy { $0.request.value(forHTTPHeaderField: "User-Agent") == "Plastinka" })
        #expect(net.requests.allSatisfy { !$0.request.httpShouldHandleCookies })
    }

    @Test func unknownArtistGivesNoReleasesAndNoSecondRequest() async throws {
        let net = net()
        let releases = try await MetadataLookup(transport: net.transport).deezerReleases(artist: "Аквариум")
        #expect(releases.isEmpty)
        #expect(net.requests.count == 1)
    }

    @Test func deezerErrorBodyIsAFailureNotAnEmptyList() async {
        let net = FakeNet(["api.deezer.com/search/artist": .body(#"{"error":{"type":"Exception","code":4}}"#)])
        await #expect(throws: LookupError.malformed) {
            try await MetadataLookup(transport: net.transport).deezerReleases(artist: "Кино")
        }
    }

    @Test func dateMatchesNormalizedTitleAndYear() throws {
        let data = try FakeNet.fixture("deezer-artist-albums")
        let releases = try MetadataLookup.parseDeezerReleases(data)
        #expect(ReleaseDateMatch.date(title: "НОВАЯ!", year: 2026, in: releases) == "2026-11-27")
        #expect(ReleaseDateMatch.date(title: "Группа Крови", year: 2026, in: releases) == "2026-02-14")
        #expect(ReleaseDateMatch.date(title: "Новая", year: nil, in: releases) == "2026-11-27")
        // ё/е и пунктуация.
        #expect(ReleaseDateMatch.normalized("Ёлка — 2026 (Live)") == ReleaseDateMatch.normalized("елка 2026 live"))
    }

    @Test func noMatchMeansYearOnly() throws {
        let releases = try MetadataLookup.parseDeezerReleases(FakeNet.fixture("deezer-artist-albums"))
        // Название то же, год другой (переиздание) — даты нет.
        #expect(ReleaseDateMatch.date(title: "Звезда по имени Солнце", year: 2026, in: releases) == nil)
        #expect(ReleaseDateMatch.date(title: "Чего нет", year: 2026, in: releases) == nil)
        #expect(ReleaseDateMatch.date(title: "Без даты", year: nil, in: releases) == nil)
        #expect(ReleaseDateMatch.date(title: "", year: nil, in: releases) == nil)
    }
}
