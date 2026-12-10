import Foundation
import Testing
import Core
@testable import Sourcing

/// Уверенное совпадение SoundCloud (план 30, решение 6) и порядок источников (решения 7–8).
struct SoundCloudMatchTests {
    /// Строка YouTube Music: «Daft Punk — One More Time», 5:20.
    static let youtube = Candidate.make(.youtube, "FGBhQbmPwH8", "One More Time", "Daft Punk", seconds: 320)

    static func sc(_ id: String, _ title: String, _ artist: String?, seconds: Int?, uploader: String? = nil) -> SourceOffer {
        SourceOffer(candidate: .make(.soundcloud, id, title, artist, seconds: seconds),
                    saveQuality: SourceQuality(codec: .aac, kbps: 160), streamQuality: SourceQuality(codec: .aac, kbps: 160),
                    uploader: uploader)
    }

    @Test func sameTrackWithinThreeSecondsMerges() {
        #expect(TrackMatcher.isSameTrack(Self.youtube, Self.sc("1", "One More Time", "Daft Punk", seconds: 323)))
        #expect(TrackMatcher.isSameTrack(Self.youtube, Self.sc("1", "One More Time", "Daft Punk", seconds: 317)))
    }

    @Test func fourSecondsApartStaysSeparate() {
        // Общее правило склеило бы (±4 с) — у SoundCloud только ±3 с.
        let offer = Self.sc("1", "One More Time", "Daft Punk", seconds: 324)
        #expect(TrackMatcher.isSameTrack(Self.youtube, offer.candidate))
        #expect(!TrackMatcher.isSameTrack(Self.youtube, offer))
    }

    @Test func uploaderCountsAsArtist() {
        // Исполнитель лейбла другой, но залил сам артист.
        #expect(TrackMatcher.isSameTrack(Self.youtube,
                                         Self.sc("1", "One More Time", "Daft Life Ltd", seconds: 321, uploader: "Daft Punk")))
        #expect(!TrackMatcher.isSameTrack(Self.youtube,
                                          Self.sc("1", "One More Time", "Daft Life Ltd", seconds: 321, uploader: "dj fan")))
        // Совместный исполнитель: «camoufly, Daft Punk» содержит «Daft Punk».
        #expect(TrackMatcher.isSameTrack(Self.youtube, Self.sc("1", "One More Time", "camoufly, Daft Punk", seconds: 320)))
    }

    @Test func remixAndMixNeverMergeIntoOriginal() {
        #expect(!TrackMatcher.isSameTrack(Self.youtube,
                                          Self.sc("1", "One More Time (Maesic & FromParis Remix)", "Daft Punk", seconds: 320)))
        #expect(!TrackMatcher.isSameTrack(Self.youtube, Self.sc("1", "One More Time", "Daft Punk Remix", seconds: 320)))
        // Пометка версии в строке исполнителей: имя «Daft Punk» совпало бы, но это ремикс — мимо.
        #expect(!TrackMatcher.isSameTrack(Self.youtube,
                                          Self.sc("1", "One More Time", "Daft Punk, VIP Remix Crew", seconds: 320)))
        // Ремикс с ремиксом — тот же, если всё остальное совпало.
        let ytRemix = Candidate.make(.youtube, "r", "One More Time (Maesic Remix)", "Daft Punk", seconds: 300)
        #expect(TrackMatcher.isSameTrack(ytRemix, Self.sc("1", "One More Time (Maesic Remix)", "Daft Punk", seconds: 299)))
    }

    @Test func unknownDurationNeverMerges() {
        let suggestion = Candidate.make(.youtube, "s", "One More Time", "Daft Punk")
        #expect(!TrackMatcher.isSameTrack(suggestion, Self.sc("1", "One More Time", "Daft Punk", seconds: 320)))
    }

    @Test func mergeKeepsRemixAsOwnRow() {
        let lists: [[SourceOffer]] = [
            [.youtube(Self.youtube)],
            [Self.sc("1", "One More Time", "Daft Punk", seconds: 322),
             Self.sc("2", "One More Time (Maesic Remix)", "Daft Punk", seconds: 299)],
        ]
        let merged = SourceMerge.merge(query: "daft punk one more time", lists: lists)
        #expect(merged.count == 2)
        #expect(merged[0].display == Self.youtube)
        #expect(merged[0].offers.map(\.provider) == [.youtube, .soundcloud])
        #expect(merged[1].display.providerID == "2")
        #expect(merged[1].offers.map(\.provider) == [.soundcloud])
    }

    @Test func pickerConfirmsSoundCloudStrictly() async throws {
        let far = Self.sc("far", "One More Time", "Daft Punk", seconds: 324)
        let near = Self.sc("near", "One More Time", "Daft Punk", seconds: 322, uploader: "Daft Punk")
        let soundcloud = FakeOfferSource(provider: .soundcloud, lookupOffers: [far, near])
        let picker = SourcePicker(sources: [FakeOfferSource(provider: .youtube), soundcloud],
                                  preferences: SourcePreferencesBox(), book: OfferBook(), lookupDeadline: 1)
        let fallbacks = await picker.fallbacks(for: Self.youtube, skipping: [.youtube])
        #expect(fallbacks.map(\.candidate.providerID) == ["near"])
        #expect(fallbacks.first?.uploader == "Daft Punk")
        // Под видом строки: название и исполнитель — как у строки YouTube.
        #expect(fallbacks.first?.candidate.title == "One More Time")
        #expect(SourcePicker.isConfirmed(Self.youtube, near))
        #expect(!SourcePicker.isConfirmed(Self.youtube, far))
    }

    // MARK: - Порядок

    @Test func savingOrderIsYandexYouTubeSoundCloudArchive() {
        let yandex = SourceOffer(candidate: .make(.yandex, "38633712", "One More Time", "Daft Punk", seconds: 320),
                                 saveQuality: .yandexExpected, streamQuality: .yandexExpected)
        let archive = SourceOffer(candidate: .make(.archive, "i/1.mp3", "One More Time", "Daft Punk", seconds: 320),
                                  saveQuality: SourceQuality(codec: .mp3, kbps: 320), streamQuality: nil)
        let bandcamp = SourceOffer(candidate: .make(.bandcamp, "https://x.bandcamp.com/track/a", "One More Time", "Daft Punk"),
                                   saveQuality: .bandcamp128, streamQuality: .bandcamp128)
        let soundcloud = Self.sc("1", "One More Time", "Daft Punk", seconds: 322)
        let ordered = SourceRanking.forSaving([archive, soundcloud, bandcamp, .youtube(Self.youtube), yandex])
        #expect(ordered.map(\.provider) == [.yandex, .youtube, .soundcloud, .archive, .bandcamp])
        // Ожидаемое качество до resolve — тоже SoundCloud после YouTube.
        let assumed = SourcePicker.assumed(.make(.soundcloud, "1", "One More Time", "Daft Punk", seconds: 322))
        #expect(assumed.saveQuality == .soundcloudExpected)
        #expect(SourceRanking.forSaving([assumed, .youtube(Self.youtube)]).map(\.provider) == [.youtube, .soundcloud])
    }

    @Test func losslessStaysOnTop() {
        let flac = SourceOffer.flac(.make(.archive, "i/1.flac", "One More Time", "Daft Punk", seconds: 320))
        let yandex = SourceOffer(candidate: .make(.yandex, "1", "One More Time", "Daft Punk", seconds: 320),
                                 saveQuality: .yandexExpected, streamQuality: .yandexExpected)
        let ordered = SourceRanking.forSaving([Self.sc("1", "One More Time", "Daft Punk", seconds: 322), yandex, flac])
        #expect(ordered.map(\.provider) == [.archive, .yandex, .soundcloud])
    }

    @Test func streamingPutsSoundCloudAfterYouTubeBeforeYandex() {
        let yandex = SourceOffer(candidate: .make(.yandex, "1", "One More Time", "Daft Punk", seconds: 320),
                                 saveQuality: .yandexExpected, streamQuality: .yandexExpected)
        let ordered = SourceRanking.forStreaming([yandex, Self.sc("1", "One More Time", "Daft Punk", seconds: 322),
                                                  .youtube(Self.youtube)])
        #expect(ordered.map(\.provider) == [.youtube, .soundcloud, .yandex])
    }

    @Test func soundcloudIsActiveWithoutKeyOrLogin() {
        let prefs = SourcePreferences()
        #expect(prefs.isActive(.soundcloud))
        #expect(!prefs.setting(.soundcloud, enabled: false).isActive(.soundcloud))
        #expect(SourcePreferences(disabledRaw: ["soundcloud"], jamendoClientID: "").disabled == [.soundcloud])
        #expect(Provider.soundcloud.displayName == "SoundCloud")
    }
}
