import Foundation
import Testing
@testable import Sourcing

/// Живая сеть: `PLASTINKA_LIVE=1 swift test --filter LiveLRCLIB`. Гимн «Amazing Grace» — общественное достояние;
/// печатаются только id и число строк.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["PLASTINKA_LIVE"] == "1", "нужна сеть: PLASTINKA_LIVE=1"))
struct LiveLRCLIBTests {
    @Test func hymnHasSyncedLyrics() async throws {
        let record = try await LRCLIB().lyrics(for: LyricsQuery(
            title: "Amazing Grace! How Sweet the Sound", artist: "Lifeway Worship", album: "Top 100 Hymns",
            durationSeconds: 213))
        guard case .synced(let lines) = record.content else {
            Issue.record("нет синхронного текста")
            return
        }
        print("LIVE lrclib: id \(record.lrclibID ?? -1), строк \(lines.count)")
        #expect(lines.count > 10)
    }

    @Test func titleAdditionsStillFindTheHymn() async throws {
        let record = try await LRCLIB().lyrics(for: LyricsQuery(
            title: "Amazing Grace (Live)", artist: "Charlie Daniels & Friends", album: nil, durationSeconds: 235))
        print("LIVE lrclib: id \(record.lrclibID ?? -1), вид \(String(describing: record.content).prefix(12))")
        #expect(record != .notFound)
    }
}
