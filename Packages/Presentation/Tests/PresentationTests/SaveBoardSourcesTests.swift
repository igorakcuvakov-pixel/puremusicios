import Foundation
import Testing
import Core
import Downloader
import Sourcing
@testable import Presentation

/// Доска сохранений у тихого выбора источника (план 06): причина сбоя — словами очереди, с именем источника.
@MainActor
struct SaveBoardSourcesTests {
    @Test func failureIsDescribedByTheDownloads() async {
        let fake = FakeDownloads()
        var downloads = fake.downloads
        downloads.describe = { _, failure in failure.messageRU(provider: .archive) }
        let board = SaveBoard(downloads: downloads)
        let a = song("a")
        board.save(a)
        #expect(await eventually { fake.hasStream("a") })
        fake.send("a", .resolving, .failed(.network), finish: true)
        #expect(await eventually { board.status(of: a) == .failed("Internet Archive не отвечает — проверь сеть") })
    }

    @Test func plainQueueKeepsTheYouTubeWords() {
        #expect(SaveStatus(.failed(.network)) == .failed("YouTube не отвечает — проверь сеть или VPN"))
        #expect(SaveStatus(.failed(.network), describe: { $0.messageRU(provider: .jamendo) })
                == .failed("Jamendo не отвечает — проверь сеть"))
    }
}
