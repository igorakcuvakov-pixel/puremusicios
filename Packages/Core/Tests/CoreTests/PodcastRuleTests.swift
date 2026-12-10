import Foundation
import Testing
@testable import Core

/// План 26: авто-правило «Подкастов» — видео YouTube длиннее порога; песня каталога — музыка при любой длине.
struct PodcastRuleTests {
    let standard = PodcastPolicy(isAuto: true, thresholdMinutes: 10, quality: .economy)

    @Test func thresholdIsStrictlyGreaterThanTenMinutes() {
        #expect(PodcastRule.autoKind(durationSeconds: 599, isVideo: true, policy: standard) == .music)
        #expect(PodcastRule.autoKind(durationSeconds: 600, isVideo: true, policy: standard) == .music)
        #expect(PodcastRule.autoKind(durationSeconds: 601, isVideo: true, policy: standard) == .podcast)
        #expect(PodcastRule.autoKind(durationSeconds: 600.4, isVideo: true, policy: standard) == .podcast)
    }

    @Test func catalogSongStaysMusicAtAnyLength() {
        // 12-минутная песня прог-рока из YouTube Music (альбом каталога) — музыка.
        #expect(PodcastRule.autoKind(durationSeconds: 720, isVideo: false, policy: standard) == .music)
        #expect(PodcastRule.autoKind(durationSeconds: 4_350, isVideo: false, policy: standard) == .music)
    }

    @Test func videoMeansYouTubeWithoutCatalogAlbum() {
        #expect(PodcastRule.isYouTubeVideo(provider: .youtube, albumBrowseID: nil))
        #expect(!PodcastRule.isYouTubeVideo(provider: .youtube, albumBrowseID: "MPREb_abc"))
        #expect(!PodcastRule.isYouTubeVideo(provider: .archive, albumBrowseID: nil))
        #expect(!PodcastRule.isYouTubeVideo(provider: .fileImport, albumBrowseID: nil))
        #expect(!PodcastRule.isYouTubeVideo(provider: .mashup, albumBrowseID: nil))
        // При сохранении — по альбому кандидата: песня каталога с альбомом, видео без.
        #expect(PodcastRule.isYouTubeVideo(provider: .youtube, hasAlbum: false))
        #expect(!PodcastRule.isYouTubeVideo(provider: .youtube, hasAlbum: true))
        #expect(!PodcastRule.isYouTubeVideo(provider: .archive, hasAlbum: false))
    }

    @Test func thresholdFollowsSettingAndAutoCanBeOff() {
        let twenty = PodcastPolicy(isAuto: true, thresholdMinutes: 20, quality: .economy)
        #expect(PodcastRule.autoKind(durationSeconds: 1_200, isVideo: true, policy: twenty) == .music)
        #expect(PodcastRule.autoKind(durationSeconds: 1_201, isVideo: true, policy: twenty) == .podcast)
        let off = PodcastPolicy(isAuto: false, thresholdMinutes: 10, quality: .economy)
        #expect(PodcastRule.autoKind(durationSeconds: 4_350, isVideo: true, policy: off) == .music)
        // Длительность неизвестна — решать не по чему: музыка.
        #expect(PodcastRule.autoKind(durationSeconds: nil, isVideo: true, policy: standard) == .music)
    }

    @Test func policyReadsDefaultsAndToleratesGarbage() throws {
        let suite = "podcast-policy-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(PodcastPolicy.stored(in: defaults) == PodcastPolicy(isAuto: true, thresholdMinutes: 10, quality: .economy))
        defaults.set(false, forKey: PodcastPolicy.autoKey)
        defaults.set(30, forKey: PodcastPolicy.thresholdKey)
        defaults.set("music", forKey: PodcastPolicy.qualityKey)
        #expect(PodcastPolicy.stored(in: defaults) == PodcastPolicy(isAuto: false, thresholdMinutes: 30, quality: .music))
        defaults.set(7, forKey: PodcastPolicy.thresholdKey)          // не из списка — по умолчанию
        defaults.set("loud", forKey: PodcastPolicy.qualityKey)
        #expect(PodcastPolicy.stored(in: defaults).thresholdMinutes == 10)
        #expect(PodcastPolicy.stored(in: defaults).quality == .economy)
    }

    @Test func podcastQualityPicksEconomyOrMusicStep() {
        #expect(PodcastQuality.economy.step(music: .transparent) == .economy)
        #expect(PodcastQuality.music.step(music: .transparent) == .transparent)
        #expect(PodcastQuality.music.step(music: .max) == .max)
    }

    @Test func speedOptionsAndLabels() throws {
        #expect(PodcastSpeed.options == [0.8, 1.0, 1.25, 1.5, 1.75, 2.0])
        #expect(PodcastSpeed.label(1.0) == "1×")
        #expect(PodcastSpeed.label(1.25) == "1,25×")
        #expect(PodcastSpeed.label(0.8) == "0,8×")
        let suite = "podcast-speed-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(PodcastSpeed.stored(in: defaults) == 1.0)
        PodcastSpeed.store(1.5, in: defaults)
        #expect(PodcastSpeed.stored(in: defaults) == 1.5)
        defaults.set(3.0, forKey: PodcastSpeed.defaultsKey)          // не из списка — 1
        #expect(PodcastSpeed.stored(in: defaults) == 1.0)
    }
}
