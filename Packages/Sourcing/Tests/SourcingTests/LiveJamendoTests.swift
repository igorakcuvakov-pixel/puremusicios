import Foundation
import Testing
@testable import Sourcing

/// Живая сеть и свой ключ: `PLASTINKA_LIVE=1 JAMENDO_CLIENT_ID=… swift test --filter LiveJamendo`.
/// Ссылки не печатаются: в них client_id.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["PLASTINKA_LIVE"] == "1"
                    && !(ProcessInfo.processInfo.environment["JAMENDO_CLIENT_ID"] ?? "").isEmpty,
                "нужны сеть и ключ: PLASTINKA_LIVE=1 JAMENDO_CLIENT_ID=…"))
struct LiveJamendoTests {
    let key = ProcessInfo.processInfo.environment["JAMENDO_CLIENT_ID"] ?? ""

    @Test func keyWorksAndFlacIsThere() async throws {
        #expect(await JamendoSource.check(clientID: key) == .works)
        let key = self.key
        let source = JamendoSource(clientID: { key })
        let offers = try await source.searchOffers("acoustic guitar")
        for offer in offers {
            print("LIVE jamendo: \(offer.candidate.providerID) «\(offer.candidate.title)» "
                  + "\(offer.saveQuality?.label ?? "только поток")")
        }
        let saveable = try #require(offers.first { $0.saveQuality != nil })
        let stream = try await source.resolve(providerID: saveable.candidate.providerID)
        var request = URLRequest(url: stream.url)
        request.httpMethod = "HEAD"
        let (_, response) = try await URLSession.shared.data(for: request)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
    }
}
