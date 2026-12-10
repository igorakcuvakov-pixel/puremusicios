import Foundation
import Testing
import Core
@testable import Recognizer

struct MetadataLookupTests {
    static func lookup(_ net: FakeNet, deadline: Duration = .seconds(6),
                       limiter: RateLimiter = RateLimiter(interval: .milliseconds(1))) -> MetadataLookup {
        MetadataLookup(transport: net.transport, limiter: limiter, deadline: deadline)
    }

    @Test func parsesITunesSongs() throws {
        let c = try MetadataLookup.parseITunesSongs(FakeNet.fixture("itunes-song"))
        #expect(c.count == 3)
        let first = try #require(c.first)
        #expect(first.source == .itunes && first.title == "Звезда по имени Солнце" && first.artist == "Kino")
        #expect(first.album == "Звезда по имени Солнце" && first.year == 1988 && first.durationSeconds == 226)
        #expect(first.coverURL?.absoluteString.hasSuffix("/3000x3000bb.jpg") == true)
        #expect(first.coverPreviewURL?.absoluteString.hasSuffix("/300x300bb.jpg") == true)
    }

    @Test func parsesMusicBrainzPreferringTheOfficialAlbum() throws {
        let c = try MetadataLookup.parseMusicBrainzRecordings(FakeNet.fixture("musicbrainz-recording"))
        #expect(c.count == 2)
        let first = try #require(c.first)
        #expect(first.source == .musicbrainz && first.title == "Звезда по имени Солнце" && first.artist == "Кино")
        // сборник «Полное собрание…» и переиздание 2020 проигрывают оригинальному альбому
        #expect(first.album == "Звезда по имени Солнце" && first.year == 1989 && first.durationSeconds == 226)
        #expect(first.coverURL?.absoluteString
                == "https://coverartarchive.org/release-group/dc09a068-cac5-3b2e-8ca3-cb6b230237cb/front-1200")
        #expect(first.coverPreviewURL?.absoluteString.hasSuffix("/front-250") == true)
        #expect(c[1].album == "Легенда" && c[1].durationSeconds == 204)
    }

    @Test func joinsMusicBrainzArtistCredit() throws {
        let json = #"{"recordings":[{"title":"Song","length":1000,"artist-credit":[{"name":"A","joinphrase":" feat. "},{"name":"B"}],"releases":[]}]}"#
        let c = try MetadataLookup.parseMusicBrainzRecordings(Data(json.utf8))
        #expect(c.first?.artist == "A feat. B" && c.first?.album == nil && c.first?.coverURL == nil)
    }

    @Test func parsesDeezer() throws {
        let c = try MetadataLookup.parseDeezerTracks(FakeNet.fixture("deezer-track"))
        #expect(c.count == 2)
        let first = try #require(c.first)
        #expect(first.source == .deezer && first.title == "Звезда по имени Солнце" && first.artist == "Кино")
        #expect(first.album == "Звезда по имени Солнце" && first.year == nil && first.durationSeconds == 225)
        #expect(first.coverURL?.absoluteString.contains("1000x1000") == true)
        #expect(first.coverPreviewURL?.absoluteString.contains("250x250") == true)
    }

    @Test func deezerErrorBodyIsAFailure() {
        #expect(throws: LookupError.self) {
            try MetadataLookup.parseDeezerTracks(Data(#"{"error":{"type":"Exception","message":"Quota limit exceeded","code":4}}"#.utf8))
        }
    }

    @Test func exampleAGathersAllThreeAndMatcherPicksAConfidentOne() async throws {
        let r = await Self.lookup(FakeNet.exampleA()).candidates(title: "Звезда по имени Солнце", artist: "КИНО", seconds: 225)
        #expect(r.failures.isEmpty)
        #expect(Set(r.candidates.map(\.source)) == [.itunes, .musicbrainz, .deezer])
        #expect(r.candidates.count == 7)
        let best = try #require(Matcher.best(of: r.candidates, title: "Звезда по имени Солнце", artist: "КИНО", seconds: 225))
        #expect(best.verdict.isConfident && best.candidate.durationSeconds == 225 && best.candidate.source == .deezer)
    }

    @Test func oneServiceDownDoesNotSinkTheOthers() async {
        let net = FakeNet.exampleA()
        net.set("musicbrainz.org/ws/2/recording", .status(503))
        let r = await Self.lookup(net).candidates(title: "Звезда по имени Солнце", artist: "Кино", seconds: 225)
        #expect(r.failures == [.musicbrainz: "HTTP 503"])
        #expect(Set(r.candidates.map(\.source)) == [.itunes, .deezer])
        #expect(r.failureNote == nil)
    }

    @Test func allThreeDownIsNoNetworkNotNothingFound() async {
        let net = FakeNet([
            "itunes.apple.com": .fail(.notConnectedToInternet),
            "musicbrainz.org": .fail(.notConnectedToInternet),
            "api.deezer.com": .fail(.networkConnectionLost),
        ])
        let r = await Self.lookup(net).candidates(title: "Звезда по имени Солнце", artist: "Кино", seconds: 225)
        #expect(r.candidates.isEmpty && r.failures.count == 3)
        #expect(r.failures.values.allSatisfy { $0 == "нет сети" })
        #expect(r.failureNote == "Не нашлось: нет сети")
    }

    @Test func allThreeDownForOtherReasonsSaysWhy() async {
        let net = FakeNet([
            "itunes.apple.com": .status(500),
            "musicbrainz.org": .status(503),
            "api.deezer.com": .fail(.notConnectedToInternet),
        ])
        let r = await Self.lookup(net).candidates(title: "x", artist: "y", seconds: 1)
        #expect(r.failureNote == "Не нашлось: сервисы не ответили (HTTP 500, HTTP 503, нет сети)")
    }

    @Test func slowServiceIsCutAtTheDeadline() async {
        let net = FakeNet.exampleA()
        net.set("api.deezer.com/search", .hang)
        let started = ContinuousClock.now
        let r = await Self.lookup(net, deadline: .milliseconds(200)).candidates(title: "Звезда по имени Солнце",
                                                                                  artist: "Кино", seconds: 225)
        #expect(ContinuousClock.now - started < .seconds(5))
        #expect(r.failures == [.deezer: "слишком долго"])
        #expect(!r.candidates.isEmpty)
    }

    @Test func requestsCarryNoCookiesAndAGenericAgent() async throws {
        let net = FakeNet.exampleA()
        _ = await Self.lookup(net).candidates(title: "Звезда по имени Солнце", artist: "Кино", seconds: 225)
        #expect(net.requests.count == 3)
        for logged in net.requests {
            #expect(!logged.request.httpShouldHandleCookies)
            // MusicBrainz требует вид «приложение/версия»: «Plastinka/1.0», остальным — «Plastinka»
            let agent = logged.request.url?.host() == "musicbrainz.org" ? "Plastinka/1.0" : "Plastinka"
            #expect(logged.request.value(forHTTPHeaderField: "User-Agent") == agent)
            #expect(logged.request.value(forHTTPHeaderField: "Cookie") == nil)
        }
        let mb = try #require(net.requests(host: "musicbrainz.org").first?.request.url)
        let query = URLComponents(url: mb, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "query" }?.value
        #expect(query == #"recording:"Звезда по имени Солнце" AND artist:"Кино""#)
        let itunes = try #require(net.requests(host: "itunes.apple.com").first?.request.url)
        let term = URLComponents(url: itunes, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "term" }?.value
        #expect(term == "Кино Звезда по имени Солнце")
        let deezer = try #require(net.requests(host: "api.deezer.com").first?.request.url)
        let q = URLComponents(url: deezer, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value
        #expect(q == #"artist:"Кино" track:"Звезда по имени Солнце""#)
    }

    @Test func withoutArtistOnlyTheTitleIsSearched() async throws {
        let net = FakeNet.exampleA()
        _ = await Self.lookup(net).candidates(title: "Звезда \"по\" имени+Солнце", artist: nil, seconds: nil)
        let mb = try #require(net.requests(host: "musicbrainz.org").first?.request.url)
        let query = URLComponents(url: mb, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "query" }?.value
        #expect(query == #"recording:"Звезда \"по\" имени+Солнце""#)
        // «+» в term — буквальный плюс, а не пробел
        let itunes = try #require(net.requests(host: "itunes.apple.com").first?.request.url)
        #expect(itunes.absoluteString.contains("%2B"))
    }

    @Test func coverOptionsForAnAlbumComeFromAllThree() async throws {
        let net = FakeNet.exampleA()
        let r = await Self.lookup(net).coverOptions(artist: "Кино", album: "Звезда по имени Солнце", title: "Звезда по имени Солнце")
        #expect(r.failures.isEmpty)
        // равное сходство — порядок сервисов; чужой сингл «Campfire Stalker» — в конце
        #expect(r.options.map(\.source) == [.itunes, .musicbrainz, .deezer, .itunes])
        let caa = try #require(r.options.first { $0.source == .musicbrainz })
        #expect(caa.fullURL.absoluteString == "https://coverartarchive.org/release-group/dc09a068-cac5-3b2e-8ca3-cb6b230237cb/front-1200")
        #expect(caa.previewURL.absoluteString.hasSuffix("/front-250"))
        #expect(r.options[0].fullURL.absoluteString.hasSuffix("/3000x3000bb.jpg"))
        #expect(r.options[0].caption == "Звезда по имени Солнце · Kino")
    }

    @Test func coverArtArchiveWithoutArtGivesNoOption() async {
        let net = FakeNet.exampleA()
        net.set("coverartarchive.org", .status(404))
        let r = await Self.lookup(net).coverOptions(artist: "Кино", album: "Звезда по имени Солнце", title: nil)
        #expect(!r.options.contains { $0.source == .musicbrainz })
        #expect(r.failures.isEmpty)   // 404 у CAA — «обложки нет», а не сбой
    }

    @Test func coverOptionsWithoutAlbumUseSongCoversDeduplicated() async {
        let net = FakeNet.exampleA()
        let r = await Self.lookup(net).coverOptions(artist: "Кино", album: nil, title: "Звезда по имени Солнце")
        let urls = r.options.map(\.fullURL)
        #expect(Set(urls).count == urls.count)
        #expect(Set(r.options.map(\.source)) == [.itunes, .deezer, .musicbrainz])
    }

    @Test func coverOptionsOfflineSayNoNetwork() async {
        let net = FakeNet([
            "itunes.apple.com": .fail(.notConnectedToInternet),
            "musicbrainz.org": .fail(.notConnectedToInternet),
            "api.deezer.com": .fail(.notConnectedToInternet),
        ])
        let r = await Self.lookup(net).coverOptions(artist: "Кино", album: "Звезда по имени Солнце", title: nil)
        #expect(r.options.isEmpty && r.failureNote == "Не нашлось: нет сети")
    }

    @Test func musicBrainzRequestsAreSpacedByTheLimiter() async {
        let net = FakeNet.exampleA()
        let lookup = Self.lookup(net, limiter: RateLimiter(interval: .milliseconds(80)))
        let started = ContinuousClock.now
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<3 {
                group.addTask { _ = await lookup.candidates(title: "Звезда по имени Солнце", artist: "Кино", seconds: 225) }
            }
        }
        // сон не просыпается раньше срока: i-й запрос — не раньше i интервалов от старта
        let times = net.requests(host: "musicbrainz.org").map(\.at).sorted()
        #expect(times.count == 3)
        for (i, t) in times.enumerated() { #expect(t - started >= .milliseconds(80) * i) }
    }

    @Test func musicBrainzBusyIsRetriedOnceThroughTheLimiter() async {
        let net = FakeNet.exampleA()
        net.set("musicbrainz.org/ws/2/recording", .status(503))
        let r = await Self.lookup(net).candidates(title: "Звезда по имени Солнце", artist: "Кино", seconds: 225)
        #expect(net.requests(host: "musicbrainz.org").count == 2)
        #expect(r.failures == [.musicbrainz: "HTTP 503"])
        #expect(net.requests(host: "itunes.apple.com").count == 1)   // остальные не повторяем
    }
}

struct RateLimiterTests {
    @Test func threeWaitsTakeTwoIntervals() async throws {
        let limiter = RateLimiter(interval: .milliseconds(50))
        let started = ContinuousClock.now
        for _ in 0..<3 { try await limiter.wait() }
        #expect(ContinuousClock.now - started >= .milliseconds(100))
    }
}

struct CoverDownloadTests {
    @Test func downloadsWithoutCookiesWithAGenericAgent() async throws {
        let net = FakeNet(["img.test": .body("JPEG")])
        let data = try await MetadataLookup(transport: net.transport).image(URL(string: "https://img.test/a.jpg")!)
        #expect(data == Data("JPEG".utf8))
        let request = try #require(net.requests.first?.request)
        #expect(!request.httpShouldHandleCookies && request.value(forHTTPHeaderField: "User-Agent") == "Plastinka")
        #expect(request.value(forHTTPHeaderField: "Accept") == nil)   // картинка, а не JSON
    }

    @Test func notFoundIsAnHTTPError() async {
        let net = FakeNet(["img.test": .status(404)])
        await #expect(throws: LookupError.http(404)) {
            try await MetadataLookup(transport: net.transport).image(URL(string: "https://img.test/a.jpg")!)
        }
        #expect(MetadataLookup.describe(LookupError.http(404)) == "HTTP 404")
        #expect(MetadataLookup.describe(URLError(.notConnectedToInternet)) == "нет сети")
    }
}
