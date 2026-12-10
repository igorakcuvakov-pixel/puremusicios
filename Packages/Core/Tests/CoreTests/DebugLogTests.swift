import Foundation
import Testing
@testable import Core

struct DebugLogTests {
    private func tempPaths() -> StoragePaths {
        StoragePaths(root: FileManager.default.temporaryDirectory.appending(path: "dbg-\(UUID().uuidString)"))
    }

    @Test func appendsOneTimestampedLinePerEvent() throws {
        let paths = tempPaths()
        DebugLog.append("первое", paths: paths)
        DebugLog.append("второе\nс переносом", paths: paths)
        let text = try String(contentsOf: DebugLog.fileURL(paths: paths), encoding: .utf8)
        let lines = text.split(separator: "\n").map(String.init)
        #expect(lines.count == 2)
        #expect(lines[0].hasSuffix(" первое"))
        #expect(lines[1].hasSuffix(" второе с переносом"))
        // ISO-8601 UTC: 2026-12-06T10:11:12Z
        #expect(lines[0].range(of: #"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ "#, options: .regularExpression) != nil)
        #expect(DebugLog.fileURL(paths: paths).path(percentEncoded: false).hasSuffix("Documents/Logs/debug.log"))
    }

    @Test func overflowDropsOldestHalfAndKeepsNewest() throws {
        let paths = tempPaths()
        let filler = String(repeating: "x", count: 1_000)
        for i in 0..<700 { DebugLog.append("n\(i) \(filler)", paths: paths) }
        let url = DebugLog.fileURL(paths: paths)
        let size = try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))[.size] as! Int
        #expect(size <= DebugLog.maxBytes)
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.contains("n699 "))
        #expect(!text.contains("n0 "))
        #expect(text.hasPrefix("20"))   // обрезка по границе строки, обрубка не торчит
    }

    @Test func failureToWriteIsSilent() throws {
        // Documents лежит внутри обычного файла: каталог Logs создать нельзя. Не должно бросить и падать.
        let blocker = FileManager.default.temporaryDirectory.appending(path: "blk-\(UUID().uuidString)")
        try Data([1]).write(to: blocker)
        let paths = StoragePaths(documents: blocker, applicationSupport: blocker, caches: blocker)
        DebugLog.append("в никуда", paths: paths)
    }
}
