import Foundation
import Testing
import Core
import Library
import Recognizer
@testable import Downloader

/// План 07: ступень качества читается на каждую загрузку — смена в «Настройках» действует на следующий трек.
struct StepChoiceTests {
    @Test func importReadsTheStepPerFile() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "step-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(paths: StoragePaths(root: root))
        let suiteName = "step-choice-\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        let importer = ImportQueue(store: store, covers: CoverStore(paths: store.paths),
                                   stepSource: { QualityStep.stored(in: UserDefaults(suiteName: suiteName)!) })
        let dir = root.appending(path: "user", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let first = dir.appending(path: "first.flac")
        let second = dir.appending(path: "second.wav")
        try FileManager.default.copyItem(at: PackerFixture.url("flac-10s.flac"), to: first)
        try FileManager.default.copyItem(at: PackerFixture.url("ref-opus-mono-5s.wav"), to: second)

        guard case .added(let a) = await importer.importFile(first) else { Issue.record("первый не добавлен"); return }
        QualityStep.compact.store(in: UserDefaults(suiteName: suiteName)!)
        guard case .added(let b) = await importer.importFile(second) else { Issue.record("второй не добавлен"); return }

        #expect(try store.trackDetails(id: a)?.kbps == 128)
        #expect(try store.trackDetails(id: b)?.kbps == 96)
        #expect(try store.repackCandidates().map(\.step).sorted { $0!.rawValue < $1!.rawValue } == [.compact, .transparent])
    }
}
