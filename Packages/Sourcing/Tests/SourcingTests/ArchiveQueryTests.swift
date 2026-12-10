import Foundation
import Testing
@testable import Sourcing

struct ArchiveQueryTests {
    @Test func attemptsAreAllWordsThenFirstWord() {
        #expect(ArchiveQuery.attempts("Radiohead — True Love Waits!") == [
            "(title:radiohead OR creator:radiohead) AND (title:true OR creator:true) AND (title:love OR creator:love) "
                + "AND (title:waits OR creator:waits) AND mediatype:(audio)",
            "(title:radiohead OR creator:radiohead) AND mediatype:(audio)",
        ])
        #expect(ArchiveQuery.attempts("radiohead") == ["(title:radiohead OR creator:radiohead) AND mediatype:(audio)"])
        #expect(ArchiveQuery.attempts("  — ").isEmpty)
    }

    @Test func attemptMatchesCapturedQuery() throws {
        let root = try #require(JSONSerialization.jsonObject(
            with: SourceFixture.data("ia-search-radiohead-true-love-waits.json")) as? [String: Any])
        let params = try #require((root["responseHeader"] as? [String: Any])?["params"] as? [String: Any])
        #expect(params["qin"] as? String == ArchiveQuery.attempts("radiohead true love waits").first)
    }

    @Test func searchURLAsksForFieldsAsJSON() {
        let url = ArchiveQuery.searchURL("x")
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(url.host() == "archive.org")
        #expect(items.filter { $0.name == "fl[]" }.compactMap(\.value) == ["identifier", "title", "creator", "year", "format"])
        #expect(items.contains(URLQueryItem(name: "output", value: "json")))
        #expect(items.contains(URLQueryItem(name: "rows", value: "8")))
        #expect(items.contains(URLQueryItem(name: "q", value: "x")))
    }

    @Test func docsKeepOrderAndKnowUsableAudio() throws {
        let docs = try ArchiveQuery.parseDocs(SourceFixture.data("ia-search-radiohead.json"))
        #expect(docs.count == 8)
        #expect(docs.filter(\.hasUsableAudio).map(\.identifier) == [
            "pckt-single-radiohead-exit-music-for-a-film", "A_Moon_Shaped_Pool", "pckt-single-radiohead-paranoid-android",
            "down-is-the-new-up-radiohead", "A63_20190611153845793", "aq2t6ubexelyfztv3n2t1dmncslwarfhzk6qerbi",
        ])
        #expect(try ArchiveQuery.parseDocs(SourceFixture.data("ia-search-no-results.json")).isEmpty)
    }

    @Test func brokenSearchAnswerIsBadResponse() {
        #expect(throws: SourceAccessError.badResponse(.archive, "выдача поиска не разобралась")) {
            _ = try ArchiveQuery.parseDocs(Data("{}".utf8))
        }
    }

    @Test func linksArePercentEncoded() {
        #expect(ArchiveQuery.downloadURL(identifier: "A_Moon_Shaped_Pool", file: "A Moon Shaped Pool/01 Burn The Witch.flac")
            .absoluteString == "https://archive.org/download/A_Moon_Shaped_Pool/A%20Moon%20Shaped%20Pool/01%20Burn%20The%20Witch.flac")
        #expect(ArchiveQuery.thumbnailURL("A_Moon_Shaped_Pool").absoluteString
                == "https://archive.org/services/img/A_Moon_Shaped_Pool")
        #expect(ArchiveQuery.metadataURL("A_Moon_Shaped_Pool").absoluteString == "https://archive.org/metadata/A_Moon_Shaped_Pool")
    }
}
