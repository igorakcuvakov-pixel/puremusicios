import Foundation
import GRDB
import Testing
import Core
@testable import Library

/// Снимки базы (план 07, задача 1): виды, ротация, недельный по сроку, список, отложенное восстановление.
@Suite(.serialized, .cleansTemp)
struct SnapshotTests {
    let day: TimeInterval = 24 * 3600
    let t0 = Date(timeIntervalSince1970: 1_796_493_731)      // 2026-12-05

    func store() throws -> LibraryStore {
        try LibraryStore(paths: StoragePaths(root: TempFiles.url("snap")))
    }

    func addTrack(_ store: LibraryStore, _ name: String) throws -> String {
        try store.commitVersion(.sample(id: name, temporaryURL: makeTemporaryFile(store, name: name)),
                                newTrack: .kino(videoID: name))
    }

    func names(_ store: LibraryStore) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: store.paths.backupDir.path(percentEncoded: false)).sorted()
    }

    @Test func weeklySnapshotIsAReadableCopy() throws {
        let store = try store()
        _ = try addTrack(store, "a")
        _ = try addTrack(store, "b")
        let url = try SnapshotStore.snapshot(of: store, kind: .weekly, now: t0)
        #expect(url.lastPathComponent == "library-2026-12-05-180211-weekly.sqlite")
        let count = try SnapshotStore.readOnly(url) { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM track") }
        #expect(count == 2)
        // самостоятельный файл без WAL: рядом нет -wal/-shm, журнал — delete
        let files = try names(store)
        #expect(files == [url.lastPathComponent])
        let mode = try SnapshotStore.readOnly(url) { try String.fetchOne($0, sql: "PRAGMA journal_mode") }
        #expect(mode == "delete")
    }

    @Test func rotationKeepsLastFourWeeklyAndLeavesOtherKinds() throws {
        let store = try store()
        try SnapshotStore.snapshot(of: store, kind: .beforeRepack, now: t0)
        try Data("x".utf8).write(to: store.paths.backupDir.appending(path: "pre-migration-v7.sqlite"))
        for i in 0..<5 { try SnapshotStore.snapshot(of: store, kind: .weekly, now: t0.addingTimeInterval(Double(i) * 8 * day)) }
        let weekly = try names(store).filter { $0.hasSuffix("-weekly.sqlite") }
        #expect(weekly.count == 4)
        #expect(!weekly.contains(SnapshotStore.fileName(kind: .weekly, date: t0)))       // самый старый ушёл
        #expect(try names(store).contains(SnapshotStore.fileName(kind: .beforeRepack, date: t0)))
        #expect(try names(store).contains("pre-migration-v7.sqlite"))
    }

    @Test func manualSnapshotsRotateSeparately() throws {
        let store = try store()
        try SnapshotStore.snapshot(of: store, kind: .weekly, now: t0)
        for i in 0..<6 { try SnapshotStore.snapshot(of: store, kind: .manual, now: t0.addingTimeInterval(Double(i + 1) * 60)) }
        #expect(try names(store).filter { $0.hasSuffix("-manual.sqlite") }.count == 4)
        #expect(try names(store).filter { $0.hasSuffix("-weekly.sqlite") }.count == 1)
    }

    @Test func weeklyIsTakenOnlyWhenDue() throws {
        let store = try store()
        #expect(try SnapshotStore.takeWeeklyIfDue(store: store, now: t0) != nil)               // нет снимков
        #expect(try SnapshotStore.takeWeeklyIfDue(store: store, now: t0.addingTimeInterval(3 * day)) == nil)
        #expect(try SnapshotStore.takeWeeklyIfDue(store: store, now: t0.addingTimeInterval(8 * day)) != nil)
        #expect(try names(store).filter { $0.hasSuffix("-weekly.sqlite") }.count == 2)
    }

    @Test func beforeRiskyKeepsLastThree() throws {
        let store = try store()
        for i in 0..<4 { try SnapshotStore.beforeRisky(store, now: t0.addingTimeInterval(Double(i) * 60)) }
        let risky = try names(store).filter { $0.hasSuffix("-before-repack.sqlite") }
        #expect(risky.count == 3)
        #expect(!risky.contains(SnapshotStore.fileName(kind: .beforeRepack, date: t0)))
    }

    @Test func listIsNewestFirstAndSurvivesCorruptFiles() throws {
        let store = try store()
        _ = try addTrack(store, "a")
        try SnapshotStore.snapshot(of: store, kind: .weekly, now: t0)
        try SnapshotStore.snapshot(of: store, kind: .beforeRepack, now: t0.addingTimeInterval(day))
        let broken = store.paths.backupDir.appending(path: SnapshotStore.fileName(kind: .manual, date: t0.addingTimeInterval(2 * day)))
        try Data(repeating: 0x41, count: 4_096).write(to: broken)
        let list = SnapshotStore.list(paths: store.paths)
        #expect(list.map(\.kind) == [.manual, .beforeRepack, .weekly])
        #expect(list.map(\.trackCount) == [nil, 1, 1])
        #expect(list[2].date == t0)
        #expect(list.allSatisfy { $0.sizeBytes > 0 })
    }

    @Test func restoreAppliesOnNextLaunch() throws {
        let store = try store()
        let paths = store.paths
        _ = try addTrack(store, "a")
        _ = try addTrack(store, "b")
        try SnapshotStore.snapshot(of: store, kind: .weekly, now: t0)
        _ = try addTrack(store, "c")
        #expect(try store.allTracks().count == 3)
        let info = try #require(SnapshotStore.list(paths: paths).first)
        try SnapshotStore.stageRestore(of: info, paths: paths)
        #expect(SnapshotStore.pendingRestore(paths: paths) != nil)
        #expect(SnapshotStore.list(paths: paths).count == 1)              // ждущий файл — не снимок
        // приложение закрыли: соединения базы закрыты
        try store.db.close()

        let outcome = SnapshotStore.applyPendingRestore(paths: paths, now: t0.addingTimeInterval(60))
        #expect(outcome == .restored(snapshotDate: info.date))
        let fm = FileManager.default
        for suffix in ["-wal", "-shm"] {
            #expect(!fm.fileExists(atPath: paths.databaseURL.path(percentEncoded: false) + suffix))
        }
        #expect(SnapshotStore.pendingRestore(paths: paths) == nil)
        let before = SnapshotStore.list(paths: paths).first { $0.kind == .beforeRestore }
        #expect(before?.trackCount == 3)                                    // текущая база сохранена
        let reopened = try LibraryStore(paths: paths)
        #expect(try reopened.allTracks().count == 2)
    }

    @Test func cancelledRestoreLeavesDatabaseAlone() throws {
        let store = try store()
        _ = try addTrack(store, "a")
        try SnapshotStore.snapshot(of: store, kind: .weekly, now: t0)
        try SnapshotStore.stageRestore(of: try #require(SnapshotStore.list(paths: store.paths).first), paths: store.paths)
        SnapshotStore.cancelPendingRestore(paths: store.paths)
        #expect(SnapshotStore.applyPendingRestore(paths: store.paths) == RestoreOutcome.none)
    }

    @Test func missingFilesAreCounted() throws {
        let store = try store()
        _ = try addTrack(store, "a")
        _ = try addTrack(store, "b")
        try SnapshotStore.snapshot(of: store, kind: .weekly, now: t0)
        try FileManager.default.removeItem(at: store.paths.musicDir.appending(path: "b.caf"))
        let info = try #require(SnapshotStore.list(paths: store.paths).first)
        #expect(SnapshotStore.missingFileCount(in: info, paths: store.paths) == 1)
    }

    @Test func brokenPendingRestoreKeepsDatabase() throws {
        let store = try store()
        let paths = store.paths
        _ = try addTrack(store, "a")
        try store.db.close()
        let pending = paths.backupDir.appending(path: SnapshotStore.pendingPrefix + "library-2026-12-05-180211-weekly.sqlite")
        try FileManager.default.createDirectory(at: paths.backupDir, withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: 4_096).write(to: pending)

        let outcome = SnapshotStore.applyPendingRestore(paths: paths)
        guard case .failed(let reason) = outcome else { Issue.record("ожидали .failed, а не \(outcome)"); return }
        #expect(reason == "Копия не читается, база осталась прежней")
        #expect(!FileManager.default.fileExists(atPath: pending.path(percentEncoded: false)))
        #expect(try LibraryStore(paths: paths).allTracks().count == 1)
    }

    @Test func sweepAfterRestoreKeepsOrphans() throws {
        let store = try store()
        let music = store.paths.musicDir
        try Data([1]).write(to: music.appending(path: "newer.caf"))
        _ = try makeTemporaryFile(store, name: "half")
        let report = try StartupSweep.run(store: store, removeOrphans: false)
        #expect(report == StartupSweep.Report(temporary: 1, orphans: 0, staging: 0))
        #expect(FileManager.default.fileExists(atPath: music.appending(path: "newer.caf").path(percentEncoded: false)))
    }

    @Test func preMigrationCopiesAreListedAndReadable() throws {
        let paths = StoragePaths(root: TempFiles.url("snapmig"))
        try paths.createDirectories()
        let migrations = Schema.migrator().migrations
        let pool = try DatabasePool(path: paths.databaseURL.path(percentEncoded: false))
        try Schema.migrator().migrate(pool, upTo: migrations[migrations.count - 2])
        try pool.close()
        _ = try LibraryStore(paths: paths)                                   // последняя миграция → pre-migration-<v>
        let list = SnapshotStore.list(paths: paths)
        #expect(list.map(\.kind) == [.preMigration])
        #expect(list.first?.trackCount == 0)
        let files = try FileManager.default.contentsOfDirectory(atPath: paths.backupDir.path(percentEncoded: false))
        #expect(files == ["pre-migration-\(migrations.last!).sqlite"])         // чтение не оставляет -shm/-wal
    }

    @Test func filesNewerThanTheSnapshotAreSetAsideNotDeleted() throws {
        let store = try store()
        _ = try addTrack(store, "a")
        let music = store.paths.musicDir
        try Data([1]).write(to: music.appending(path: "newer.caf"))
        _ = try makeTemporaryFile(store, name: "half")
        #expect(try SnapshotStore.setAsideUnreferencedMusic(store: store) == 1)
        let recovered = SnapshotStore.recoveredDir(paths: store.paths)
        #expect(FileManager.default.fileExists(atPath: recovered.appending(path: "newer.caf").path(percentEncoded: false)))
        // следующая обычная уборка их уже не видит
        let report = try StartupSweep.run(store: store)
        #expect(report.orphans == 0 && report.temporary == 1)
        #expect(FileManager.default.fileExists(atPath: recovered.appending(path: "newer.caf").path(percentEncoded: false)))
        #expect(try FileManager.default.contentsOfDirectory(atPath: music.path(percentEncoded: false)) == ["a.caf"])
    }
}
