import Foundation
import GRDB
import Testing
import Core
@testable import Library

/// «Альбомы» (план 27): каждый ключ ↑ и ↓; ничьи — название, потом id; без года и исполнителя — в конце.
///
/// | альбом | исполнитель | год | треков | последний добавлен |
/// | Звезда по имени Солнце | Кино | 1989 | 1 | 12-01 |
/// | OK Computer | Radiohead | 1997 | 2 | 12-04 |
/// | Abbey Road | The Beatles | — | 1 | 12-02 |
/// | Группа крови | Кино | 1988 | 3 | 11-30 |
@Suite(.cleansTemp)
struct SortAlbumsTests {
    static func four() throws -> SortFixture {
        let fixture = try SortFixture()
        try fixture.track("z1", "Звезда по имени Солнце", artist: "Кино", album: "Звезда по имени Солнце",
                          created: "2026-12-01T10:00:00Z")
        try fixture.track("o1", "Airbag", artist: "Radiohead", album: "OK Computer", created: "2026-12-03T10:00:00Z")
        try fixture.track("o2", "Lucky", artist: "Radiohead", album: "OK Computer", created: "2026-12-04T10:00:00Z")
        try fixture.track("a1", "Come Together", artist: "The Beatles", album: "Abbey Road",
                          created: "2026-12-02T10:00:00Z")
        for (index, title) in ["Группа крови", "Закрой за мной дверь", "Война"].enumerated() {
            try fixture.track("g\(index)", title, artist: "Кино", album: "Группа крови", created: "2026-11-30T10:00:00Z")
        }
        try fixture.db.write { db in
            try db.execute(sql: """
                UPDATE album SET year = CASE title WHEN 'Звезда по имени Солнце' THEN 1989 WHEN 'OK Computer' THEN 1997
                  WHEN 'Группа крови' THEN 1988 END
                """)
        }
        return fixture
    }

    @Test(arguments: [
        (AlbumSortKey.dateAdded, ["Группа крови", "Звезда по имени Солнце", "Abbey Road", "OK Computer"]),
        (.title, ["Группа крови", "Звезда по имени Солнце", "Abbey Road", "OK Computer"]),
        (.artist, ["Группа крови", "Звезда по имени Солнце", "OK Computer", "Abbey Road"]),
        (.year, ["Группа крови", "Звезда по имени Солнце", "OK Computer", "Abbey Road"]),
        (.trackCount, ["Звезда по имени Солнце", "Abbey Road", "OK Computer", "Группа крови"]),
    ])
    func eachKeyAscending(key: AlbumSortKey, expected: [String]) throws {
        let fixture = try Self.four()
        #expect(try fixture.store.sortedAlbums(SortChoice(key, .ascending)).map(\.title) == expected)
    }

    @Test(arguments: [
        (AlbumSortKey.dateAdded, ["OK Computer", "Abbey Road", "Звезда по имени Солнце", "Группа крови"]),
        (.title, ["OK Computer", "Abbey Road", "Звезда по имени Солнце", "Группа крови"]),
        // Ничья исполнителя (Кино) — по названию А → Я и при убывании.
        (.artist, ["Abbey Road", "OK Computer", "Группа крови", "Звезда по имени Солнце"]),
        // Без года — в конце и при убывании.
        (.year, ["OK Computer", "Звезда по имени Солнце", "Группа крови", "Abbey Road"]),
        (.trackCount, ["Группа крови", "OK Computer", "Звезда по имени Солнце", "Abbey Road"]),
    ])
    func eachKeyDescending(key: AlbumSortKey, expected: [String]) throws {
        let fixture = try Self.four()
        #expect(try fixture.store.sortedAlbums(SortChoice(key, .descending)).map(\.title) == expected)
    }

    /// По умолчанию — прежний порядок «Альбомов» (`albums`), и сами альбомы те же.
    @Test func defaultMatchesTheLegacyOrder() throws {
        let fixture = try Self.four()
        #expect(try fixture.store.sortedAlbums(SortChoice(.dateAdded)) == fixture.store.albums())
    }
}
