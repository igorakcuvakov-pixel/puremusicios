import Foundation
import Testing
import Core
@testable import Recognizer

/// Живая сеть: `PLASTINKA_LIVE=1 swift test --filter Live`.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["PLASTINKA_LIVE"] == "1", "нужна сеть: PLASTINKA_LIVE=1"),
       .serialized)
struct LiveMetadataTests {
    @Test func exampleAFromTheRealCatalogs() async throws {
        let r = await MetadataLookup().candidates(title: "Звезда по имени Солнце", artist: "КИНО", seconds: 225)
        print("live: failures \(r.failures), sources \(r.candidates.map(\.source.rawValue))")
        #expect(r.candidates.contains { $0.source == .itunes && Matcher.normalize($0.title) == "звезда по имени солнце" })
        let best = try #require(Matcher.best(of: r.candidates, title: "Звезда по имени Солнце", artist: "КИНО", seconds: 225))
        #expect(best.verdict.isConfident, "сбои: \(r.failures)")
    }

    @Test func coverOptionsFromTheRealCatalogs() async {
        let r = await MetadataLookup().coverOptions(artist: "Кино", album: "Звезда по имени Солнце", title: nil)
        #expect(!r.options.isEmpty, "сбои: \(r.failures)")
    }
}
