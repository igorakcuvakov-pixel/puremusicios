import Testing
import Downloader
import Sourcing
@testable import Presentation

@MainActor
final class FinishLog {
    var entries: [String] = []
}

/// Итоги, которые доска отдаёт спискам (план 16): каждый — один раз.
@MainActor
struct SaveBoardFinishTests {
    @Test func everyOutcomeIsReportedOnce() async {
        let fake = FakeDownloads()
        let board = SaveBoard(downloads: fake.downloads)
        let log = FinishLog()
        board.onFinish = { id, outcome in
            let text = switch outcome {
            case .saved(let trackID): "saved \(trackID)"
            case .failed(let failure): "failed \(failure?.rawValue ?? "nil")"
            case .stopped: "stopped"
            }
            log.entries.append("\(id) \(text)")
        }
        for id in ["a", "b", "c", "d"] { board.save(song(id)) }
        #expect(await eventually { ["a", "b", "c", "d"].allSatisfy { fake.hasStream($0) } })
        fake.send("a", .downloading(received: 1, total: 2), .done(trackID: "t1"), finish: true)
        fake.send("b", .failed(.network), finish: true)
        board.stop(song("c"))
        fake.send("c", .cancelled, finish: true)          // после «стопа» — второй раз не сообщается
        fake.send("d", .resolving, finish: true)          // кончился без итога
        #expect(await eventually { log.entries.count == 4 })
        try? await Task.sleep(for: .milliseconds(30))
        #expect(log.entries.sorted() == ["youtube:a saved t1", "youtube:b failed network", "youtube:c stopped",
                                         "youtube:d failed nil"])
    }
}
