import Foundation
import Testing
import Core
@testable import Sourcing

/// Живой SoundCloud (план 30): `PLASTINKA_LIVE=1 swift test --filter LiveSoundCloud` — ТОЛЬКО с фильтром: голый
/// `PLASTINKA_LIVE=1` позвал бы живые тесты YouTube, а в YouTube с этого Mac ходить нельзя. Запросы: страница и
/// 1–2 скрипта (ключ), поиск, карточка, ссылка, плейлист — без загрузки звука (её проверяет Downloader).
@Suite(.enabled(if: ProcessInfo.processInfo.environment["PLASTINKA_LIVE"] == "1", "нужна сеть: PLASTINKA_LIVE=1"))
struct LiveSoundCloudTests {
    @Test func keySearchAndResolveWithoutPreviews() async throws {
        let source = SoundCloudSource()
        let offers = try await source.searchOffers("daft punk one more time")
        for offer in offers.prefix(5) {
            print("LIVE soundcloud: \(offer.candidate.providerID) «\(offer.candidate.title)» "
                  + "\(offer.candidate.artist ?? "—") \(offer.candidate.durationSeconds ?? 0) с "
                  + "\(offer.saveQuality?.label ?? "—")")
        }
        #expect(!offers.isEmpty)
        // Ни одного отрывка: у всех строк длительность — полная (официальные SNIP по 30 с отброшены).
        #expect(offers.allSatisfy { ($0.candidate.durationSeconds ?? 0) > 60 })
        let first = try #require(offers.first)
        let stream = try await source.resolve(providerID: first.candidate.providerID)
        print("LIVE soundcloud resolve: \(stream.formatID) \(stream.source.codec.rawValue) \(stream.source.kbps) "
              + "parts=\(stream.parts?.count ?? 0) dur=\(stream.durationSeconds ?? 0)")
        #expect(stream.durationSeconds.map { abs($0 - Double(first.candidate.durationSeconds ?? 0)) < 1 } == true)
        if stream.parts != nil {
            #expect(stream.fileExtension == "m4a" || stream.fileExtension == "mp3" || stream.fileExtension == "ogg")
        }
    }
}
