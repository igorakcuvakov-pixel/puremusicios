import Foundation
import GRDB
import Testing
import Core
@testable import Library

/// 3000 треков (план 27): каждый ключ, фильтры и поиск — один запрос, без повторного прохода по журналу на каждую
/// строку. Граница времени мягкая (на телефоне 2500 треков сортируются за десятки мс; здесь — запас на нагруженную
/// машину), главное — план запроса.
@Suite(.serialized, .cleansTemp)
struct SortPerformanceTests {
    static let count = 3000

    static func big() throws -> SortFixture {
        let fixture = try SortFixture()
        let words = ["Звезда", "Ёлка", "Airbag", "Track", "Лето", "Night", "Кукушка", "Paranoid", "Группа", "Song"]
        let artists = (0..<400).map { $0 % 2 == 0 ? "Исполнитель \($0)" : "Artist \($0)" }
        try fixture.db.write { db in
            for index in 0..<count {
                let id = String(format: "t%04d", index)
                let created = String(format: "2026-%02d-%02dT%02d:00:00Z", 1 + index % 12, 1 + index % 28, index % 24)
                try SortFixture.insert(db, id, "\(words[index % words.count]) \(index)",
                                       artist: index % 50 == 0 ? nil : artists[index % artists.count],
                                       album: index % 4 == 0 ? nil : "Альбом \(index % 300)",
                                       durationMs: 120_000 + (index * 7919) % 240_000, created: created,
                                       cover: index % 9 != 0, liked: index % 5 == 0)
                if index % 2 == 0 {
                    try db.execute(sql: """
                        INSERT INTO track_analysis (file_version_id, track_id, analyzer, analyzer_version, tempo_bpm,
                                                    key_pc, key_mode, features, created_at)
                        VALUES (?, ?, 'dsp-1', 1, ?, ?, ?, x'00', '2026-12-06T00:00:00Z')
                        """, arguments: ["fv-\(id)", id, 70 + Double(index % 110), index % 12,
                                         index % 3 == 0 ? "minor" : "major"])
                }
            }
            // ~20 000 строк журнала: треки, потоки тех же источников и чужие потоки.
            for index in 0..<20_000 {
                let track = String(format: "t%04d", (index * 31) % count)
                let started = String(format: "2026-12-%02dT%02d:%02d:00.000Z", 1 + index % 28, index % 24, index % 60)
                let stream = index % 7 == 0
                try db.execute(sql: """
                    INSERT INTO plays (id, track_id, stream_id, title, started_at, played_seconds, end_reason, source)
                    VALUES (?, ?, ?, '—', ?, ?, ?, ?)
                    """, arguments: ["p\(index)", stream ? nil : track,
                                     stream ? (index % 2 == 0 ? "youtube:\(track)" : "youtube:x\(index)") : nil,
                                     started, Double(index % 240), index % 3 == 0 ? "finished" : "skipped",
                                     stream ? "stream" : "library"])
            }
        }
        return fixture
    }

    @Test func everyKeySortsThreeThousandTracksInOneQuery() throws {
        let fixture = try Self.big()
        let clock = ContinuousClock()
        var slowest: Duration = .zero
        for key in TrackSortKey.allCases {
            for direction in SortDirection.allCases {
                var rows: [SortedTrack] = []
                let elapsed = try clock.measure {
                    rows = try fixture.store.sortedTracks(TrackQuery(sort: SortChoice(key, direction)))
                }
                #expect(rows.count == Self.count, "\(key) \(direction)")
                #expect(Set(rows.map(\.id)).count == Self.count)
                print("sort: \(key) \(direction) — \(elapsed)")
                slowest = max(slowest, elapsed)
            }
        }
        print("sort: slowest of \(TrackSortKey.allCases.count * 2) queries over \(Self.count) tracks — \(slowest)")
        #expect(slowest < .seconds(5))                       // мягко: в норме — десятки миллисекунд
    }

    @Test func filtersAndSearchStayOneQuery() throws {
        let fixture = try Self.big()
        let clock = ContinuousClock()
        var rows: [SortedTrack] = []
        let elapsed = try clock.measure {
            rows = try fixture.store.sortedTracks(TrackQuery(sort: SortChoice(.title), filters: [.liked, .noCover],
                                                             search: "звезда"))
        }
        // То же множество простым SQL, без поиска и сортировки.
        let expected = try fixture.db.read { db in
            try Set(String.fetchAll(db, sql: """
                SELECT t.id FROM track t LEFT JOIN album al ON al.id = t.album_id
                WHERE t.title LIKE 'Звезда %' AND t.liked_at IS NOT NULL AND COALESCE(t.cover_id, al.cover_id) IS NULL
                """))
        }
        #expect(!expected.isEmpty)
        #expect(Set(rows.map(\.id)) == expected)
        #expect(rows.map(\.track.title) == rows.map(\.track.title).sorted(by: LibraryCollation.precedes))
        #expect(elapsed < .seconds(5))
        let unplayed = try clock.measure {
            rows = try fixture.store.sortedTracks(TrackQuery(sort: SortChoice(.recentlyPlayed), filters: [.unplayed]))
        }
        #expect(rows.allSatisfy { $0.listens == 0 })
        #expect(unplayed < .seconds(5))
        let albums = try clock.measure { _ = try fixture.store.sortedAlbums(SortChoice(.artist)) }
        #expect(albums < .seconds(5))
    }

    /// План: журнал агрегируется один раз (подзапрос, индекс plays_track), поиск — через FTS, трек — по ключу.
    @Test func queryPlanUsesIndexes() throws {
        let fixture = try Self.big()
        let plan = try fixture.db.read { db -> String in
            let query = TrackQuery(sort: SortChoice(.mostPlayed), filters: [.unplayed], search: "track")
            // Тот же SQL, что у запроса: план без выполнения.
            let request = try #require(LibraryStore.sortedTracksSQL(query))
            #expect(request.readsPlays && !request.readsAnalysis)
            var captured = ""
            for row in try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN " + request.sql, arguments: request.arguments) {
                captured += (row["detail"] as String) + "\n"
            }
            return captured
        }
        print("sort plan:\n\(plan)")
        #expect(plan.contains("plays_track"), "\(plan)")
        #expect(plan.contains("VIRTUAL TABLE INDEX"), "\(plan)")          // MATCH через FTS5
        #expect(!plan.contains("CORRELATED"), "\(plan)")                  // без подзапроса на каждую строку
    }
}
