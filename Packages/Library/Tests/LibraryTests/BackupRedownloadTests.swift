import Foundation
import GRDB
import Testing
import Core
@testable import Library

/// Треки без файла в копии (план 23): ожидающие + задачи существующей очереди загрузок (`download_job`, «Загрузки»);
/// без источника — «Нет источника — нужен полный бэкап»; скачанный забирает восстановленное.
@Suite(.serialized, .cleansTemp)
struct BackupRedownloadTests {
    @Test func dataOnlyTracksAreQueuedForDownload() throws {
        let a = try backupStore("redl-a")
        let fx = try buildRealisticLibrary(a)
        let folder = try LibraryExporter.export(store: a, level: .data, into: TempFiles.url("redl-out"))
        let package = try BackupPackage.open(folder, scratch: TempFiles.url("redl-scratch"))
        let b = try backupStore("redl-b")
        let preview = try b.previewImport(package, mode: .merge)
        #expect(try b.downloadJobCounts().total == 0, "предпросмотр очередь не трогает")
        let report = try b.importBackup(package, mode: .merge)
        #expect(report.summary == preview)
        #expect(report.summary.unsourced.sorted() == ["Ночной микс — Пластинка", "Свой файл 0 — Диктофон",
                                                     "Свой файл 1 — Диктофон"])

        // Задачи: по одной на источник, intent «backup», в очереди; ожидающие — с тем, что знала копия.
        let jobs = try b.db.read { db in
            try Row.fetchAll(db, sql: "SELECT provider, provider_id, intent, state, track_id FROM download_job ORDER BY rowid")
        }
        let sources = try a.db.read { db in
            try String.fetchAll(db, sql: """
                SELECT provider || ':' || provider_id FROM passport WHERE provider NOT IN ('import', 'mashup')
                UNION ALL SELECT provider || ':' || provider_id FROM track_pending
                """)
        }
        #expect(Set(jobs.map { "\($0["provider"] as String):\($0["provider_id"] as String)" }) == Set(sources))
        #expect(jobs.count == sources.count)
        #expect(jobs.allSatisfy { ($0["intent"] as String) == "backup" && ($0["state"] as String) == "queued" })
        let pending = try b.pendingTracks()
        #expect(pending.count == sources.count)
        let kino = try #require(pending.first { $0.providerID == "yt01abcdefg" })
        #expect(kino.title == "Группа крови 1" && kino.artistName == "Кино" && kino.albumTitle == "Группа крови")
        #expect(kino.albumBrowseID == "MPREb_0")
        let archive = try #require(pending.first { $0.provider == .archive && $0.providerID == "folk1950/track01.mp3" })
        #expect(archive.title == "Archive один")
        // Ожидающие видны в списках: лайки и плейлисты на месте.
        let liked = try Self.count(b, "SELECT COUNT(*) FROM track WHERE liked_at IS NOT NULL")
        #expect(liked == (try Self.count(a, "SELECT COUNT(*) FROM track WHERE liked_at IS NOT NULL")))
        #expect(try Self.count(b, "SELECT COUNT(*) FROM playlist_item") == 10)
        // Прослушивания ожидающих — строки потока того же источника; не вошедших — тоже.
        #expect(try Self.count(b, "SELECT COUNT(*) FROM plays WHERE track_id IS NOT NULL") == 0)
        #expect(try Self.count(b, "SELECT COUNT(*) FROM plays") == 24)
        #expect(try Self.count(b, "SELECT COUNT(*) FROM plays WHERE stream_id = 'youtube:yt01abcdefg'") == 2)
        #expect(try Self.count(b, "SELECT COUNT(*) FROM plays WHERE stream_id LIKE 'import:%'") > 0)
        // Правки анализа ждут по источнику.
        let waiting = PendingAnalysisEdits.load(b.paths)
        #expect(waiting["youtube:yt01abcdefg"] == PendingAnalysisEdits.Edit(tempoFix: "x2", downbeatShift: 1))
        #expect(waiting["archive:folk1950/track01.mp3"] == PendingAnalysisEdits.Edit(tempoFix: nil, downbeatShift: -1))
        #expect(waiting.count == 3)
        // Строка рендера миксапа не перекачивается — клипы и проект остаются (трек «удалён»).
        #expect(try Self.count(b, "SELECT COUNT(*) FROM mashup_clip") == 3)
        #expect(try Self.count(b, "SELECT COUNT(*) FROM mashup_source") == 0)
    }

    /// Полный уровень, но файла в копии нет (или он другого размера): трек не теряется — встаёт в очередь.
    @Test func missingFileFallsBackToTheQueue() throws {
        let a = try backupStore("redl-a")
        let fx = try buildRealisticLibrary(a)
        let folder = try LibraryExporter.export(store: a, level: .full, into: TempFiles.url("redl-out"))
        let package = try BackupPackage.open(folder, scratch: TempFiles.url("redl-scratch"))
        let gone = try #require(package.backup.files.music.first)
        let short = try #require(package.backup.files.music.dropFirst().first)
        try FileManager.default.removeItem(at: folder.appending(path: gone.path))
        try Data([1, 2, 3]).write(to: folder.appending(path: short.path))
        let b = try backupStore("redl-b")
        let report = try b.importBackup(package, mode: .merge)
        #expect(report.summary.restoredWithFiles == fx.saved.count - 2)
        #expect(report.summary.queuedForDownload == fx.pending.count + 2)
        let queued = try b.db.read { db in
            try String.fetchAll(db, sql: "SELECT track_id FROM download_job")
        }
        let owners = try a.db.read { db in
            try String.fetchAll(db, sql: "SELECT track_id FROM file_version WHERE id IN (?, ?)",
                                arguments: [gone.fileVersionId, short.fileVersionId])
        }
        #expect(Set(owners).isSubset(of: Set(queued)))
        #expect(!FileManager.default.fileExists(atPath: b.paths.musicDir.appending(path: (short.path as NSString).lastPathComponent)
                                                  .path(percentEncoded: false)))
    }

    /// Уровень «С обложками»: ожидающий из копии несёт свою обложку, альбом, год, номер и дату добавления; скачанный
    /// забирает их, а обложка, принесённая загрузкой, без ссылок удаляется вместе с файлом.
    @Test func downloadedTrackTakesTheRestoredMetadata() throws {
        let a = try backupStore("redl-a")
        let fx = try buildRealisticLibrary(a)
        try a.db.write { db in
            try db.execute(sql: "UPDATE track SET track_no = 7 WHERE id = ?", arguments: [fx.saved[1]])
        }
        let original = try #require(try a.db.read { db in
            try Row.fetchOne(db, sql: """
                SELECT t.created_at, t.year, t.track_no, t.liked_at, c.sha256, al.year AS album_year
                FROM track t LEFT JOIN cover c ON c.id = COALESCE(t.cover_id, (SELECT cover_id FROM album WHERE id = t.album_id))
                LEFT JOIN album al ON al.id = t.album_id WHERE t.id = ?
                """, arguments: [fx.saved[1]])
        })
        let folder = try LibraryExporter.export(store: a, level: .covers, into: TempFiles.url("redl-out"))
        let b = try backupStore("redl-b")
        try b.importBackup(try BackupPackage.open(folder, scratch: TempFiles.url("redl-scratch")), mode: .merge)
        let pendingID = fx.saved[1]
        #expect(try Self.count(b, "SELECT COUNT(*) FROM track WHERE id = ? AND status = 'pending'", [pendingID]) == 1)

        // Загрузка — как DownloadJobs: своя обложка источника (кадр YouTube), новое время.
        let downloadedCover = CoverRecord(sha256: String(repeating: "f0", count: 32), source: .youtubeFrame, width: 544,
                                          height: 544, tintHex: "#000000")
        try addCoverFiles(b, downloadedCover)
        let id = try addTrack(b, title: "Группа крови 2", artist: "Кино", album: "Группа крови", providerID: "yt02abcdefg",
                              cover: downloadedCover, at: .now)
        #expect(try b.settlePending(provider: .youtube, providerID: "yt02abcdefg", into: id))
        let restored = try #require(try b.db.read { db in
            try Row.fetchOne(db, sql: """
                SELECT t.created_at, t.year, t.track_no, t.liked_at, c.sha256, al.year AS album_year
                FROM track t LEFT JOIN cover c ON c.id = COALESCE(t.cover_id, (SELECT cover_id FROM album WHERE id = t.album_id))
                LEFT JOIN album al ON al.id = t.album_id WHERE t.id = ?
                """, arguments: [id])
        })
        #expect(restored == original)
        #expect(try Self.count(b, "SELECT COUNT(*) FROM track WHERE id = ?", [pendingID]) == 0)
        #expect(try Self.count(b, "SELECT COUNT(*) FROM cover WHERE sha256 = ?", [downloadedCover.sha256]) == 0)
        #expect(!FileManager.default.fileExists(atPath: b.paths.coverURL(sha256: downloadedCover.sha256).path(percentEncoded: false)))
        // Плейлист: на месте ожидающего, та же позиция.
        let positions = try Self.positions(b, fx.playlists[0])
        #expect(positions == (try Self.positions(a, fx.playlists[0])).map { $0 == pendingID ? id : $0 })
    }

    /// Клип миксапа на перекачанном треке — на скачанный и его текущую версию; правка анализа — первому анализу.
    @Test func mashupClipsAndAnalysisEditsFollowTheDownload() throws {
        let a = try backupStore("redl-a")
        let fx = try buildRealisticLibrary(a)
        let folder = try LibraryExporter.export(store: a, level: .data, into: TempFiles.url("redl-out"))
        let b = try backupStore("redl-b")
        try b.importBackup(try BackupPackage.open(folder, scratch: TempFiles.url("redl-scratch")), mode: .merge)
        let id = try addTrack(b, title: "Группа крови 1", artist: "Кино", album: "Группа крови", providerID: "yt01abcdefg",
                              at: .now)
        try b.settlePending(provider: .youtube, providerID: "yt01abcdefg", into: id)
        let version = try #require(try b.currentFileVersion(trackID: id)).id
        let clip = try #require(try b.db.read { db in
            try Row.fetchOne(db, sql: "SELECT source_track_id, source_file_version_id FROM mashup_clip WHERE source_title = 'клип 0'")
        })
        #expect(clip["source_track_id"] as String == id)
        #expect(clip["source_file_version_id"] as String == version)
        #expect(try Self.count(b, "SELECT COUNT(*) FROM mashup_clip WHERE source_track_id = ?", [fx.saved[0]]) == 0)

        // Анализ: своих правок у записи нет — берётся ждущая правка копии и снимается.
        let record = AnalysisRecord(fileVersionID: version, trackID: id, analyzer: "dsp-1", analyzerVersion: 1,
                                    tempoBPM: 100, tempoConfidence: 0.9, firstDownbeatSeconds: 0.2, meter: 4,
                                    downbeatConfidence: 0.8, keyPitchClass: 0, keyMode: "minor", keyConfidence: 0.7,
                                    features: Data())
        try b.saveAnalysis(record)
        let saved = try #require(try b.analysis(fileVersionID: version))
        #expect(saved.userTempoFix == "x2" && saved.userDownbeatShift == 1)
        #expect(PendingAnalysisEdits.load(b.paths)["youtube:yt01abcdefg"] == nil)
        #expect(PendingAnalysisEdits.load(b.paths).count == 2)
        // Своя правка у записи — важнее ждущей; ждущая остаётся.
        let other = try addTrack(b, title: "Группа крови 2", artist: "Кино", album: "Группа крови", providerID: "yt02abcdefg",
                                 at: .now)
        try b.settlePending(provider: .youtube, providerID: "yt02abcdefg", into: other)
        let otherVersion = try #require(try b.currentFileVersion(trackID: other)).id
        var mine = record
        mine.fileVersionID = otherVersion
        mine.trackID = other
        mine.userTempoFix = "x2"
        try b.saveAnalysis(mine)
        #expect(try b.analysis(fileVersionID: otherVersion)?.userTempoFix == "x2")
        #expect(PendingAnalysisEdits.load(b.paths)["youtube:yt02abcdefg"] == PendingAnalysisEdits.Edit(tempoFix: "half",
                                                                                                         downbeatShift: 0))
    }

    /// Скачанный трек, у которого уже есть анализ, правку копии получает сразу (без ожидания).
    @Test func analysisEditAppliesAtOnceWhenAnalysisExists() throws {
        let a = try backupStore("redl-a")
        let fx = try buildRealisticLibrary(a)
        let folder = try LibraryExporter.export(store: a, level: .data, into: TempFiles.url("redl-out"))
        let b = try backupStore("redl-b")
        let id = try addTrack(b, title: "x", artist: nil, album: nil, providerID: "yt01abcdefg", at: .now)
        let version = try #require(try b.currentFileVersion(trackID: id)).id
        try b.saveAnalysis(AnalysisRecord(fileVersionID: version, trackID: id, analyzer: "dsp-1", analyzerVersion: 1,
                                          tempoBPM: 90, tempoConfidence: 0.5, firstDownbeatSeconds: 0, meter: 4,
                                          downbeatConfidence: 0.5, keyPitchClass: 1, keyMode: "major", keyConfidence: 0.5,
                                          features: Data()))
        let report = try b.importBackup(try BackupPackage.open(folder, scratch: TempFiles.url("redl-scratch")), mode: .merge)
        #expect(report.summary.analysisEdits == 3)
        let analysis = try #require(try b.analysis(fileVersionID: version))
        #expect(analysis.userTempoFix == "x2" && analysis.userDownbeatShift == 1)
        #expect(PendingAnalysisEdits.load(b.paths)["youtube:yt01abcdefg"] == nil)
        _ = fx
    }

    static func count(_ store: LibraryStore, _ sql: String, _ arguments: StatementArguments = []) throws -> Int {
        try store.db.read { try Int.fetchOne($0, sql: sql, arguments: arguments) } ?? 0
    }

    static func positions(_ store: LibraryStore, _ playlist: String) throws -> [String] {
        try store.db.read { db in
            try String.fetchAll(db, sql: "SELECT track_id FROM playlist_item WHERE playlist_id = ? ORDER BY position",
                                arguments: [playlist])
        }
    }
}
