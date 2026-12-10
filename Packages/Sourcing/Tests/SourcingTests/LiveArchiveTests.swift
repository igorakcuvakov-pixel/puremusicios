import Foundation
import Testing
@testable import Sourcing

/// Живая сеть: `PLASTINKA_LIVE=1 swift test --filter LiveArchive`.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["PLASTINKA_LIVE"] == "1", "нужна сеть: PLASTINKA_LIVE=1"))
struct LiveArchiveTests {
    /// Альбом находится попыткой «все слова» (название элемента) — это от порядка выдачи Archive не зависит.
    @Test func findsMoonShapedPoolFlacAndItIsThere() async throws {
        let source = ArchiveSource()
        let offers = try await source.searchOffers("radiohead moon shaped pool")
        for offer in offers {
            print("LIVE archive: \(offer.candidate.providerID) «\(offer.candidate.title)» "
                  + "\(offer.saveQuality?.label ?? "—") / \(offer.streamQuality?.label ?? "—")")
        }
        let flac = try #require(offers.first { $0.saveQuality?.lossless == true })
        let stream = try await source.resolve(providerID: flac.candidate.providerID)
        var request = URLRequest(url: stream.url)
        request.httpMethod = "HEAD"
        let (_, response) = try await URLSession.shared.data(for: request)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(stream.contentLength == nil)
    }

    /// Трек внутри альбома находится, только если альбом попал в первые 8 элементов попытки «артист». Порядок
    /// выдачи Archive для 1000+ равных по счёту элементов меняется со временем (2026-12-06: снимок фикстуры —
    /// A_Moon_Shaped_Pool третьим, живая выдача через несколько часов — одни концерты), поэтому это известная
    /// нестабильность, а не поломка разбора.
    @Test func findsTrackInsideAlbumWhenArchiveRanksIt() async throws {
        let offers = try await ArchiveSource().searchOffers("radiohead true love waits")
        for offer in offers {
            print("LIVE archive (трек в альбоме): \(offer.candidate.providerID) «\(offer.candidate.title)» "
                  + "\(offer.saveQuality?.label ?? "—") / \(offer.streamQuality?.label ?? "—")")
        }
        withKnownIssue("порядок выдачи Archive по одному слову нестабилен", isIntermittent: true) {
            #expect(offers.contains { $0.candidate.title == "True Love Waits" && $0.saveQuality?.lossless == true })
        }
    }
}
