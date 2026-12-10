import Foundation
import GRDB
import Testing
import Core
@testable import Library

/// План 26 в копии (план 23): вид, ручной флаг, позиция и «прослушано» едут столбцами `track` (общий путь новых
/// столбцов) — полный уровень восстанавливает их как были, уровень «Только данные» отдаёт их скачанному, «Объединить»
/// берёт ручной выбор копии и более свежую позицию.
@Suite(.serialized, .cleansTemp)
struct BackupPodcastTests {
    static let t0 = Date(timeIntervalSince1970: 1_796_500_000)

    /// A: интервью (авто-подкаст, позиция 25:00), лекция («Перевести в подкасты», прослушано), длинная песня
    /// («Вернуть в музыку»), обычная песня.
    static func libraryA() throws -> (LibraryStore, [String: String]) {
        let a = try backupStore("pod-a")
        var ids: [String: String] = [:]
        ids["talk"] = try addTrack(a, title: "Интервью", artist: "Канал", album: nil, providerID: "talk0000001",
                                   at: t0)
        ids["lecture"] = try addTrack(a, title: "Лекция", artist: "Канал", album: nil, providerID: "lect0000001",
                                      at: t0.addingTimeInterval(1))
        ids["prog"] = try addTrack(a, title: "Close to the Edge", artist: "Yes", album: "Close to the Edge",
                                   providerID: "prog0000001", at: t0.addingTimeInterval(2), albumBrowseID: "MPREb_cte")
        ids["song"] = try addTrack(a, title: "Кукушка", artist: "Кино", album: nil, providerID: "song0000001",
                                   at: t0.addingTimeInterval(3))
        try a.applyAutoKind(trackID: ids["talk"]!, .podcast)
        try a.savePodcastPosition(trackID: ids["talk"]!, seconds: 1_500.5, at: t0.addingTimeInterval(100))
        try a.setKind(trackID: ids["lecture"]!, .podcast)
        try a.setPlayed(trackID: ids["lecture"]!, true, at: t0.addingTimeInterval(200))
        try a.setKind(trackID: ids["prog"]!, .music)
        return (a, ids)
    }

    /// Состояние подкаста трека по источнику: вид, ручной, позиция, когда, прослушано.
    static func states(_ store: LibraryStore) throws -> [String: String] {
        try store.db.read { db in
            var result: [String: String] = [:]
            for row in try Row.fetchAll(db, sql: """
                SELECT p.provider_id, t.kind, t.kind_manual, t.resume_seconds, t.resume_at, t.played
                FROM track t JOIN passport p ON p.track_id = t.id
                """) {
                let seconds: Double? = row["resume_seconds"]
                let at: Double? = row["resume_at"]
                result[row["provider_id"]] = [row["kind"] as String, "\(row["kind_manual"] as Int)",
                                              seconds.map { "\($0)" } ?? "-", at.map { "\($0)" } ?? "-",
                                              "\(row["played"] as Int)"].joined(separator: "|")
            }
            return result
        }
    }

    @Test(arguments: ImportMode.allCases)
    func fullBackupRestoresKindManualPositionAndPlayed(mode: ImportMode) throws {
        let (a, _) = try Self.libraryA()
        let expected = try Self.states(a)
        #expect(expected["talk0000001"] == "podcast|0|1500.5|\(Self.t0.timeIntervalSince1970 + 100)|0")
        #expect(expected["lect0000001"] == "podcast|1|-|\(Self.t0.timeIntervalSince1970 + 200)|1")
        #expect(expected["prog0000001"] == "music|1|-|-|0")
        let folder = try LibraryExporter.export(store: a, level: .full, into: TempFiles.url("pod-out"))
        let package = try BackupPackage.open(folder, scratch: TempFiles.url("pod-scratch"))
        // Столбцы в library.json — у строк `track`.
        let talkRow = try #require(package.backup.rows("track").first { $0.string("title") == "Интервью" })
        #expect(talkRow.string("kind") == "podcast" && talkRow.int("kind_manual") == 0)
        #expect(talkRow.double("resume_seconds") == 1_500.5 && talkRow.int("played") == 0)

        let b = try backupStore("pod-b")
        try b.importBackup(package, mode: mode)
        #expect(try Self.states(b) == expected)
        #expect(try b.allTracks().filter(\.isPodcast).map(\.title).sorted() == ["Интервью", "Лекция"])
    }

    /// «Только данные»: ожидающий из копии несёт вид и позицию; скачанный получает ручной вид и продолжение, даже если
    /// загрузка решила по правилу иначе.
    @Test func dataBackupHandsPodcastStateToTheDownloadedTrack() throws {
        let (a, _) = try Self.libraryA()
        let folder = try LibraryExporter.export(store: a, level: .data, into: TempFiles.url("pod-out"))
        let package = try BackupPackage.open(folder.appending(path: LibraryBackup.fileName),
                                             scratch: TempFiles.url("pod-scratch"))
        let b = try backupStore("pod-b")
        try b.importBackup(package, mode: .merge)
        while true {
            let jobs = try b.takeDownloadJobs(limit: 5)
            if jobs.isEmpty { break }
            for job in jobs {
                let pending = job.pending
                let temporary = FileNaming.temporaryURL(base: b.paths.musicDir.appending(path: UUID().uuidString.lowercased()),
                                                        ext: "caf")
                try FileManager.default.createDirectory(at: b.paths.musicDir, withIntermediateDirectories: true)
                try randomBytes(500).write(to: temporary)
                let version = PackedVersion(id: temporary.deletingPathExtension().deletingPathExtension().lastPathComponent,
                                            temporaryURL: temporary, codec: .opus, kbps: 64, mode: .remux,
                                            step: .economy, sizeBytes: 500, loudnessLUFS: -9, peakDB: -0.5, gainDB: -5)
                // Загрузка сама — всё музыка (как если бы авто-правило было выключено).
                let track = NewTrack(title: pending.title, artistName: pending.artistName, albumTitle: pending.albumTitle,
                                     durationMs: pending.durationMs,
                                     passport: Passport(provider: pending.provider, providerID: pending.providerID,
                                                        source: SourceInfo(codec: .opus, container: .webm, kbps: 137,
                                                                           lossless: false, sampleRate: 48_000),
                                                        fetchedAt: .now),
                                     cover: nil, albumBrowseID: pending.albumBrowseID, kind: .music)
                let id = try b.commitVersion(version, newTrack: track)
                #expect(try b.settlePending(provider: pending.provider, providerID: pending.providerID, into: id))
                try b.finishDownloadJob(provider: pending.provider, providerID: pending.providerID, .done)
            }
        }
        let states = try Self.states(b)
        // Ручные — как в копии; продолжение и «прослушано» — тоже.
        #expect(states["lect0000001"] == "podcast|1|-|\(Self.t0.timeIntervalSince1970 + 200)|1")
        #expect(states["prog0000001"] == "music|1|-|-|0")
        #expect(states["talk0000001"]?.hasSuffix("|1500.5|\(Self.t0.timeIntervalSince1970 + 100)|0") == true)
    }

    /// «Объединить» в библиотеку, где те же треки уже есть: ручной выбор копии побеждает наш авто-вид, своё ручное
    /// остаётся; позиция — у того, кто записал её позже.
    @Test func mergeTakesBackupManualKindAndTheNewerPosition() throws {
        let (a, _) = try Self.libraryA()
        let folder = try LibraryExporter.export(store: a, level: .full, into: TempFiles.url("pod-out"))
        let package = try BackupPackage.open(folder, scratch: TempFiles.url("pod-scratch"))

        // B: те же источники, своё прошлое.
        let b = try backupStore("pod-b")
        let talk = try addTrack(b, title: "Интервью", artist: "Канал", album: nil, providerID: "talk0000001", at: Self.t0)
        let lecture = try addTrack(b, title: "Лекция", artist: "Канал", album: nil, providerID: "lect0000001", at: Self.t0)
        let prog = try addTrack(b, title: "Close to the Edge", artist: "Yes", album: nil, providerID: "prog0000001",
                                at: Self.t0)
        try b.applyAutoKind(trackID: talk, .podcast)
        try b.savePodcastPosition(trackID: talk, seconds: 2_000, at: Self.t0.addingTimeInterval(500))   // позже копии
        try b.applyAutoKind(trackID: lecture, .music)                                                   // авто
        try b.setKind(trackID: prog, .podcast)                                                           // своё ручное

        try b.importBackup(package, mode: .merge)
        let states = try Self.states(b)
        #expect(states["talk0000001"] == "podcast|0|2000.0|\(Self.t0.timeIntervalSince1970 + 500)|0")
        #expect(states["lect0000001"] == "podcast|1|-|\(Self.t0.timeIntervalSince1970 + 200)|1")
        #expect(states["prog0000001"] == "podcast|1|-|-|0")
    }
}
