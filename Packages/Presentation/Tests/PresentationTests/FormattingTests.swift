import Foundation
import Testing
import Core
import Downloader
import Sourcing
@testable import Presentation

let kino = Candidate(provider: .youtube, providerID: "xK3pQ9mZ2aB", title: "Звезда по имени Солнце",
                     artist: "Кино", album: "Звезда по имени Солнце", durationSeconds: 225, thumbnailURL: nil)

struct FormattingTests {
    @Test func durations() {
        #expect(Formatting.duration(225) == "3:45")
        #expect(Formatting.duration(59) == "0:59")
        #expect(Formatting.duration(3_723) == "1:02:03")
    }

    @Test func qualityLabelMatchesExampleA() {
        #expect(Formatting.quality(codec: .opus, kbps: 137, sizeBytes: 3_876_625) == "Opus 137 · 3,9 МБ")
        #expect(Formatting.quality(codec: .aac, kbps: 129, sizeBytes: 3_640_000) == "AAC 129 · 3,6 МБ")
    }

    /// «О приложении»: занятое место. Десятичные единицы, запятая; до 10 МБ — с десятыми, от 1 ГБ — гигабайты.
    @Test func storageSize() {
        #expect(Formatting.storage(bytes: 0) == "0 МБ")
        #expect(Formatting.storage(bytes: 3_876_625) == "3,9 МБ")
        #expect(Formatting.storage(bytes: 45_600_000) == "46 МБ")
        #expect(Formatting.storage(bytes: 999_400_000) == "999 МБ")
        #expect(Formatting.storage(bytes: 1_000_000_000) == "1,0 ГБ")
        #expect(Formatting.storage(bytes: 12_340_000_000) == "12,3 ГБ")
    }

    @Test func searchSubtitle() {
        #expect(Formatting.subtitle(kino) == "Кино · Звезда по имени Солнце · 3:45")
        var noAlbum = kino
        noAlbum.album = nil
        #expect(Formatting.subtitle(noAlbum) == "Кино · 3:45")
    }

    @Test func downloadStages() {
        #expect(Formatting.stage(.downloading(received: 450, total: 1_000)) == "скачиваю 45 %")
        #expect(Formatting.stage(.downloading(received: 450, total: nil)) == "скачиваю")
        #expect(Formatting.stage(.packing) == "упаковываю")
        #expect(Formatting.stage(.failed(.noSpace)) == "Не хватает места на iPhone")
    }

    @Test func hexColors() throws {
        let c = try #require(Formatting.rgb(hex: "#6b2f17"))
        #expect(c.red == 107.0 / 255 && c.green == 47.0 / 255 && c.blue == 23.0 / 255)
        #expect(Formatting.rgb(hex: "zzz") == nil)
    }
}
