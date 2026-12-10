import Foundation
import Testing
@testable import Sourcing

/// Живая сеть: `PLASTINKA_LIVE=1 swift test --filter LiveRadioTests`. Второй тест отвечает на открытый вопрос
/// плана 14 (решение 2): есть ли у канала кнопка «Радио» (startRadioButton → RDEM…) и есть ли у неё волна.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["PLASTINKA_LIVE"] == "1", "нужна сеть: PLASTINKA_LIVE=1"))
struct LiveRadioTests {
    @Test func trackWaveHasRowsAndANextPage() async throws {
        let searcher = InnerTubeSearch()
        let page = try await searcher.radio(.video(RadioTests.airbag))
        #expect(page.tracks.count >= 20)
        #expect(page.tracks.first?.providerID == RadioTests.airbag)
        let more = try await searcher.radioMore(try #require(page.continuation))
        #expect(more.tracks.count >= 10)
    }

    @Test func artistRadioPlaylistHasAWave() async throws {
        let page = try await InnerTubeSearch().artistPage(browseID: ArtistTests.radiohead).page
        let radio = try #require(page.radioPlaylistID,
                                 "в шапке нет startRadioButton — радио исполнителя пойдёт от первого трека «Популярного»")
        #expect(radio.hasPrefix("RD"))
        let wave = try await InnerTubeSearch().radio(.playlist(radio))
        #expect(wave.tracks.count >= 10)
    }
}
