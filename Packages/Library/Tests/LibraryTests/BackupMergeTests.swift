import Foundation
import GRDB
import Testing
import Core
@testable import Library

/// «Объединить» (план 23, спека §4): добавить недостающее; трек — по id, потом по источнику; метаданные — новее;
/// лайки — объединением; плейлисты — по id с дописыванием; журнал, события, «Распознанное» — без дублей.
@Suite(.serialized, .cleansTemp)
struct BackupMergeTests {
    /// Копия библиотеки A (полная) и сама A для сравнения.
    static func exported(level: BackupLevel = .full) throws -> (LibraryStore, LibraryFixture, BackupPackage) {
        let a = try backupStore("merge-a")
        let fx = try buildRealisticLibrary(a)
        let folder = try LibraryExporter.export(store: a, level: level, into: TempFiles.url("merge-out"),
                                                now: Date(timeIntervalSince1970: 1_796_550_000))
        return (a, fx, try BackupPackage.open(folder, scratch: TempFiles.url("merge-scratch")))
    }

    static func count(_ store: LibraryStore, _ sql: String, _ arguments: StatementArguments = []) throws -> Int {
        try store.db.read { try Int.fetchOne($0, sql: sql, arguments: arguments) } ?? 0
    }

    /// Тот же источник под другим id: совпадение, не дубль; лайк объединяется; поля — из копии, она новее.
    @Test func sameSourceUnderAnotherIDIsMatched() throws {
        let (a, fx, package) = try Self.exported()
        let b = try backupStore("merge-b")
        let old = Date(timeIntervalSince1970: 1_700_000_000)         // раньше копии
        let mine = try addTrack(b, title: "group of blood", artist: "Kino", album: nil, providerID: "yt01abcdefg",
                                bytes: 1_111, at: old)
        let newer = try addTrack(b, title: "свежее название", artist: "Свой", album: nil, providerID: "single1xyzw",
                                 bytes: 1_112, at: Date(timeIntervalSince1970: 1_800_000_000))   // позже копии
        try b.place(trackID: newer, in: .liked, at: old)
        let report = try b.importBackup(package, mode: .merge)
        #expect(report.summary.matched == 2)
        #expect(report.summary.metadataUpdated == 1)
        #expect(report.summary.restoredWithFiles == fx.saved.count - 2)
        // Не дубль: по одному треку на источник.
        #expect(try Self.count(b, "SELECT COUNT(*) FROM passport WHERE provider_id IN ('yt01abcdefg', 'single1xyzw')") == 2)
        #expect(try Self.count(b, "SELECT COUNT(*) FROM track WHERE status != 'pending'") == fx.saved.count)
        // Старый у нас — поля из копии, лайк из копии, файл — свой.
        let row = try #require(try b.db.read { db in
            try Row.fetchOne(db, sql: """
                SELECT t.title, a.name, t.liked_at, fv.rel_path FROM track t LEFT JOIN artist a ON a.id = t.artist_id
                JOIN file_version fv ON fv.track_id = t.id AND fv.is_current = 1 WHERE t.id = ?
                """, arguments: [mine])
        })
        let original = try #require(try a.db.read { db in
            try Row.fetchOne(db, sql: "SELECT title, liked_at FROM track WHERE id = ?", arguments: [fx.saved[0]])
        })
        #expect(row["title"] as String == original["title"] as String)
        #expect(row["name"] as String == "Кино")
        #expect(row["liked_at"] as String? == original["liked_at"] as String?)
        #expect((row["rel_path"] as String).hasPrefix("Music/"))
        // Новее у нас — наши поля, наш лайк.
        let kept = try #require(try b.db.read { try Row.fetchOne($0, sql: "SELECT title, liked_at FROM track WHERE id = ?",
                                                                 arguments: [newer]) })
        #expect(kept["title"] as String == "свежее название")
        #expect(kept["liked_at"] as String == LibraryStore.likeStamp(old))
        // Файлы совпавших из копии не копировались.
        #expect(report.filesCopied == (fx.saved.count - 2) + 7 * 2)
        // Журнал копии про совпавший трек — на наш трек.
        let playsOfMine = try Self.count(b, "SELECT COUNT(*) FROM plays WHERE track_id = ?", [mine])
        let playsInA = try Self.count(a, "SELECT COUNT(*) FROM plays WHERE track_id = ?", [fx.saved[0]])
        #expect(playsOfMine == playsInA && playsInA > 0)
        // Поиск находит восстановленные.
        #expect(try b.db.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM track_fts") } == fx.saved.count)
    }

    /// Та же библиотека после копии: лайк снят, плейлист переставлен и дополнен, своё прослушивание — объединение
    /// ничего не отнимает и не удваивает, недостающее дописывает в конец.
    @Test func mergingIntoTheSameLibraryAddsOnlyWhatIsMissing() throws {
        let (a, fx, package) = try Self.exported()
        let road = fx.playlists[0]
        let later = Date(timeIntervalSince1970: 1_796_600_000)
        try a.unlike(trackID: fx.saved[0], at: later)
        try a.db.write { db in
            try db.execute(sql: "DELETE FROM playlist_item WHERE playlist_id = ? AND track_id = ?", arguments: [road, fx.saved[2]])
        }
        try a.place(trackID: fx.saved[11], in: .playlist(road), at: later)
        try a.beginPlay(PlayStart(id: "mine", trackID: fx.saved[5], streamID: nil, title: "своё", artist: nil, album: nil,
                                  artworkURL: nil, durationSeconds: 100, startedAt: later, source: .library))
        let playsBefore = try Self.count(a, "SELECT COUNT(*) FROM plays")
        let marksBefore = try Self.count(a, "SELECT COUNT(*) FROM journal_mark")
        let report = try a.importBackup(package, mode: .merge)
        #expect(report.summary.matched == fx.saved.count + fx.pending.count)
        #expect(report.summary.restoredWithFiles == 0 && report.summary.queuedForDownload == 0)
        #expect(report.filesCopied == 0)
        #expect(report.summary.newPlays == 0 && report.summary.newMarks == 0)
        #expect(try Self.count(a, "SELECT COUNT(*) FROM plays") == playsBefore)
        #expect(try Self.count(a, "SELECT COUNT(*) FROM journal_mark") == marksBefore)
        // Лайк — объединением: снятый у нас, но есть в копии, возвращается.
        #expect(try Self.count(a, "SELECT COUNT(*) FROM track WHERE id = ? AND liked_at IS NOT NULL", [fx.saved[0]]) == 1)
        // Плейлист: наши строки как есть, удалённая у нас строка копии — в конец.
        let items = try a.db.read { db in
            try String.fetchAll(db, sql: "SELECT track_id FROM playlist_item WHERE playlist_id = ? ORDER BY position",
                                arguments: [road])
        }
        #expect(items.count == 7)
        #expect(items.suffix(2) == [fx.saved[11], fx.saved[2]])
        #expect(report.summary.mergedPlaylists == 3 && report.summary.newPlaylists == 0)
        // Остальное — без дублей.
        #expect(report.summary.newFollows == 0 && report.summary.newMashups == 0)
        #expect(try Self.count(a, "SELECT COUNT(*) FROM followed_artist") == 2)
        #expect(try Self.count(a, "SELECT COUNT(*) FROM stat_event") == 5)
        #expect(try Self.count(a, "SELECT COUNT(*) FROM recognized_song") == 2)
        #expect(try Self.count(a, "SELECT COUNT(*) FROM daily_mix") == 6)
    }

    /// Чужие строки с занятыми id: id — новый, строка не теряется; совпадения по содержимому — не дубль.
    @Test func takenIDsAreReassignedNotLost() throws {
        let (_, _, package) = try Self.exported()
        let b = try backupStore("merge-b")
        let at = Date(timeIntervalSince1970: 1_796_000_000)
        try b.addRecognized(NewRecognizedSong(title: "Своё", artist: "Своё"), at: at)       // id 1 занят
        try b.recordStatEvent(StatEvent(kind: .search, at: at))                            // id 1 занят
        // «Кино» у нас только по имени (из Яндекса): совпадает с подпиской копии по каналу — канал дописывается.
        _ = try b.follow(browseID: nil, name: "кино", at: at)
        // Свой «Плейлист дня» на сегодня остаётся; вчерашний — из копии.
        try b.saveDailyMix(day: "2026-12-06", records: [
            DailyRecord(kind: "fresh", trackID: nil, sourceKey: "youtube:mineXYZ", title: "Своё", artist: nil, album: nil,
                        artworkURL: nil, durationSeconds: 100),
        ], at: at)
        let report = try b.importBackup(package, mode: .merge)
        #expect(try Self.count(b, "SELECT COUNT(*) FROM recognized_song") == 3)
        #expect(try Self.count(b, "SELECT COUNT(*) FROM recognized_song WHERE title = 'Кукушка' AND isrc = 'RUA1D9100001'") == 1)
        #expect(try Self.count(b, "SELECT COUNT(*) FROM stat_event") == 6)
        #expect(try Self.count(b, "SELECT COUNT(*) FROM followed_artist") == 2)
        #expect(try Self.count(b, "SELECT COUNT(*) FROM followed_artist WHERE browse_id = 'UCkino'") == 1)
        #expect(try Self.count(b, "SELECT COUNT(*) FROM artist_release") == 2)
        #expect(report.summary.newFollows == 1)
        #expect(try Self.count(b, "SELECT COUNT(*) FROM daily_mix WHERE day = '2026-12-06'") == 1)
        #expect(try Self.count(b, "SELECT COUNT(*) FROM daily_mix WHERE day = '2026-12-05'") == 3)
        #expect(report.summary.otherTables["daily_mix"] == 3)
        // Повтор — ничего нового.
        let again = try b.importBackup(package, mode: .merge)
        #expect(again.summary.otherTables["recognized_song", default: 0] == 0)
        #expect(again.summary.otherTables["stat_event", default: 0] == 0)
        #expect(try Self.count(b, "SELECT COUNT(*) FROM recognized_song") == 3)
        #expect(try Self.count(b, "SELECT COUNT(*) FROM stat_event") == 6)
    }

    /// Плейлист с тем же id: строки копии, которых у нас нет, — в конец в порядке копии; свои — на месте.
    @Test func playlistWithTheSameIDIsMergedInOrder() throws {
        let (_, fx, package) = try Self.exported()
        let b = try backupStore("merge-b")
        try b.importBackup(package, mode: .merge)
        let road = fx.playlists[0]
        let original = try b.db.read { db in
            try String.fetchAll(db, sql: "SELECT track_id FROM playlist_item WHERE playlist_id = ? ORDER BY position",
                                arguments: [road])
        }
        // У нас: только первая и последняя строки, и своя.
        let own = try addTrack(b, title: "своё", artist: nil, album: nil, providerID: "ownOWNown01", at: .now)
        try b.db.write { db in
            try db.execute(sql: "DELETE FROM playlist_item WHERE playlist_id = ? AND track_id NOT IN (?, ?)",
                           arguments: [road, original.first, original.last])
        }
        try b.place(trackID: own, in: .playlist(road))
        try b.importBackup(package, mode: .merge)
        let merged = try b.db.read { db in
            try String.fetchAll(db, sql: "SELECT track_id FROM playlist_item WHERE playlist_id = ? ORDER BY position",
                                arguments: [road])
        }
        #expect(merged == [original.first!, original.last!, own] + original.dropFirst().dropLast())
    }

    /// Миксап: проект копии новее — берётся целиком; наш новее — остаётся.
    @Test func mashupProjectNewerWins() throws {
        let (_, fx, package) = try Self.exported()
        let b = try backupStore("merge-b")
        try b.importBackup(package, mode: .merge)
        try b.db.write { db in
            try db.execute(sql: "UPDATE mashup_project SET title = 'наш', updated_at = '2099-01-01T00:00:00.000Z' WHERE id = ?",
                           arguments: [fx.projectID])
        }
        try b.importBackup(package, mode: .merge)
        #expect(try b.db.read { try String.fetchOne($0, sql: "SELECT title FROM mashup_project") } == "наш")
        try b.db.write { db in
            try db.execute(sql: "UPDATE mashup_project SET title = 'старый', updated_at = '2000-01-01T00:00:00.000Z'")
            try db.execute(sql: "DELETE FROM mashup_clip")
        }
        let report = try b.importBackup(package, mode: .merge)
        #expect(report.summary.newMashups == 1)
        #expect(try b.db.read { try String.fetchOne($0, sql: "SELECT title FROM mashup_project") } == "Ночной микс")
        #expect(try Self.count(b, "SELECT COUNT(*) FROM mashup_clip") == 3)
        #expect(try Self.count(b, "SELECT COUNT(*) FROM mashup_lane") == 2)
    }

    /// Яндекс: у нас «ещё не искали» — сопоставление копии; у нас решено — наше.
    @Test func yandexMappingFillsOnlyUnsearched() throws {
        let (_, _, package) = try Self.exported()
        let b = try backupStore("merge-b")
        try b.db.write { db in
            try db.execute(sql: """
                INSERT INTO yandex_track (yandex_id, title, artists, state, updated_at) VALUES
                  ('y1', 'Группа крови', '["Кино"]', 'new', '2026-01-01T00:00:00.000Z'),
                  ('y2', 'Неведомое', '["Никто"]', 'manual', '2026-01-01T00:00:00.000Z')
                """)
        }
        try b.importBackup(package, mode: .merge)
        let states = try b.db.read { db in
            try Dictionary(uniqueKeysWithValues: Row.fetchAll(db, sql: "SELECT yandex_id, state FROM yandex_track").map {
                ($0["yandex_id"] as String, $0["state"] as String)
            })
        }
        #expect(states == ["y1": "auto", "y2": "manual"])
        #expect(try Self.count(b, "SELECT COUNT(*) FROM yandex_entry") == 3)
    }
}
