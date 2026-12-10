import Foundation
import GRDB
import Testing
import Core
@testable import Library

/// «Заменить всё» (план 23): СНАЧАЛА снимок p07 (`before-import`), потом замена; снимок не вышел — импорта нет.
/// Файлы треков, которых нет в копии, не удаляются — уходят в `Documents/Recovered`.
@Suite(.serialized, .cleansTemp)
struct BackupReplaceTests {
    /// Своя библиотека B: треки, плейлист, лайк, журнал, подписка — всё не из копии.
    static func ownLibrary() throws -> (LibraryStore, [String]) {
        let b = try backupStore("replace-b")
        let at = Date(timeIntervalSince1970: 1_790_000_000)
        let first = try addTrack(b, title: "Только у меня", artist: "Я", album: "Мой альбом", providerID: "mineMINE001",
                                 bytes: 777, at: at)
        let second = try addTrack(b, title: "Тоже моё", artist: "Я", album: nil, providerID: "mineMINE002", bytes: 778,
                                  at: at.addingTimeInterval(60))
        try b.place(trackID: first, in: .liked, at: at)
        let list = try b.createPlaylist(name: "Мой", at: at)
        try b.place(trackID: second, in: .playlist(list), at: at)
        try b.beginPlay(PlayStart(id: "mine-play", trackID: first, streamID: nil, title: "моё", artist: nil, album: nil,
                                  artworkURL: nil, durationSeconds: 10, startedAt: at, source: .library))
        _ = try b.follow(browseID: "UCmine", name: "Мой артист", at: at)
        return (b, [first, second])
    }

    @Test func snapshotIsTakenFirstAndReplaceReproducesTheBackup() throws {
        let a = try backupStore("replace-a")
        try buildRealisticLibrary(a)
        let folder = try LibraryExporter.export(store: a, level: .full, into: TempFiles.url("replace-out"))
        let package = try BackupPackage.open(folder, scratch: TempFiles.url("replace-scratch"))
        let (b, mine) = try Self.ownLibrary()
        let before = try tables(b)
        let preview = try b.previewImport(package, mode: .replace)
        #expect(preview.removedTracks == 2)
        #expect(try tables(b) == before, "предпросмотр ничего не меняет")
        #expect(SnapshotStore.list(paths: b.paths).isEmpty, "и снимка не делает")

        let report = try b.importBackup(package, mode: .replace)
        #expect(report.summary == preview)
        // Снимок — состояние ДО замены: свои треки есть, треков копии нет.
        let snapshot = try #require(report.snapshot)
        let info = try #require(SnapshotStore.list(paths: b.paths).first)
        #expect(info.kind == .beforeImport && info.url.lastPathComponent == snapshot.lastPathComponent)
        let inSnapshot = try SnapshotStore.readOnly(snapshot) { db in
            try String.fetchAll(db, sql: "SELECT id FROM track ORDER BY rowid")
        }
        #expect(inSnapshot == mine)
        // После: ровно копия.
        let expected = try tables(a)
        let actual = try tables(b)
        for (table, rows) in expected { #expect(actual[table] == rows, "таблица \(table)") }
        // Свои файлы — в Recovered, не удалены; в Music — ровно файлы копии.
        #expect(report.setAside == 2)
        let recovered = try FileManager.default.contentsOfDirectory(atPath: SnapshotStore.recoveredDir(paths: b.paths)
            .path(percentEncoded: false))
        #expect(recovered.count == 2)
        let music = try libraryFiles(b).filter { $0.key.hasPrefix("Music/") }
        #expect(music == (try libraryFiles(a)).filter { $0.key.hasPrefix("Music/") })
        // Снимок восстанавливается как любой другой: путь назад есть.
        #expect(SnapshotStore.missingFileCount(in: info, paths: b.paths) != nil)
    }

    /// Снимок не вышел (папка Backup занята файлом) — ни одной строки и ни одного файла импорт не тронул.
    @Test func failedSnapshotStopsTheImport() throws {
        let a = try backupStore("replace-a")
        try buildRealisticLibrary(a)
        let folder = try LibraryExporter.export(store: a, level: .full, into: TempFiles.url("replace-out"))
        let package = try BackupPackage.open(folder, scratch: TempFiles.url("replace-scratch"))
        let (b, _) = try Self.ownLibrary()
        try FileManager.default.createDirectory(at: b.paths.documents, withIntermediateDirectories: true)
        try Data("не папка".utf8).write(to: b.paths.backupDir)
        let before = try tables(b)
        let files = try libraryFiles(b)
        #expect(throws: (any Error).self) { try b.importBackup(package, mode: .replace) }
        #expect(try tables(b) == before)
        #expect(try libraryFiles(b) == files)
        #expect(!FileManager.default.fileExists(atPath: SnapshotStore.recoveredDir(paths: b.paths).path(percentEncoded: false)))
    }

    /// Совпавший по источнику трек остаётся со своим файлом; поля, лайк и место в плейлистах — как в копии.
    @Test func matchedTrackKeepsItsFileButTakesTheBackup() throws {
        let a = try backupStore("replace-a")
        let fx = try buildRealisticLibrary(a)
        let folder = try LibraryExporter.export(store: a, level: .full, into: TempFiles.url("replace-out"))
        let package = try BackupPackage.open(folder, scratch: TempFiles.url("replace-scratch"))
        let b = try backupStore("replace-b")
        let later = Date(timeIntervalSince1970: 1_900_000_000)           // новее копии — в «Объединить» поля остались бы
        let mine = try addTrack(b, title: "моё название", artist: "Моё", album: nil, providerID: "yt01abcdefg", bytes: 555,
                                at: later)
        let file = try #require(try b.currentFileVersion(trackID: mine)).relativePath
        let report = try b.importBackup(package, mode: .replace)
        #expect(report.summary.matched == 1 && report.summary.removedTracks == 0)
        let row = try #require(try b.db.read { db in
            try Row.fetchOne(db, sql: """
                SELECT t.title, a.name, t.liked_at FROM track t LEFT JOIN artist a ON a.id = t.artist_id WHERE t.id = ?
                """, arguments: [mine])
        })
        #expect(row["title"] as String == "Группа крови 1")
        #expect(row["name"] as String == "Кино")
        #expect(row["liked_at"] as String? != nil)
        #expect(try b.currentFileVersion(trackID: mine)?.relativePath == file)
        #expect(try Data(contentsOf: b.paths.url(forRelativePath: file)).count == 555)
        #expect(report.setAside == 0)
        // Старый «Моё» — сирота, ушёл.
        #expect(try b.db.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM artist WHERE name = 'Моё'") } == 0)
        _ = fx
    }
}
