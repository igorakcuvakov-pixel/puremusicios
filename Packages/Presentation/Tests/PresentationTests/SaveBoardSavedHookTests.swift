import Foundation
import Testing
import Core
import Downloader
import Sourcing
@testable import Presentation

/// План 04: распознавание видео начинается после `commitVersion` — доска сообщает «сохранён: кандидат, трек».
@MainActor
struct SaveBoardSavedHookTests {
    @Test func savedHookGetsCandidateAndTrackID() async {
        let fake = FakeDownloads()
        let board = SaveBoard(downloads: fake.downloads)
        var saved: [(String, String)] = []
        board.onSaved = { candidate, trackID in saved.append((candidate.providerID, trackID)) }
        let video = song("v", album: nil)
        board.save(video)
        #expect(await eventually { fake.hasStream("v") })
        fake.send("v", .resolving, .packing)
        try? await Task.sleep(for: .milliseconds(20))
        #expect(saved.isEmpty)
        fake.send("v", .done(trackID: "t9"), finish: true)
        #expect(await eventually { saved.count == 1 })
        #expect(saved.first?.0 == "v" && saved.first?.1 == "t9")
    }

    @Test func failedOrStoppedSaveIsNotReported() async {
        let fake = FakeDownloads()
        let board = SaveBoard(downloads: fake.downloads)
        var saved = 0
        board.onSaved = { _, _ in saved += 1 }
        board.save(song("f"))
        #expect(await eventually { fake.hasStream("f") })
        fake.send("f", .failed(.network), finish: true)
        #expect(await eventually { board.status(of: song("f")) != .active(.queued) })
        try? await Task.sleep(for: .milliseconds(20))
        #expect(saved == 0)
    }
}
