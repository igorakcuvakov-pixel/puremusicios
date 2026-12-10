import Foundation
import Testing
import Core
@testable import Sourcing

struct JamendoTests {
    static let flacOnly = #"{"headers":{"status":"success","code":0},"results":[{"id":"5","name":"Song","duration":200,"#
        + #""artist_name":"A","album_name":"B","audio":"https://prod-1.storage.jamendo.com/?trackid=5&format=mp32","#
        + #""audiodownload":"https://prod-1.storage.jamendo.com/download/track/5/flac/","audiodownload_allowed":true}]}"#

    func jamendo(_ body: @escaping @Sendable () -> Data) -> JamendoSource {
        JamendoSource(clientID: { "abc" }, transport: FakeHTTP { _ in (body(), 200) }.transport)
    }

    @Test func docExampleParses() throws {
        let tracks = try JamendoAPI.parse(SourceFixture.data("jamendo-tracks-doc-example.json"))
        #expect(tracks.count == 2)
        #expect(tracks[0] == JamendoAPI.Track(
            id: "1848357", name: "mañana será tarde", artist: "fankel", album: "mañana será tarde", duration: 272,
            image: URL(string: "https://usercontent.jamendo.com?type=album&id=368084&width=300&trackid=1848357"),
            audio: URL(string: "https://prod-1.storage.jamendo.com/?trackid=1848357&format=mp31&from=app-devsite"),
            download: URL(string: "https://prod-1.storage.jamendo.com/download/track/1848357/mp32/"), downloadAllowed: true))
        #expect(tracks[1].download == nil)
        #expect(!tracks[1].downloadAllowed)
    }

    @Test func onlyAllowedFlacIsSaveable() throws {
        let tracks = try JamendoAPI.parse(SourceFixture.data("jamendo-tracks-doc-example.json"))
        // mp32 не сохраняем: битрейт Jamendo не сообщает (решение плана 06); запрет автора — тем более.
        #expect(tracks.map { JamendoSource.offer($0).saveQuality } == [nil, nil])
        #expect(JamendoSource.offer(tracks[0]).streamQuality == SourceQuality(codec: .mp3, kbps: 0))
        let flac = try #require(try JamendoAPI.parse(Data(Self.flacOnly.utf8)).first)
        #expect(JamendoSource.offer(flac).saveQuality == SourceQuality(codec: .flac, kbps: 0, lossless: true))
        #expect(JamendoSource.offer(flac).candidate == Candidate(provider: .jamendo, providerID: "5", title: "Song",
                                                                 artist: "A", album: "B", durationSeconds: 200,
                                                                 thumbnailURL: nil))
    }

    @Test func invalidKeyIsRejected() {
        #expect(throws: SourceAccessError.rejected(.jamendo, "ключ не подошёл")) {
            _ = try JamendoAPI.parse(SourceFixture.data("jamendo-invalid-client.json"))
        }
    }

    @Test func withoutKeyNothingIsAsked() async {
        let http = FakeHTTP { _ in nil }
        await #expect(throws: SourceAccessError.notConfigured(.jamendo)) {
            _ = try await JamendoSource(clientID: { nil }, transport: http.transport).searchOffers("lofi")
        }
        #expect(http.urls.isEmpty)
    }

    @Test func searchURLAsksForFlacDownloads() {
        let url = JamendoAPI.searchURL("кино", clientID: "abc")
        #expect(url.host() == "api.jamendo.com")
        #expect(FakeHTTP.query(url, "client_id") == "abc")
        #expect(FakeHTTP.query(url, "audiodlformat") == "flac")
        #expect(FakeHTTP.query(url, "audioformat") == "mp32")
        #expect(FakeHTTP.query(url, "search") == "кино")
        #expect(FakeHTTP.query(url, "format") == "json")
        #expect(FakeHTTP.query(url, "limit") == "10")
    }

    @Test func resolveRefusesWhatAuthorDidNotAllow() async {
        let source = jamendo { (try? SourceFixture.data("jamendo-tracks-doc-example.json")) ?? Data() }
        await #expect(throws: SourceAccessError.downloadNotAllowed(.jamendo)) { _ = try await source.resolve(providerID: "1880336") }
        await #expect(throws: SourceAccessError.downloadNotAllowed(.jamendo)) { _ = try await source.resolve(providerID: "1848357") }
        await #expect(throws: SourceAccessError.gone(.jamendo)) { _ = try await source.resolve(providerID: "999") }
    }

    @Test func resolveGivesFlacWhenAllowed() async throws {
        let stream = try await jamendo { Data(Self.flacOnly.utf8) }.resolve(providerID: "5")
        #expect(stream == ResolvedStream(
            url: URL(string: "https://prod-1.storage.jamendo.com/download/track/5/flac/")!,
            source: SourceInfo(codec: .flac, container: .flac, kbps: 0, lossless: true, sampleRate: 0),
            formatID: "flac", contentLength: nil, durationSeconds: nil, fileExtension: "flac"))
    }

    @Test func streamUsesAudioURL() async throws {
        let stream = try await jamendo { Data(Self.flacOnly.utf8) }.playableStream(providerID: "5")
        #expect(stream == PlayableStream(url: URL(string: "https://prod-1.storage.jamendo.com/?trackid=5&format=mp32")!,
                                         durationSeconds: 200))
    }

    @Test func networkErrorDropsTheURLWithKey() async {
        let source = JamendoSource(clientID: { "secret-key" }, transport: { request in
            throw URLError(.timedOut, userInfo: [NSURLErrorFailingURLErrorKey: request.url!])
        })
        do {
            _ = try await source.searchOffers("x")
            Issue.record("ожидали ошибку")
        } catch let error as URLError {
            #expect(error.code == .timedOut)
            #expect(!String(reflecting: error).contains("secret-key"))
        } catch {
            Issue.record("не та ошибка: \(error)")
        }
    }

    @Test func keyCheck() async {
        let bad = FakeHTTP { _ in ((try? SourceFixture.data("jamendo-invalid-client.json")) ?? Data(), 200) }
        let good = FakeHTTP { _ in ((try? SourceFixture.data("jamendo-tracks-doc-example.json")) ?? Data(), 200) }
        let down = FakeHTTP { _ in (Data(), 503) }
        #expect(await JamendoSource.check(clientID: "bad", transport: bad.transport) == .rejected)
        #expect(await JamendoSource.check(clientID: "good", transport: good.transport) == .works)
        #expect(await JamendoSource.check(clientID: "good", transport: down.transport)
                == .failed(.badResponse(.jamendo, "HTTP 503")))
    }
}
