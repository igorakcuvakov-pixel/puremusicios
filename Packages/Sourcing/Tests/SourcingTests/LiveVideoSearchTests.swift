import Foundation
import Testing
@testable import Sourcing

/// Живая сеть: `PLASTINKA_LIVE=1 swift test --filter LiveVideoSearchTests`.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["PLASTINKA_LIVE"] == "1", "нужна сеть: PLASTINKA_LIVE=1"))
struct LiveVideoSearchTests {
    @Test func findsLiveCreep() async throws {
        let videos = try await YouTubeSource().videos("radiohead creep live")
        for v in videos.prefix(5) {
            print("LIVE videos: \(v.providerID) «\(v.title)» — \(v.artist ?? "?") · \(v.durationSeconds ?? -1) с")
        }
        #expect(videos.count >= 10)
        #expect(videos.allSatisfy { $0.providerID.count == 11 && ($0.durationSeconds ?? 0) > 0 && $0.thumbnailURL != nil })
        #expect(videos.contains { $0.title.localizedCaseInsensitiveContains("creep") })
    }
}
