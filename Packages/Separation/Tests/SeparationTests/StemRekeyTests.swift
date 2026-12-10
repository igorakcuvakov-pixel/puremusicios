import Foundation
import Testing
@testable import Separation

/// Стемы переезжают на новый fileVersionID (перепаковка): файлы и дата LRU сохраняются, сбой оставляет всё на месте.
@Suite(.serialized, .cleansTemp)
struct StemRekeyTests {
    func makeCache(_ id: String) throws -> URL {
        let cache = TempFiles.url("rekey")
        let dir = cache.appending(path: id, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("m".utf8).write(to: dir.appending(path: "manifest.json"))
        try Data("s".utf8).write(to: dir.appending(path: "vocals.caf"))
        return cache
    }

    func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) }

    @Test func rekeyMovesTheFilesAndKeepsTheLastUsedDate() throws {
        let cache = try makeCache("old")
        let manifest = cache.appending(path: "old/manifest.json")
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: manifest.path(percentEncoded: false))
        #expect(try StemSeparator.rekey(in: cache, from: "old", to: "new"))
        #expect(!exists(cache.appending(path: "old")))
        #expect(exists(cache.appending(path: "new/vocals.caf")))
        let moved = try cache.appending(path: "new/manifest.json").resourceValues(forKeys: [.contentModificationDateKey])
        #expect(moved.contentModificationDate == date)                    // LRU-порядок не сбился
    }

    @Test func missingSourceOrBusyTargetDoNothing() throws {
        let cache = try makeCache("old")
        #expect(try StemSeparator.rekey(in: cache, from: "absent", to: "new") == false)
        try FileManager.default.createDirectory(at: cache.appending(path: "new"), withIntermediateDirectories: true)
        #expect(try StemSeparator.rekey(in: cache, from: "old", to: "new") == false)
        #expect(exists(cache.appending(path: "old/vocals.caf")))          // свои стемы не тронуты
    }

    @Test func failedMoveLeavesTheStemsUnderTheOldKey() throws {
        let cache = try makeCache("old")
        let path = cache.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path) }
        #expect(throws: (any Error).self) { try Separation.StemSeparator.rekey(in: cache, from: "old", to: "new") }
        #expect(exists(cache.appending(path: "old/vocals.caf")))
        #expect(exists(cache.appending(path: "old/manifest.json")))
        #expect(!exists(cache.appending(path: "new")))
    }

    @Test func invalidKeysAreRejected() throws {
        let cache = try makeCache("old")
        #expect(throws: SeparationError.self) { try StemSeparator.rekey(in: cache, from: "old", to: "../x") }
    }
}
