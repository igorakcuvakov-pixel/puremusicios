import Foundation
import Testing

/// Гигиена $TMPDIR: папки `makeTempDir()` живут, пока идёт тест, и удаляются сразу после него.
struct TempFilesTests {
    @Test func tempDirIsRemovedAfterTheTest() async throws {
        let made = TempFiles()
        try await CleansTempTrait().provideScope(for: Test.current!, testCase: Test.Case.current) {
            let dir = try makeTempDir()
            try Data([1, 2, 3]).write(to: dir.appending(path: "out.caf"))
            #expect(FileManager.default.fileExists(atPath: dir.path))
            made.add(dir)
        }
        let dir = try #require(made.all.first)
        #expect(!FileManager.default.fileExists(atPath: dir.path))
    }
}
