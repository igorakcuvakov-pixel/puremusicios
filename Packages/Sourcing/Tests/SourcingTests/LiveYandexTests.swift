import Foundation
import Testing
import Core
@testable import Sourcing

/// Живой Яндекс БЕЗ токена (план 29): `PLASTINKA_LIVE_YANDEX=1 swift test --filter LiveYandex`. Два запроса к
/// api.music.yandex.net: поиск и download-info анонимно. Токен пользователя здесь не нужен и не читается.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["PLASTINKA_LIVE_YANDEX"] == "1",
                "нужна сеть: PLASTINKA_LIVE_YANDEX=1"))
struct LiveYandexTests {
    /// Поиск каталога без токена находит «КИНО — Группа крови» с длительностью; без токена — честный отказ до сети;
    /// анонимный download-info даёт только отрывок, и выбор варианта честно требует Плюс.
    @Test func catalogWorksAndAnonymousAudioIsOnlyAPreview() async throws {
        let source = YandexSource(token: { nil })
        let offers = try await source.searchOffers("кино группа крови")
        for offer in offers.prefix(3) {
            print("LIVE yandex: \(offer.candidate.providerID) «\(offer.candidate.title)» \(offer.candidate.artist ?? "—") "
                  + "\(offer.candidate.durationSeconds ?? 0) с")
        }
        let kino = try #require(offers.first { $0.candidate.providerID == "38633712" })
        #expect(kino.candidate.durationSeconds == 235)
        #expect(kino.candidate.thumbnailURL.map(YandexAudio.isYandexHost) == true)

        await #expect(throws: SourceAccessError.signInRequired(.yandex)) {
            try await source.resolve(providerID: "38633712")
        }
        let anonymous = try YandexAudio.options(
            try await source.json(YandexSource.url("tracks/38633712/download-info"), token: nil))
        print("LIVE yandex anonymous download-info: \(anonymous.map { "\($0.codec) \($0.kbps) preview=\($0.preview)" })")
        #expect(!anonymous.isEmpty)
        #expect(anonymous.allSatisfy { $0.preview })
        #expect(throws: SourceAccessError.subscriptionRequired(.yandex)) { try YandexAudio.best(anonymous) }
    }
}
