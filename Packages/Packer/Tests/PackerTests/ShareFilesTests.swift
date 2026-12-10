import Foundation
import Testing
@testable import Packer

/// Временные файлы «Поделиться» (план 28): своя папка на каждый файл, после листа — удаляется целиком.
@Suite(.cleansTemp)
struct ShareFilesTests {
    private func files() throws -> ShareFiles {
        ShareFiles(caches: try makeTempDir())
    }

    @Test func prepareMakesOwnFolderInsideRoot() throws {
        let files = try files()
        let url = try files.prepare(fileName: "Radiohead — Airbag.m4a")
        #expect(url.lastPathComponent == "Radiohead — Airbag.m4a")
        let folder = url.deletingLastPathComponent()
        #expect(folder.deletingLastPathComponent().standardizedFileURL == files.root.standardizedFileURL)
        var isDirectory: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory) && isDirectory.boolValue)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        let other = try files.prepare(fileName: "Radiohead — Airbag.m4a")
        #expect(other.deletingLastPathComponent() != folder)
    }

    @Test func discardRemovesFileAndItsFolder() throws {
        let files = try files()
        let url = try files.prepare(fileName: "card.png")
        try Data([1, 2, 3]).write(to: url)
        let keep = try files.prepare(fileName: "other.png")
        try Data([4]).write(to: keep)
        files.discard(url)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(!FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path))
        #expect(FileManager.default.fileExists(atPath: keep.path))
    }

    /// Чужой путь (вне Caches/Share) discard не трогает.
    @Test func discardIgnoresForeignPaths() throws {
        let files = try files()
        let foreign = try makeTempDir().appending(path: "keep.caf")
        try Data([9]).write(to: foreign)
        files.discard(foreign)
        #expect(FileManager.default.fileExists(atPath: foreign.path))
    }

    @Test func sweepRemovesEverything() throws {
        let files = try files()
        let a = try files.prepare(fileName: "a.m4a")
        try Data([1]).write(to: a)
        let b = try files.prepare(fileName: "b.png")
        try Data([2]).write(to: b)
        files.sweep()
        #expect(!FileManager.default.fileExists(atPath: files.root.path))
        // После уборки снова можно готовить.
        let c = try files.prepare(fileName: "c.m4a")
        #expect(FileManager.default.fileExists(atPath: c.deletingLastPathComponent().path))
    }

    @Test func safeNames() {
        #expect(ShareFiles.safeName("Radiohead — Airbag") == "Radiohead — Airbag")
        #expect(ShareFiles.safeName("AC/DC — T.N.T.: live") == "AC-DC — T.N.T.- live")
        #expect(ShareFiles.safeName("  .hidden  ") == "hidden")
        #expect(ShareFiles.safeName("   ") == "Трек")
        #expect(ShareFiles.safeName(String(repeating: "я", count: 300)).count == 120)
    }
}
