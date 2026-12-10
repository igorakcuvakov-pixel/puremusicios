import Foundation
import Testing
import Core
import Library
import Sourcing
@testable import Presentation

/// План 26: подкасты не попадают в музыкальные подборки — радио (совпадение строки волны с файлом), «Плейлист дня»
/// (кандидаты и лайки), «Перемешать всё» (музыка из `PodcastShelf.split`), «Итоги» (топы и время — отдельно).
struct PodcastExclusionTests {
    static let song = PodcastShelfTests.track("song", "Airbag", channel: "Radiohead", minutes: 4.5, kind: .music)
    static let talk = PodcastShelfTests.track("talk", "Интервью с Томом Йорком", channel: "Radiohead", minutes: 72)

    @Test func radioNeverPlaysThePodcastFile() {
        let library = RadioLibrary([Self.song, Self.talk])
        let row = Candidate(provider: .youtube, providerID: "talk", title: Self.talk.title, artist: "Radiohead",
                            album: nil, durationSeconds: 4_320, thumbnailURL: nil)
        #expect(library.match(row, key: "youtube:talk") == nil)
        let songRow = Candidate(provider: .youtube, providerID: "song", title: "Airbag", artist: "Radiohead",
                                album: nil, durationSeconds: 270, thumbnailURL: nil)
        #expect(library.match(songRow, key: "youtube:song")?.id == "song")
    }

    @Test func dailyInputsDropPodcastsButKnowTheirKeys() {
        let inputs = DailyInputs(day: "2026-12-06", now: Date(), tracks: [Self.song, Self.talk],
                                 liked: [ListedTrack(id: "talk", content: .saved(Self.talk), likedAt: "2026-12-05"),
                                         ListedTrack(id: "song", content: .saved(Self.song), likedAt: "2026-12-04")])
        #expect(inputs.tracks.map(\.id) == ["song"])
        #expect(inputs.liked.map(\.id) == ["song"])
        #expect(inputs.podcastKeys == [Self.talk.sourceKey])
        // Новым днём подкаст не предлагается: он уже в библиотеке.
        let sameVideo = Candidate(provider: .youtube, providerID: "talk", title: "Другое название", artist: nil,
                                  album: nil, durationSeconds: nil, thumbnailURL: nil)
        #expect(sameVideo.id == Self.talk.sourceKey)
        #expect(DailyPlan.exclusion(inputs).contains(sameVideo))
        #expect(DailyPlan.seeds(inputs).allSatisfy { $0.providerID != "talk" })
    }

    @Test func shuffleAllTakesOnlyMusic() {
        #expect(PodcastShelf.split([Self.talk, Self.song]).music.map(\.id) == ["song"])
    }

    @Test func statsKeepPodcastsOutOfTopsAndTime() {
        let at = ListeningStatsTests.at(2026, 12, 3, 20)
        var interview = ListeningStatsTests.play("p2", "yt:talk", Self.talk.title, "Radiohead", at: at, played: 3_600)
        interview.isPodcast = true
        let plays = [ListeningStatsTests.play("p1", "yt:song", "Airbag", "Radiohead", at: at, played: 270), interview]
        let report = ListeningStats.report(journal: ListeningStatsTests.journal(plays),
                                           period: StatsPeriod.containing(at, kind: .week,
                                                                          calendar: ListeningStatsTests.moscow),
                                           calendar: ListeningStatsTests.moscow, now: at)
        #expect(report.totalSeconds == 270)
        #expect(report.listenCount == 1)
        #expect(report.topTracks.map(\.title) == ["Airbag"])
        #expect(report.topArtists.first?.seconds == 270)
        #expect(report.podcastSeconds == 3_600)
    }
}
