import Foundation
import Testing
@testable import Core

struct StoragePathsTests {
    @Test func layoutMatchesSpec() {
        let p = StoragePaths(root: URL(filePath: "/r"))
        #expect(p.musicDir.path(percentEncoded: false) == "/r/Documents/Music")
        #expect(p.databaseURL.path(percentEncoded: false) == "/r/Library/Application Support/library.sqlite")
        #expect(p.coverURL(sha256: "ab").path(percentEncoded: false) == "/r/Library/Application Support/Covers/ab.heic")
        #expect(p.coverThumbURL(sha256: "ab").lastPathComponent == "ab_t.heic")
        #expect(p.playlistCoverURL(id: "pl1").lastPathComponent == "playlist-pl1.jpg")
        #expect(p.stagingDir.path(percentEncoded: false) == "/r/Library/Caches/Staging")
    }

    @Test func relativePathRoundTrip() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "paths-\(UUID().uuidString)")
        let p = StoragePaths(root: root)
        try p.createDirectories()
        let file = p.musicDir.appending(path: "f001.caf")
        try Data([1]).write(to: file)
        #expect(p.relativePath(of: file) == "Music/f001.caf")
        #expect(p.url(forRelativePath: "Music/f001.caf").lastPathComponent == "f001.caf")
        #expect(p.relativePath(of: URL(filePath: "/elsewhere/f.caf")) == nil)
    }

    /// План 19: байты потоков — в Caches/Streams, папка создаётся вместе с остальными.
    @Test(.cleansTemp) func streamsLiveInCaches() throws {
        let root = TempFiles.url("paths")
        let paths = StoragePaths(root: root)
        #expect(paths.streamsDir == paths.caches.appending(path: "Streams"))
        try paths.createDirectories()
        #expect(FileManager.default.fileExists(atPath: paths.streamsDir.path(percentEncoded: false)))
    }
}
