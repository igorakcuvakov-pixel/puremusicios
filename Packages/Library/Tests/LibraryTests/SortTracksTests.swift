import Foundation
import GRDB
import Testing
import Core
@testable import Library

/// «Треки» (план 27): каждый ключ ↑ и ↓ с точным порядком, ничьи — название, потом id; нет значения — в конце.
///
/// | id | название | исполнитель | альбом | длит. | добавлен | обл. | ♥ | засчитано | последнее | темп | тон. |
/// | t1 | Звезда по имени Солнце | Кино | Звезда… | 225 | 12-01 | да | ♥ | 3 | 10:00 | 120 | C 8B |
/// | t2 | Ёлка | Аквариум | — | 180 | 12-02 | нет | | 0 (пропуск 5 с) | 06:00 | — | C#m 12A |
/// | t3 | Airbag | Radiohead | OK Computer | 284 | 12-03 | да | ♥ | 1 | 11:00 | 90×2 | Am 8A |
/// | t4 | Track 10 | — | — | 200 | 12-03 (та же секунда) | нет | | 2 потоком | 08:30 | — | — |
/// | t5 | Track 2 | radiohead | OK Computer | 200 | 12-04 | да | | 0 | — | 100 | — |
@Suite(.cleansTemp)
struct SortTracksTests {
    @Test(arguments: [
        (TrackSortKey.dateAdded, ["t1", "t2", "t3", "t4", "t5"], ["t5", "t4", "t3", "t2", "t1"]),
        (.title, ["t2", "t1", "t3", "t5", "t4"], ["t4", "t5", "t3", "t1", "t2"]),
        (.artist, ["t2", "t1", "t3", "t5", "t4"], ["t3", "t5", "t1", "t2", "t4"]),
        (.album, ["t1", "t3", "t5", "t2", "t4"], ["t3", "t5", "t1", "t2", "t4"]),
        (.duration, ["t2", "t5", "t4", "t1", "t3"], ["t3", "t1", "t5", "t4", "t2"]),
        (.mostPlayed, ["t2", "t5", "t3", "t4", "t1"], ["t1", "t4", "t3", "t2", "t5"]),
        (.recentlyPlayed, ["t2", "t4", "t1", "t3", "t5"], ["t3", "t1", "t4", "t2", "t5"]),
        (.tempo, ["t5", "t1", "t3", "t2", "t4"], ["t3", "t1", "t5", "t2", "t4"]),
        (.key, ["t3", "t1", "t2", "t5", "t4"], ["t2", "t1", "t3", "t5", "t4"]),
    ])
    func eachKeyBothWays(key: TrackSortKey, ascending: [String], descending: [String]) throws {
        let fixture = try SortFixture.five()
        #expect(try fixture.ids(key, .ascending) == ascending)
        #expect(try fixture.ids(key, .descending) == descending)
    }

    /// По умолчанию — прежний порядок «Треков» (`allTracks`): новые сверху, в одну секунду — позже вставленный.
    @Test func defaultMatchesTheLegacyOrder() throws {
        let fixture = try SortFixture.five()
        #expect(TrackQuery().sort == SortChoice(.dateAdded, .descending))
        #expect(try fixture.ids(TrackQuery()) == fixture.store.allTracks().map(\.id))
    }

    /// Строки — полные треки (как `allTracks`), плюс то, по чему сортировали.
    @Test func rowsCarryWhatTheyWereSortedBy() throws {
        let fixture = try SortFixture.five()
        let all = try fixture.store.allTracks()
        let byPlays = try fixture.store.sortedTracks(TrackQuery(sort: SortChoice(.mostPlayed)))
        #expect(byPlays.map(\.track).sorted { $0.id < $1.id } == all.sorted { $0.id < $1.id })
        let t4 = try #require(byPlays.first { $0.id == "t4" })
        #expect(t4.listens == 2 && t4.lastPlayedAt == "2026-12-05T08:30:00.000Z" && t4.tempoBPM == nil)
        #expect(byPlays.first { $0.id == "t5" }?.listens == 0)
        #expect(byPlays.first { $0.id == "t5" }?.lastPlayedAt == nil)

        let byTempo = try fixture.store.sortedTracks(TrackQuery(sort: SortChoice(.tempo)))
        let t3 = try #require(byTempo.first { $0.id == "t3" })
        #expect(t3.tempoBPM == 180 && t3.keyPitchClass == 9 && t3.keyMinor == true && t3.listens == nil)
        let t2 = try #require(byTempo.first { $0.id == "t2" })
        #expect(t2.tempoBPM == nil && t2.keyPitchClass == 1 && t2.keyMinor == true)

        let byTitle = try fixture.store.sortedTracks(TrackQuery(sort: SortChoice(.title)))
        #expect(byTitle.allSatisfy { $0.listens == nil && $0.tempoBPM == nil && $0.keyPitchClass == nil })
    }

    /// Ничья при любом направлении — название А → Я, потом id.
    @Test func tiesBreakByTitleThenID() throws {
        let fixture = try SortFixture()
        for (id, title) in [("b", "Same"), ("a", "Same"), ("c", "Another")] {
            try fixture.track(id, title, durationMs: 100_000, created: "2026-12-01T10:00:00Z")
        }
        #expect(try fixture.ids(.duration, .ascending) == ["c", "a", "b"])
        #expect(try fixture.ids(.duration, .descending) == ["c", "a", "b"])
        #expect(try fixture.ids(.title, .ascending) == ["c", "a", "b"])
        #expect(try fixture.ids(.title, .descending) == ["a", "b", "c"])
        #expect(try fixture.ids(.mostPlayed, .descending) == ["c", "a", "b"])
    }

    /// Кириллица и латиница: цифры по значению, А–Я, затем A–Z; регистр и ё не ломают порядок.
    @Test func cyrillicAndLatinCollation() throws {
        let fixture = try SortFixture()
        let titles = ["Яблоко", "apple", "Ёж", "ежевика", "Banana", "10 лет", "2 Unlimited", "Ангел", "Zebra", "Эхо"]
        for (index, title) in titles.enumerated() {
            try fixture.track("c\(index)", title, created: "2026-12-01T10:00:00Z")
        }
        let expected = ["2 Unlimited", "10 лет", "Ангел", "Ёж", "ежевика", "Эхо", "Яблоко", "apple", "Banana", "Zebra"]
        let sorted = try fixture.store.sortedTracks(TrackQuery(sort: SortChoice(.title))).map(\.track.title)
        #expect(sorted == expected)
        #expect(titles.sorted(by: LibraryCollation.precedes) == expected)      // Swift — тот же порядок, что SQL
        let reversed = try fixture.store.sortedTracks(TrackQuery(sort: SortChoice(.title, .descending)))
        #expect(reversed.map(\.track.title) == expected.reversed())
    }

    /// Исполнитель — по `artist.sort_name`: регистр не важен, «Ё» = «Е».
    @Test func artistUsesSortName() throws {
        let fixture = try SortFixture()
        try fixture.track("x1", "Б", artist: "Ёлочные игрушки", created: "2026-12-01T10:00:00Z")
        try fixture.track("x2", "А", artist: "елочные игрушки", created: "2026-12-01T10:00:01Z")
        try fixture.track("x3", "В", artist: "Алиса", created: "2026-12-01T10:00:02Z")
        // Одна строка исполнителя (sort_name «елочные игрушки») — ничья по названию.
        #expect(try fixture.ids(.artist, .ascending) == ["x3", "x2", "x1"])
        #expect(try fixture.ids(.artist, .descending) == ["x2", "x1", "x3"])
    }

    /// Все 24 тональности по Камелоту: 1A, 1B, 2A … 12B; без анализа — в конце.
    @Test func keyFollowsTheCamelotWheel() throws {
        let fixture = try SortFixture()
        var index = 0
        for mode in ["major", "minor"] {
            for pitch in 0..<12 {
                let id = String(format: "k%02d", index)
                try fixture.track(id, "Тон \(index)", created: "2026-12-01T10:00:00Z")
                try fixture.analysis(id, tempo: 100, key: pitch, mode: mode)
                index += 1
            }
        }
        try fixture.track("none", "Без анализа", created: "2026-12-01T10:00:00Z")
        func camelot(_ track: SortedTrack) -> String {
            guard let pitch = track.keyPitchClass, let minor = track.keyMinor else { return "—" }
            let major = minor ? (pitch + 3) % 12 : pitch
            return "\((major * 7 + 7) % 12 + 1)\(minor ? "A" : "B")"
        }
        let wheel = (1...12).flatMap { ["\($0)A", "\($0)B"] }
        let up = try fixture.store.sortedTracks(TrackQuery(sort: SortChoice(.key)))
        #expect(up.map(camelot) == wheel + ["—"])
        let down = try fixture.store.sortedTracks(TrackQuery(sort: SortChoice(.key, .descending)))
        #expect(down.map(camelot) == wheel.reversed() + ["—"])
    }

    /// Темп и тональность: без анализа (и с анализом без значения) — в конце в обе стороны; счёт для подписи.
    @Test func unanalysedGoLastAndAreCounted() throws {
        let fixture = try SortFixture.five()
        for direction in SortDirection.allCases {
            #expect(try Array(fixture.ids(.tempo, direction).suffix(2)) == ["t2", "t4"])
            #expect(try Array(fixture.ids(.key, direction).suffix(2)) == ["t5", "t4"])
        }
        #expect(try fixture.store.analysisCoverage() == AnalysisCoverage(total: 5, withTempo: 3, withKey: 3))
    }

    @Test func filtersCombineWithSort() throws {
        let fixture = try SortFixture.five()
        #expect(try fixture.ids(.title, .ascending, filters: [.liked]) == ["t1", "t3"])
        #expect(try fixture.ids(.duration, .descending, filters: [.noCover]) == ["t4", "t2"])
        // «Не слушал» — ни одного засчитанного: t2 только пропустили на 5-й секунде.
        #expect(try fixture.ids(.dateAdded, .descending, filters: [.unplayed]) == ["t5", "t2"])
        #expect(try fixture.ids(.title, .ascending, filters: [.unplayed, .noCover]) == ["t2"])
        #expect(try fixture.ids(.title, .ascending, filters: [.liked, .unplayed]).isEmpty)
    }

    @Test func searchCombinesWithSortAndFilters() throws {
        let fixture = try SortFixture.five()
        #expect(try fixture.ids(.title, .descending, search: "radiohead") == ["t5", "t3"])
        #expect(try fixture.ids(.title, .ascending, search: "radiohead") == ["t3", "t5"])
        #expect(try fixture.ids(.dateAdded, .descending, filters: [.liked], search: "ok comp") == ["t3"])
        #expect(try fixture.ids(.mostPlayed, .descending, search: "track") == ["t4", "t5"])
        #expect(try fixture.ids(.mostPlayed, .descending, filters: [.unplayed], search: "track") == ["t5"])
        #expect(try fixture.ids(.title, .ascending, filters: [.noCover], search: "track") == ["t4"])
        #expect(try fixture.ids(.title, .ascending, search: "елка") == ["t2"])               // ё = е, как поиск
        #expect(try fixture.ids(.title, .ascending, search: "!!!").isEmpty)                  // одни знаки — нечего
        #expect(try fixture.ids(.title, .ascending, search: "   ").count == 5)               // пробелы — без поиска
    }

    /// План 26: «Треки» — только музыка, «Подкасты» — только подкасты; nil — все. Вид в строке — как у `allTracks`.
    @Test func kindNarrowsTheList() throws {
        let fixture = try SortFixture.five()
        try fixture.db.write { db in
            try db.execute(sql: "UPDATE track SET kind = 'podcast', kind_manual = 1 WHERE id IN ('t2', 't4')")
        }
        #expect(try fixture.ids(TrackQuery(sort: SortChoice(.title), kind: .podcast)) == ["t2", "t4"])
        #expect(try fixture.ids(TrackQuery(sort: SortChoice(.title), kind: .music)) == ["t1", "t3", "t5"])
        #expect(try fixture.ids(TrackQuery(sort: SortChoice(.title), search: "track", kind: .music)) == ["t5"])
        #expect(try fixture.ids(TrackQuery(sort: SortChoice(.title))).count == 5)
        let podcast = try #require(try fixture.store.sortedTracks(TrackQuery(kind: .podcast)).first)
        #expect(podcast.track.isPodcast && podcast.track.kindManual)
        #expect(try fixture.store.sortedTracks(TrackQuery()).map(\.track) == fixture.store.allTracks())
    }

    /// Выбор в UserDefaults: «ключ.направление»; чужое — nil.
    @Test func choiceRoundTripsThroughItsStoredForm() {
        let choice = SortChoice(TrackSortKey.recentlyPlayed, .ascending)
        #expect(choice.stored == "played.asc")
        #expect(SortChoice<TrackSortKey>(stored: "played.asc") == choice)
        #expect(SortChoice<TrackSortKey>(stored: "added.desc") == SortChoice(.dateAdded))
        #expect(SortChoice<TrackSortKey>(stored: "nope.asc") == nil)
        #expect(SortChoice<TrackSortKey>(stored: "title.up") == nil)
        #expect(SortChoice<TrackSortKey>(stored: "") == nil)
        #expect(SortChoice(TrackSortKey.title).direction == .ascending)
        #expect(SortChoice(TrackSortKey.mostPlayed).direction == .descending)
    }

    /// Наблюдение: изменения журнала и лайков доходят до отсортированного списка.
    @Test func observationFollowsTheJournal() async throws {
        let fixture = try SortFixture.five()
        var iterator = fixture.store.observeSortedTracks(TrackQuery(sort: SortChoice(.mostPlayed))).makeAsyncIterator()
        #expect(try await iterator.next()?.map(\.id) == ["t1", "t4", "t3", "t2", "t5"])
        for minute in 0..<4 {
            try fixture.play(track: "t5", at: "2026-12-06T10:0\(minute):00.000Z", seconds: 200, reason: "finished")
        }
        var latest = try await iterator.next()?.map(\.id)
        while latest?.first != "t5" { latest = try await iterator.next()?.map(\.id) }
        #expect(latest == ["t5", "t1", "t4", "t3", "t2"])
    }
}
