import Foundation
import Testing
@testable import Sourcing

struct SourceAliasesTests {
    func file() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "aliases-\(UUID().uuidString)/source-aliases.json")
    }

    @Test func aliasesSurviveRestart() {
        let url = file()
        SourceAliases(file: url).set("youtube:yt1", to: "archive:AMSP/11.flac")
        #expect(SourceAliases(file: url).target(of: "youtube:yt1") == "archive:AMSP/11.flac")
    }

    @Test func expandAddsRowsOfSavedTracks() {
        let aliases = SourceAliases(file: file())
        aliases.set("youtube:yt1", to: "archive:x")
        aliases.set("youtube:yt2", to: "archive:gone")
        #expect(aliases.expand(["archive:x", "youtube:z"]) == ["archive:x", "youtube:z", "youtube:yt1"])
        #expect(aliases.anchors(of: "archive:x") == ["youtube:yt1"])
        aliases.remove("youtube:yt1")
        #expect(aliases.target(of: "youtube:yt1") == nil)
    }

    @Test func brokenFileStartsEmpty() throws {
        let url = file()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: url)
        #expect(SourceAliases(file: url).target(of: "a") == nil)
    }
}
