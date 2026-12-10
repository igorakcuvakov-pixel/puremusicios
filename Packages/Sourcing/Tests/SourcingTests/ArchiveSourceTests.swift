import Foundation
import Testing
import Core
@testable import Sourcing

struct ArchiveSourceTests {
    static let known = ["A_Moon_Shaped_Pool", "pckt-single-radiohead-paranoid-android", "in-rainbows-disk-2",
                        "nineinchnails_ghosts_I_IV"]

    /// advancedsearch — по тексту q (как его строит ArchiveQuery); metadata — фикстура или `{}` («нет элемента»).
    static func http() -> FakeHTTP {
        FakeHTTP { url in
            if url.path() == "/advancedsearch.php" {
                let name = switch FakeHTTP.query(url, "q") ?? "" {
                case ArchiveQuery.clause(["radiohead"]): "ia-search-radiohead.json"
                case ArchiveQuery.clause(["radiohead", "true", "love", "waits"]): "ia-search-radiohead-true-love-waits.json"
                default: "ia-search-no-results.json"
                }
                return ((try? SourceFixture.data(name)) ?? Data(), 200)
            }
            guard url.path().hasPrefix("/metadata/") else { return nil }
            let id = url.lastPathComponent
            let name = known.contains(id) ? "ia-metadata-\(id).json" : "ia-metadata-missing.json"
            return ((try? SourceFixture.data(name)) ?? Data(), 200)
        }
    }

    @Test func trackInsideAlbumIsFoundByTheRestOfTheQuery() async throws {
        let http = Self.http()
        let offers = try await ArchiveSource(transport: http.transport).searchOffers("Radiohead true love waits")
        let offer = try #require(offers.first)
        #expect(offers.count == 1)
        #expect(offer.candidate == Candidate(
            provider: .archive, providerID: "A_Moon_Shaped_Pool/A Moon Shaped Pool/11 True Love Waits.flac",
            title: "True Love Waits", artist: "Radiohead", album: "A Moon Shaped Pool", durationSeconds: 286,
            thumbnailURL: URL(string: "https://archive.org/services/img/A_Moon_Shaped_Pool")))
        #expect(offer.saveQuality == SourceQuality(codec: .flac, kbps: 671, lossless: true))
        #expect(offer.streamQuality == SourceQuality(codec: .mp3, kbps: 178))
        #expect(http.urls.filter { $0.path() == "/advancedsearch.php" }.count == 2)
        #expect(http.urls.filter { $0.path().hasPrefix("/metadata/") }.count == 5)
    }

    @Test func artistQueryTakesFirstTracksOfEachItem() async throws {
        let offers = try await ArchiveSource(transport: Self.http().transport).searchOffers("radiohead")
        #expect(offers.map(\.candidate.title) == ["Burn The Witch", "Daydreaming", "Decks Dark", "Paranoid Android"])
        #expect(offers.last?.saveQuality == SourceQuality(codec: .mp3, kbps: 254))
    }

    @Test func unknownWordsGiveNothing() async throws {
        #expect(try await ArchiveSource(transport: Self.http().transport).searchOffers("radiohead zzqxvj").isEmpty)
    }

    @Test func resolveGivesFlacWithoutContentLength() async throws {
        let stream = try await ArchiveSource(transport: Self.http().transport)
            .resolve(providerID: "nineinchnails_ghosts_I_IV/02_Ghosts_I.flac")
        #expect(stream == ResolvedStream(
            url: URL(string: "https://archive.org/download/nineinchnails_ghosts_I_IV/02_Ghosts_I.flac")!,
            source: SourceInfo(codec: .flac, container: .flac, kbps: 617, lossless: true, sampleRate: 0),
            formatID: "flac", contentLength: nil, durationSeconds: 196.25, fileExtension: "flac"))
    }

    @Test func streamIsBestMP3() async throws {
        let stream = try await ArchiveSource(transport: Self.http().transport)
            .playableStream(providerID: "nineinchnails_ghosts_I_IV/02_Ghosts_I.flac")
        #expect(stream == PlayableStream(
            url: URL(string: "https://archive.org/download/nineinchnails_ghosts_I_IV/02_Ghosts_I_320kb.mp3")!,
            durationSeconds: 196.21))
    }

    @Test func missingItemOrFileIsGone() async {
        let source = ArchiveSource(transport: Self.http().transport)
        await #expect(throws: SourceAccessError.gone(.archive)) { _ = try await source.resolve(providerID: "nope/x.flac") }
        await #expect(throws: SourceAccessError.gone(.archive)) {
            _ = try await source.resolve(providerID: "A_Moon_Shaped_Pool/nope.flac")
        }
        await #expect(throws: SourceAccessError.gone(.archive)) { _ = try await source.resolve(providerID: "no-slash") }
    }

    @Test func metadataIsAskedOnce() async throws {
        let http = Self.http()
        let source = ArchiveSource(transport: http.transport)
        let id = "A_Moon_Shaped_Pool/A Moon Shaped Pool/01 Burn The Witch.flac"
        _ = try await source.resolve(providerID: id)
        _ = try await source.playableStream(providerID: id)
        #expect(http.urls.count == 1)
    }
}
