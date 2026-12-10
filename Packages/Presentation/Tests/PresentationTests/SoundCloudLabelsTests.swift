import Foundation
import Testing
import Core
import Downloader
import Library
import Sourcing
@testable import Presentation

/// План 30: SoundCloud в подписях — «О треке», источник обложки, «Поделиться», причины у ожидающих, повтор задач.
struct SoundCloudLabelsTests {
    static let providerID = "199428706/daft-punk-id/daft-punk-one-more-time"

    @Test func namesSaySoundCloud() {
        #expect(TrackInfo.providerName(.soundcloud) == "SoundCloud")
        #expect(CoverSource.soundcloud.displayName == "SoundCloud")
    }

    @Test func shareLinkIsSoundCloudPage() {
        #expect(ShareLinks.track(provider: .soundcloud, providerID: Self.providerID)?.absoluteString
                == "https://soundcloud.com/daft-punk-id/daft-punk-one-more-time")
        #expect(ShareLinks.missingReason(provider: .soundcloud, providerID: Self.providerID) == nil)
        // Без пути страницы — честно «не сохранилась», а не выдуманный адрес.
        #expect(ShareLinks.track(provider: .soundcloud, providerID: "199428706") == nil)
        #expect(ShareLinks.missingReason(provider: .soundcloud, providerID: "199428706")
                == "У этого трека не сохранилась ссылка на источник.")
    }

    /// Ожидающий трек SoundCloud: сохранённая причина — словами SoundCloud, не «Плюсом» Яндекса.
    @Test func storedReasonUsesThePendingSource() {
        #expect(LibraryLists.status(board: nil, stored: "subscription_required", provider: .soundcloud)
                == .failed("SoundCloud отдаёт только 30-секундный отрывок (целиком — по подписке Go+) — отрывок не сохраняю"))
        #expect(LibraryLists.status(board: nil, stored: "region_blocked", provider: .soundcloud)
                == .failed("SoundCloud закрыл этот трек для твоей страны"))
        #expect(LibraryLists.status(board: nil, stored: "subscription_required", provider: .yandex)
                == .failed(DownloadFailure.subscriptionRequired.messageRU))
        #expect(LibraryLists.status(board: nil, stored: "garbage", provider: .soundcloud)
                == .failed(SaveStatus.interruptedMessage))
    }

    /// Закрыт для страны — повтор не поможет; «не отдал» и «не весь трек» — может пройти позже.
    @Test func regionBlockedIsNotRetried() {
        #expect(!DownloadJobs.isRetryable(.regionBlocked))
        #expect(!DownloadJobs.isRetryable(.subscriptionRequired))
        #expect(DownloadJobs.isRetryable(.sourceUnavailable))
        #expect(DownloadJobs.isRetryable(.corruptSource))
    }
}
