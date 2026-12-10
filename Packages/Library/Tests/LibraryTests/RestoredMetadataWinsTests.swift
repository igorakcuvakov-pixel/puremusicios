import Foundation
import GRDB
import Testing
import Core
@testable import Library

/// Перекачка из копии или Яндекса (fix4): правки пользователя и обложка из копии главнее того, что принесла загрузка;
/// обычное ⤓ ничего не перезаписывает.
@Suite(.serialized, .cleansTemp)
struct RestoredMetadataWinsTests {
    struct Row3: Equatable {
        var title: String
        var artist: String?
        var album: String?
        var coverSHA: String?
    }

    static func read(_ store: LibraryStore, _ id: String) throws -> Row3 {
        try store.db.read { db in
            let row = try #require(try Row.fetchOne(db, sql: """
                SELECT t.title, a.name AS artist, al.title AS album,
                       c.sha256 AS sha FROM track t
                LEFT JOIN artist a ON a.id = t.artist_id LEFT JOIN album al ON al.id = t.album_id
                LEFT JOIN cover c ON c.id = COALESCE(t.cover_id, al.cover_id) WHERE t.id = ?
                """, arguments: [id]))
            return Row3(title: row["title"], artist: row["artist"], album: row["album"], coverSHA: row["sha"])
        }
    }

    /// Копия «С обложками» с одним видео и ручными правками; импорт в пустую библиотеку.
    static func restored() throws -> (b: LibraryStore, mine: Row3, createdAt: String) {
        let a = try backupStore("rmw-a")
        let mine = cover("a")
        try addCoverFiles(a, mine)
        let id = try addTrack(a, title: "Моё название", artist: "Мой артист", album: "Мой альбом", providerID: "yt-restore1",
                              cover: mine, at: Date(timeIntervalSince1970: 1_700_000_000))
        let folder = try LibraryExporter.export(store: a, level: .covers, into: TempFiles.url("rmw-out"))
        let b = try backupStore("rmw-b")
        try b.importBackup(try BackupPackage.open(folder, scratch: TempFiles.url("rmw-scratch")), mode: .merge)
        let createdAt = try a.db.read { try String.fetchOne($0, sql: "SELECT created_at FROM track WHERE id = ?",
                                                             arguments: [id]) }
        return (b, try read(a, id), try #require(createdAt))
    }

    /// Скачанное видео: название ролика, канал, кадр YouTube, без альбома — как приносит загрузка.
    static func download(_ b: LibraryStore, providerID: String) throws -> String {
        let frame = CoverRecord(sha256: String(repeating: "f0", count: 32), source: .youtubeFrame, width: 544,
                                height: 544, tintHex: "#000000")
        try addCoverFiles(b, frame)
        return try addTrack(b, title: "Мой артист - Моё название (Official Video)", artist: "ChannelVEVO", album: nil,
                            providerID: providerID, cover: frame, at: .now)
    }

    @Test func restoredJobMetadataAndCoverWinAfterPacking() throws {
        let (b, mine, createdAt) = try Self.restored()
        #expect(try b.db.read { try String.fetchOne($0, sql: "SELECT intent FROM download_job") } == "backup")
        let id = try Self.download(b, providerID: "yt-restore1")
        #expect(try b.settlePending(provider: .youtube, providerID: "yt-restore1", into: id))
        #expect(try Self.read(b, id) == mine)
        #expect(mine.title == "Моё название" && mine.coverSHA == cover("a").sha256)
        #expect(try b.db.read { try String.fetchOne($0, sql: "SELECT created_at FROM track WHERE id = ?", arguments: [id]) }
                == createdAt)
        // Поиск знает восстановленное, а не название ролика и канал.
        let fts = try b.db.read { try Row.fetchOne($0, sql: "SELECT title, artist, album FROM track_fts WHERE track_id = ?",
                                                    arguments: [id]) }
        #expect(fts?["title"] as String? == "мое название" && fts?["artist"] as String? == "мой артист"
                && fts?["album"] as String? == "мой альбом")
        // Кадр, принесённый загрузкой, и канал без ссылок удалены.
        #expect(try b.db.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM artist WHERE name = 'ChannelVEVO'") } == 0)
        #expect(try b.db.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM cover WHERE source = 'youtubeFrame' OR sha256 = ?",
                                                  arguments: [String(repeating: "f0", count: 32)]) } == 0)
    }

    /// Яндекс: название и артист из Яндекса главнее названия ролика и канала.
    @Test func yandexJobIdentityWins() throws {
        let b = try backupStore("rmw-y")
        let pending = PendingTrack(provider: .youtube, providerID: "yt-yandex1", title: "Своё имя", artistName: "Свой артист",
                                   albumTitle: "Свой альбом", durationMs: 200_000, thumbnailURL: nil)
        try b.place(pending, in: .liked, at: .now)
        try b.enqueueDownloadJob(provider: .youtube, providerID: "yt-yandex1", intent: "yandex")
        let id = try Self.download(b, providerID: "yt-yandex1")
        #expect(try b.settlePending(provider: .youtube, providerID: "yt-yandex1", into: id))
        let result = try Self.read(b, id)
        #expect(result.title == "Своё имя" && result.artist == "Свой артист" && result.album == "Свой альбом")
    }

    /// Обычное ⤓ (задача не из перекачки): название и артист загрузки остаются.
    @Test func normalJobKeepsWhatTheDownloadBrought() throws {
        let b = try backupStore("rmw-n")
        let pending = PendingTrack(provider: .youtube, providerID: "yt-normal1", title: "Название из поиска",
                                   artistName: "Артист поиска", albumTitle: nil, durationMs: 200_000, thumbnailURL: nil)
        try b.place(pending, in: .liked, at: .now)
        try b.enqueueDownloadJob(provider: .youtube, providerID: "yt-normal1", intent: "like")
        let id = try Self.download(b, providerID: "yt-normal1")
        let before = try Self.read(b, id)
        #expect(try b.settlePending(provider: .youtube, providerID: "yt-normal1", into: id))
        #expect(try Self.read(b, id) == before)
        #expect(!LibraryStore.isRestoreIntent("like") && LibraryStore.isRestoreIntent("backup")
                && LibraryStore.isRestoreIntent("yandex"))
    }
}
