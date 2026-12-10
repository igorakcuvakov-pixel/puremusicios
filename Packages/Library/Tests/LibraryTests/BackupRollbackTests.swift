import Foundation
import GRDB
import Testing
import Core
@testable import Library

/// Импорт транзакционный (план 23): сбой на любом шаге — библиотека как была, скопированные файлы убраны,
/// ждущих правок анализа нет.
@Suite(.serialized, .cleansTemp)
struct BackupRollbackTests {
    /// Копия A с одной испорченной строкой журнала (она ляжет последней из доменных — после файлов и треков).
    static func corruptPackage(level: BackupLevel) throws -> BackupPackage {
        let a = try backupStore("rollback-a")
        try buildRealisticLibrary(a)
        let folder = try LibraryExporter.export(store: a, level: level, into: TempFiles.url("rollback-out"))
        let url = folder.appending(path: LibraryBackup.fileName)
        var backup = try LibraryBackup.decode(Data(contentsOf: url))
        var plays = backup.rows("plays")
        plays[plays.count - 1]["end_reason"] = .string("exploded")
        backup.tables["plays"] = plays
        try backup.encoded().write(to: url)
        return try BackupPackage.open(folder, scratch: TempFiles.url("rollback-scratch"))
    }

    static func state(_ store: LibraryStore) throws -> ([String: [BackupRow]], [String: Data], Int) {
        let jobs = try store.db.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM download_job") } ?? 0
        return (try tables(store), try libraryFiles(store), jobs)
    }

    @Test(arguments: ImportMode.allCases, [BackupLevel.full, .data])
    func corruptRowRollsEverythingBack(mode: ImportMode, level: BackupLevel) throws {
        let package = try Self.corruptPackage(level: level)
        let (b, _) = try BackupReplaceTests.ownLibrary()
        let before = try Self.state(b)
        #expect(throws: BackupError.self) { try b.importBackup(package, mode: mode) }
        let after = try Self.state(b)
        #expect(after.0 == before.0, "строки базы")
        #expect(after.1 == before.1, "файлы Music и Covers")
        #expect(after.2 == before.2, "очередь загрузок")
        #expect(PendingAnalysisEdits.load(b.paths).isEmpty)
        let music = try FileManager.default.contentsOfDirectory(atPath: b.paths.musicDir.path(percentEncoded: false))
        #expect(!music.contains { FileNaming.isTemporary($0) }, "временных файлов не осталось")
        #expect(!FileManager.default.fileExists(atPath: SnapshotStore.recoveredDir(paths: b.paths).path(percentEncoded: false)))
        // Предпросмотр той же копии — та же ошибка, честно и заранее.
        #expect(throws: BackupError.self) { try b.previewImport(package, mode: mode) }
    }

    /// Файл копии подменён (тот же размер, другие байты): SHA-256 не сошёлся — ничего не легло.
    @Test func tamperedFileIsRefused() throws {
        let a = try backupStore("rollback-a")
        try buildRealisticLibrary(a)
        let folder = try LibraryExporter.export(store: a, level: .full, into: TempFiles.url("rollback-out"))
        let package = try BackupPackage.open(folder, scratch: TempFiles.url("rollback-scratch"))
        let victim = try #require(package.backup.files.music.last)
        try randomBytes(Int(victim.sizeBytes)).write(to: folder.appending(path: victim.path))
        let b = try backupStore("rollback-b")
        let before = try Self.state(b)
        #expect(throws: BackupError.fileMismatch(victim.path)) { try b.importBackup(package, mode: .merge) }
        let after = try Self.state(b)
        #expect(after.0 == before.0 && after.1 == before.1 && after.2 == before.2)
    }

    /// Отмена посреди копирования файлов: ничего не легло, скопированное убрано.
    @Test func cancelMidCopyLeavesNothing() throws {
        let a = try backupStore("rollback-a")
        try buildRealisticLibrary(a)
        let folder = try LibraryExporter.export(store: a, level: .full, into: TempFiles.url("rollback-out"))
        let package = try BackupPackage.open(folder, scratch: TempFiles.url("rollback-scratch"))
        let (b, _) = try BackupReplaceTests.ownLibrary()
        let before = try Self.state(b)
        let calls = Counter()
        let steps = Recorder()
        #expect(throws: BackupError.cancelled) {
            try b.importBackup(package, mode: .merge, isCancelled: { calls.increment() > 5 }, progress: { steps.append($0) })
        }
        #expect(steps.all.count >= 5, "файлы успели скопироваться — и убраны")
        let after = try Self.state(b)
        #expect(after.0 == before.0 && after.1 == before.1 && after.2 == before.2)
    }

    /// Строка общего пути (будущая таблица), которая не ложится, — пропускается и считается, импорт идёт дальше.
    @Test func badGenericRowIsSkippedAndCounted() throws {
        let a = try backupStore("rollback-a")
        try buildRealisticLibrary(a)
        var backup = try a.exportBackup(level: .data)
        backup.tables["future_strict"] = [["id": .int(1), "value": .int(5)], ["id": .int(2), "value": .null],
                                          ["id": .int(3), "value": .int(7)]]
        let b = try backupStore("rollback-b")
        try b.db.write { db in
            try db.execute(sql: "CREATE TABLE future_strict (id INTEGER PRIMARY KEY, value INT NOT NULL)")
        }
        let report = try b.importBackup(BackupPackage(backup: backup, root: TempFiles.url("rollback-root")), mode: .merge)
        #expect(report.summary.otherTables["future_strict"] == 2)
        #expect(report.summary.skippedRows == 1)
        #expect(try b.db.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM future_strict") } == 2)
    }
}
