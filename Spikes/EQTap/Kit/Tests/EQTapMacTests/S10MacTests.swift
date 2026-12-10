import Foundation
import Testing
@testable import EQTapKit

/// Спайк S10 на macOS: замеры, а не проверки. Вердикты PASS/FAIL — в строках S10RESULT.
@MainActor
@Suite(.serialized)
struct S10MacTests {
    @Test(.timeLimit(.minutes(6))) func all() async throws {
        let lines = await S10.runAll()
        S10Report.emit(lines)
        let url = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: ".build/s10-results-macos.json")
        try S10Report.write(lines, platform: "macOS", to: url)
        #expect(!lines.isEmpty)
        #expect(!lines.contains { $0.metric == "error" })
    }
}
