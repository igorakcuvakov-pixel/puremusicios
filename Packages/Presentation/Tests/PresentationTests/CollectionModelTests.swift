import Foundation
import Testing
import Core
import Library
import Sourcing
@testable import Presentation

/// «Моё» как «Коллекция»: подписи, «Моя волна по коллекции», топ года строками, тренд исполнителей.
struct CollectionModelTests {
    static func track(_ id: String, kind: TrackKind = .music, provider: Provider = .youtube) -> LibraryTrack {
        LibraryTrack(id: id, title: "T\(id)", artistName: "A", albumTitle: nil, durationMs: 60_000, gainDB: 0,
                     createdAt: "2026-12-06T10:00:00Z", provider: provider, providerID: id,
                     fileRelativePath: "Music/\(id).ogg", codec: .opus, kbps: 160, sizeBytes: 1, coverSHA256: nil,
                     coverTintHex: nil, kind: kind)
    }

    static func rank(_ id: String, _ place: Int, title: String = "x", artist: String? = "A") -> StatsRank {
        StatsRank(id: id, rank: place, title: title, subtitle: artist, coverSHA256: nil, artworkURL: nil, count: 1,
                  seconds: 60)
    }

    @Test func groupedNumbersAndPlurals() {
        #expect(CollectionText.grouped(7) == "7")
        #expect(CollectionText.grouped(2435) == "2\u{00A0}435")
        #expect(CollectionText.grouped(1_234_567) == "1\u{00A0}234\u{00A0}567")
        #expect(CollectionText.tracks(2435) == "2\u{00A0}435 треков")
        #expect([1, 2, 5, 11, 21, 22, 101, 112].map(CollectionText.tracks) ==
                ["1 трек", "2 трека", "5 треков", "11 треков", "21 трек", "22 трека", "101 трек", "112 треков"])
        #expect(CollectionText.projects(3) == "3 проекта" && CollectionText.projects(5) == "5 проектов")
    }

    @Test func listeningTimeInRussian() {
        #expect(CollectionText.listeningTime(30) == "меньше минуты")
        #expect(CollectionText.listeningTime(60) == "1 минута")
        #expect(CollectionText.listeningTime(42 * 60 + 10) == "42 минуты")
        #expect(CollectionText.listeningTime(25 * 60) == "25 минут")
        #expect(CollectionText.listeningTime(3_600) == "1 час")
        #expect(CollectionText.listeningTime(5_400) == "1,5 часа")
        #expect(CollectionText.listeningTime(7_200 + 60) == "2 часа")
        #expect(CollectionText.listeningTime(5 * 3_600) == "5 часов")
        #expect(CollectionText.listeningTime(21 * 3_600) == "21 час")
        #expect(CollectionText.listeningTime(10.5 * 3_600) == "10,5 часа")
    }

    /// Лайки и остальные — через один, без повторов и подкастов; кончился один список — дальше другой.
    @Test func collectionWaveAlternatesLikedAndRest() {
        let liked = [Self.track("l1"), Self.track("l2"), Self.track("p", kind: .podcast)]
        let library = [Self.track("l1"), Self.track("r1"), Self.track("r2"), Self.track("r3"), Self.track("l2"),
                       Self.track("p", kind: .podcast)]
        var rng = SystemRandomNumberGenerator()
        let order = CollectionWave.order(liked: liked, library: library, using: &rng)
        #expect(order.count == 5)
        #expect(Set(order.map(\.id)) == ["l1", "l2", "r1", "r2", "r3"])
        let likedIDs: Set = ["l1", "l2"]
        #expect(likedIDs.contains(order[0].id) && !likedIDs.contains(order[1].id))
        #expect(likedIDs.contains(order[2].id) && !likedIDs.contains(order[3].id) && !likedIDs.contains(order[4].id))
        #expect(CollectionWave.order(liked: [], library: []).isEmpty)
    }

    /// Ключ в библиотеке — трек (сам или через псевдоним), иначе — поток; свой удалённый файл — без строки.
    @Test func yearTopMapsToTracksAndStreams() {
        let saved = Self.track("a")                                   // youtube:a
        let other = Self.track("z", provider: .soundcloud)            // soundcloud:z — псевдоним youtube:b
        let ranks = [Self.rank("youtube:a", 1), Self.rank("youtube:b", 2), Self.rank("youtube:c", 3, title: "Поток"),
                     Self.rank("import:gone", 4)]
        let items = CollectionTopItem.items(ranks, tracks: [saved, other]) { candidate in
            candidate.id == "youtube:b" ? other.sourceKey : candidate.id
        }
        #expect(items.count == 3)
        #expect(items[0] == .track(saved, rank: ranks[0]))
        #expect(items[1] == .track(other, rank: ranks[1]))
        guard case .stream(let candidate, let rank) = items[2] else {
            Issue.record("ожидался поток")
            return
        }
        #expect(candidate.id == "youtube:c" && candidate.title == "Поток" && rank.rank == 3)
    }

    @Test func artistTrendAgainstPreviousPeriod() {
        let previous = [Self.rank("кино", 1), Self.rank("сплин", 2), Self.rank("ддт", 3)]
        #expect(ArtistTrend.of(Self.rank("кино", 1), previous: previous) == .same)
        #expect(ArtistTrend.of(Self.rank("ддт", 2), previous: previous) == .up)
        #expect(ArtistTrend.of(Self.rank("кино", 3), previous: previous) == .down)
        #expect(ArtistTrend.of(Self.rank("новые", 4), previous: previous) == .up)
        #expect(ArtistTrend.of(Self.rank("кино", 1), previous: []) == nil)
        #expect(ArtistTrend.of(Self.rank("кино", 1), previous: nil) == nil)
    }

    /// Весь рейтинг исполнителей периода — тот же счёт, что у топа отчёта, без предела 10.
    @Test func artistRankingHasNoLimit() {
        let cal = ListeningStatsTests.moscow
        let plays = (0..<12).map { i in
            ListeningStatsTests.play("p\(i)", "yt:\(i)", "Песня \(i)", "Исполнитель \(i)",
                                     at: ListeningStatsTests.at(2026, 12, 1, 10, i), played: Double(100 + i))
        } + [ListeningStatsTests.play("q", "yt:0", "Песня 0", "Исполнитель 0", at: ListeningStatsTests.at(2026, 12, 2),
                                      played: 100)]
        let journal = ListeningStatsTests.journal(plays)
        let period = StatsPeriod.containing(ListeningStatsTests.at(2026, 12, 5), kind: .year, calendar: cal)
        let ranking = ListeningStats.artistRanking(journal: journal, period: period)
        let report = ListeningStats.report(journal: journal, period: period, calendar: cal, now: .now)
        #expect(ranking.count == 12)
        #expect(ranking.first?.title == "Исполнитель 0" && ranking.first?.rank == 1)
        #expect(Array(ranking.prefix(10)) == report.topArtists)
    }
}
