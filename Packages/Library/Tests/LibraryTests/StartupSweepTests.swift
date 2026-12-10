import Foundation
import Testing
import Core
@testable import Library

struct StartupSweepTests {
    @Test func removesTemporaryAndOrphansKeepsCurrent() throws {
        let store = try makeStore()
        try store.commitVersion(.sample(id: "live", temporaryURL: makeTemporaryFile(store, name: "live")), newTrack: .kino())
        let music = store.paths.musicDir
        // Сбой посреди перепаковки (Example D): новая версия записана, транзакции не было.
        _ = try makeTemporaryFile(store, name: "f002")
        try Data([1]).write(to: music.appending(path: "f003.src.tmp.caf"))
        try Data([1]).write(to: music.appending(path: "orphan.caf"))

        let report = try StartupSweep.run(store: store)
        #expect(report == StartupSweep.Report(temporary: 2, orphans: 1, staging: 0))
        let left = try FileManager.default.contentsOfDirectory(atPath: music.path(percentEncoded: false))
        #expect(left == ["live.caf"])
        #expect(try store.allTracks().count == 1)
    }

    @Test func stagingOlderThanTTLIsRemoved() throws {
        let store = try makeStore()
        let now = Date(timeIntervalSince1970: 1_796_493_731)
        let old = try staged(store, "old.webm", bytes: 10, age: 73 * 3600, now: now)
        let fresh = try staged(store, "fresh.webm", bytes: 10, age: 3600, now: now)
        let report = try StartupSweep.run(store: store, now: now)
        #expect(report.staging == 1)
        #expect(!FileManager.default.fileExists(atPath: old.path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(atPath: fresh.path(percentEncoded: false)))
    }

    @Test func stagingOverCapDropsOldestFirst() throws {
        let store = try makeStore()
        let now = Date(timeIntervalSince1970: 1_796_493_731)
        let a = try staged(store, "a.webm", bytes: 100, age: 3 * 3600, now: now)
        let b = try staged(store, "b.webm", bytes: 100, age: 2 * 3600, now: now)
        let c = try staged(store, "c.webm", bytes: 100, age: 1 * 3600, now: now)
        let report = try StartupSweep.run(store: store, now: now, stagingCapBytes: 250)
        #expect(report.staging == 1)
        #expect(!FileManager.default.fileExists(atPath: a.path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(atPath: b.path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(atPath: c.path(percentEncoded: false)))
    }

    @Test func missingDirectoriesGiveEmptyReport() throws {
        let store = try makeStore()
        let fm = FileManager.default
        try fm.removeItem(at: store.paths.musicDir)
        try fm.removeItem(at: store.paths.stagingDir)
        #expect(try StartupSweep.run(store: store) == StartupSweep.Report())
    }

    @Test func subdirectoriesAndHiddenFilesInMusicAreLeftAlone() throws {
        let store = try makeStore()
        let fm = FileManager.default
        let folder = store.paths.musicDir.appending(path: "nested", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data([1]).write(to: folder.appending(path: "inner.caf"))
        let hidden = store.paths.musicDir.appending(path: ".hidden.caf")
        try Data([1]).write(to: hidden)
        let report = try StartupSweep.run(store: store)
        #expect(report == StartupSweep.Report())
        #expect(fm.fileExists(atPath: folder.appending(path: "inner.caf").path(percentEncoded: false)))
        #expect(fm.fileExists(atPath: hidden.path(percentEncoded: false)))
    }

    /// Граница TTL: строго старше — удаляется, ровно TTL — остаётся (в коде условие `>`).
    @Test func stagingExactlyAtTTLIsKeptOneSecondOverIsRemoved() throws {
        let store = try makeStore()
        let now = Date(timeIntervalSince1970: 1_796_493_731)
        let ttl: TimeInterval = 72 * 3600
        let exact = try staged(store, "exact.webm", bytes: 10, age: ttl, now: now)
        let over = try staged(store, "over.webm", bytes: 10, age: ttl + 1, now: now)
        let report = try StartupSweep.run(store: store, now: now, stagingTTL: ttl)
        #expect(report == StartupSweep.Report(staging: 1))
        #expect(FileManager.default.fileExists(atPath: exact.path(percentEncoded: false)))
        #expect(!FileManager.default.fileExists(atPath: over.path(percentEncoded: false)))
    }

    /// Файл, исчезнувший к моменту удаления, — не удаление и не сбой.
    @Test func alreadyVanishedFileIsNeitherRemovedNorFailed() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "gone-\(UUID().uuidString)")
        var report = StartupSweep.Report()
        StartupSweep.remove(url) { report.orphans += 1 } failed: { report.failed += 1 }
        #expect(report == StartupSweep.Report())
    }

    /// Сбой одного файла (папка Staging только для чтения) не рвёт уборку: остальное чистится, сбой посчитан.
    @Test func perFileRemovalFailureIsCountedAndSweepContinues() throws {
        let store = try makeStore()
        let fm = FileManager.default
        let now = Date(timeIntervalSince1970: 1_796_493_731)
        try Data([1]).write(to: store.paths.musicDir.appending(path: "orphan.caf"))
        let old1 = try staged(store, "old1.webm", bytes: 10, age: 73 * 3600, now: now)
        let old2 = try staged(store, "old2.webm", bytes: 10, age: 74 * 3600, now: now)
        let staging = store.paths.stagingDir.path(percentEncoded: false)
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: staging)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: staging) }

        let report = try StartupSweep.run(store: store, now: now)
        #expect(report == StartupSweep.Report(orphans: 1, staging: 0, failed: 2))
        #expect(fm.fileExists(atPath: old1.path(percentEncoded: false)))
        #expect(fm.fileExists(atPath: old2.path(percentEncoded: false)))
        #expect(try fm.contentsOfDirectory(atPath: store.paths.musicDir.path(percentEncoded: false)).isEmpty)
    }

    /// Не удалось прочитать БД — бросаем до любого удаления.
    @Test func unreadableDatabaseThrowsBeforeDeletingAnything() throws {
        let store = try makeStore()
        let orphan = store.paths.musicDir.appending(path: "orphan.caf")
        try Data([1]).write(to: orphan)
        try store.db.write { try $0.execute(sql: "DROP TABLE file_version") }
        #expect(throws: (any Error).self) { try StartupSweep.run(store: store) }
        #expect(FileManager.default.fileExists(atPath: orphan.path(percentEncoded: false)))
    }

    /// Нельзя вычислить относительный путь (файл вне Documents) — не сирота, не удаляется (fail-safe).
    /// Через `run` этот случай недостижим (симлинки пропускаются как не-обычные файлы), поэтому проверяем решение напрямую.
    @Test func fileWithUnknownRelativePathIsNotAnOrphan() throws {
        let store = try makeStore()
        let outside = FileManager.default.temporaryDirectory.appending(path: "outside-\(UUID().uuidString).caf")
        #expect(store.paths.relativePath(of: outside) == nil)
        #expect(!StartupSweep.isOrphan(outside, paths: store.paths, referenced: []))
        let inside = store.paths.musicDir.appending(path: "x.caf")
        #expect(StartupSweep.isOrphan(inside, paths: store.paths, referenced: []))
        #expect(!StartupSweep.isOrphan(inside, paths: store.paths, referenced: ["Music/x.caf"]))
    }

    /// План 19: хранилище байтов потоков (Caches/Streams — WebM и JSON-спутники кусков) уборка не трогает: ни старое,
    /// ни сверх предела staging, ни «ничьё» для БД. Его вытесняет только свой LRU (`ByteStore.trim`).
    @Test func byteStoreFilesAndSidecarsAreLeftAlone() throws {
        let store = try makeStore()
        let fm = FileManager.default
        defer { try? fm.removeItem(at: store.paths.documents.deletingLastPathComponent()) }
        let now = Date(timeIntervalSince1970: 1_796_493_731)
        try fm.createDirectory(at: store.paths.streamsDir, withIntermediateDirectories: true)
        let kept = try ["aqz-KE-bpKQ-251.webm", "aqz-KE-bpKQ-251.json", "x-250.webm.tmp"].map { name in
            let url = store.paths.streamsDir.appending(path: name)
            try Data(repeating: 1, count: 300).write(to: url)
            try fm.setAttributes([.modificationDate: now.addingTimeInterval(-100 * 3600)],
                                 ofItemAtPath: url.path(percentEncoded: false))
            return url
        }
        let report = try StartupSweep.run(store: store, now: now, stagingCapBytes: 100)
        #expect(report == StartupSweep.Report())
        for url in kept { #expect(fm.fileExists(atPath: url.path(percentEncoded: false))) }
    }

    func staged(_ store: LibraryStore, _ name: String, bytes: Int, age: TimeInterval, now: Date) throws -> URL {
        let url = store.paths.stagingDir.appending(path: name)
        try Data(repeating: 1, count: bytes).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-age)],
                                              ofItemAtPath: url.path(percentEncoded: false))
        return url
    }
}
