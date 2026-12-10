import Foundation
import GRDB
import Core

/// Открытая копия: документ и папка, где рядом лежат `covers/` и `music/`.
public struct BackupPackage: Sendable {
    public var backup: LibraryBackup
    /// Папка с `library.json`. Выбран один `library.json` — его папка (файлов рядом может не быть).
    public var root: URL

    public init(backup: LibraryBackup, root: URL) {
        self.backup = backup
        self.root = root
    }

    /// `library.json`, папка экспорта (или папка с одной такой папкой внутри) или `.zip` (распаковывается в `scratch`).
    public static func open(_ url: URL, scratch: URL) throws -> BackupPackage {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDirectory) else {
            throw BackupError.missingLibraryJSON
        }
        if isDirectory.boolValue { return try openFolder(url) }
        if try isZip(url) {
            try ZipArchive(url: url).extractAll(to: scratch)
            return try openFolder(scratch)
        }
        let data = try Data(contentsOf: url)
        return BackupPackage(backup: try LibraryBackup.decode(data), root: url.deletingLastPathComponent())
    }

    static func openFolder(_ folder: URL) throws -> BackupPackage {
        let fm = FileManager.default
        var candidates = [folder]
        let children = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey],
                                                     options: [.skipsHiddenFiles])) ?? []
        candidates += children.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .filter { $0.lastPathComponent != "__MACOSX" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        for candidate in candidates {
            let json = candidate.appending(path: LibraryBackup.fileName)
            if fm.fileExists(atPath: json.path(percentEncoded: false)) {
                return BackupPackage(backup: try LibraryBackup.decode(try Data(contentsOf: json)), root: candidate)
            }
        }
        throw BackupError.missingLibraryJSON
    }

    /// Сигнатура `PK\u{3}\u{4}` (или пустой архив `PK\u{5}\u{6}`).
    static func isZip(_ url: URL) throws -> Bool {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let head = try handle.read(upToCount: 4) ?? Data()
        return head.count == 4 && head[head.startIndex] == 0x50 && head[head.startIndex + 1] == 0x4B
            && (head[head.startIndex + 2] == 3 || head[head.startIndex + 2] == 5)
    }

    func url(_ relative: String) -> URL? {
        guard let safe = try? ZipArchive.safeURL(relative, in: root) else { return nil }
        return safe
    }

    func fileSize(_ relative: String) -> Int64? {
        url(relative).flatMap { LibraryExporter.FilePlan.size($0) }
    }
}

/// Итог импорта.
public struct ImportReport: Equatable, Sendable {
    public var summary: ImportSummary
    public var filesCopied = 0
    public var bytesCopied: Int64 = 0
    /// «Заменить всё»: снимок базы до замены (`before-import`).
    public var snapshot: URL?
    /// «Заменить всё»: файлы треков, которых не было в копии, — в `Documents/Recovered`.
    public var setAside = 0
    /// Своих обложек плейлистов не скопировалось (импорт это не останавливает).
    public var playlistCoverFailures = 0
}

/// План 23: импорт резервной копии. Порядок: («Заменить» — снимок) → файлы во временные имена, проверка размера
/// и SHA-256, имя версии → одна транзакция (план пересчитывается внутри неё) → после: лишние скопированные файлы прочь,
/// ждущие правки анализа, («Заменить» — сироты Music в Recovered), свои обложки плейлистов. Сбой до конца транзакции —
/// скопированное удаляется, база как была.
extension LibraryStore {
    /// Предпросмотр: тот же проход импорта в транзакции, которая откатывается. Файлы не копируются: годны те, что
    /// лежат в копии с размером из манифеста.
    public func previewImport(_ package: BackupPackage, mode: ImportMode, now: Date = .now) throws -> ImportSummary {
        let music = plannedMusic(package)
        let covers = availableCovers(package, includingPackage: true)
        return try dryRun(package.backup, mode: mode, music: music, covers: covers, now: now).summary
    }

    @discardableResult
    public func importBackup(_ package: BackupPackage, mode: ImportMode, now: Date = .now,
                             isCancelled: @Sendable () -> Bool = { false },
                             progress: @Sendable (BackupProgress) -> Void = { _ in }) throws -> ImportReport {
        let fm = FileManager.default
        var report = ImportReport(summary: ImportSummary())
        // «Заменить всё»: снимок ДО всего остального; не вышел — импорта нет.
        if mode == .replace {
            report.snapshot = try SnapshotStore.snapshot(of: self, kind: .beforeImport, now: now)
        }
        // Какие файлы нужны: сухой прогон по тем, что есть в копии.
        let planned = plannedMusic(package)
        let needed = try dryRun(package.backup, mode: mode, music: planned,
                                covers: availableCovers(package, includingPackage: true), now: now).usedMusic
        let files = package.backup.files.music.filter { needed.contains($0.fileVersionId) }
        let coverPaths = package.backup.files.covers.filter { path in
            let target = paths.coversDir.appending(path: (path as NSString).lastPathComponent)
            return !fm.fileExists(atPath: target.path(percentEncoded: false)) && package.fileSize(path) != nil
        }
        var state = BackupProgress(totalBytes: files.reduce(0) { $0 + $1.sizeBytes }
                                       + coverPaths.reduce(0) { $0 + (package.fileSize($1) ?? 0) },
                                   totalFiles: files.count + coverPaths.count)
        progress(state)
        var created: [URL] = []
        do {
            var music: [String: String] = [:]
            for file in files {
                if isCancelled() { throw BackupError.cancelled }
                let relative = try copyMusic(file, from: package, created: &created)
                music[file.fileVersionId] = relative
                state.doneBytes += file.sizeBytes
                state.doneFiles += 1
                progress(state)
            }
            try fm.createDirectory(at: paths.coversDir, withIntermediateDirectories: true)
            for path in coverPaths {
                if isCancelled() { throw BackupError.cancelled }
                guard let source = package.url(path) else { continue }
                let target = paths.coversDir.appending(path: source.lastPathComponent)
                try fm.copyItem(at: source, to: target)
                created.append(target)
                state.doneBytes += package.fileSize(path) ?? 0
                state.doneFiles += 1
                progress(state)
            }
            if isCancelled() { throw BackupError.cancelled }
            let covers = availableCovers(package, includingPackage: false)
            let backup = package.backup
            let result = try db.write { db in
                var importer = BackupImporter(db: db, backup: backup, mode: mode, music: music, covers: covers, now: now)
                return try importer.run()
            }
            report.summary = result.summary
            // После транзакции: файлы, которые не понадобились (план поменялся между прогонами), — прочь.
            for (versionID, relative) in music where !result.usedMusic.contains(versionID) {
                try? fm.removeItem(at: paths.url(forRelativePath: relative))
            }
            report.filesCopied = result.usedMusic.count + coverPaths.count
            report.bytesCopied = files.filter { result.usedMusic.contains($0.fileVersionId) }.reduce(0) { $0 + $1.sizeBytes }
            do {
                try PendingAnalysisEdits.add(result.pendingEdits, paths: paths)
            } catch {
                DebugLog.append("import analysis-edits error=\(String(reflecting: error))", paths: paths)
            }
            removeCoverFiles(result.orphanCoverSHAs, context: "import")
        } catch {
            for url in created { try? fm.removeItem(at: url) }
            throw error
        }
        if mode == .replace {
            report.setAside = (try? SnapshotStore.setAsideUnreferencedMusic(store: self)) ?? 0
        }
        report.playlistCoverFailures = copyPlaylistCovers(package, mode: mode)
        return report
    }

    // MARK: - Внутри

    func dryRun(_ backup: LibraryBackup, mode: ImportMode, music: [String: String], covers: Set<String>,
                now: Date) throws -> BackupImporter.Result {
        try db.writeWithoutTransaction { db in
            var result: BackupImporter.Result?
            try db.inTransaction {
                var importer = BackupImporter(db: db, backup: backup, mode: mode, music: music, covers: covers, now: now)
                result = try importer.run()
                return .rollback
            }
            guard let result else { throw BackupError.corrupt("предпросмотр не вышел") }
            return result
        }
    }

    /// Версии, файлы которых лежат в копии с размером из манифеста: id → будущий rel_path (для прогона).
    func plannedMusic(_ package: BackupPackage) -> [String: String] {
        var out: [String: String] = [:]
        for file in package.backup.files.music where package.fileSize(file.path) == file.sizeBytes {
            out[file.fileVersionId] = "Music/\((file.path as NSString).lastPathComponent)"
        }
        return out
    }

    /// sha256 обложек копии, файлы которых есть в Covers (и, для прогона, в папке копии).
    func availableCovers(_ package: BackupPackage, includingPackage: Bool) -> Set<String> {
        let fm = FileManager.default
        var out = Set<String>()
        for row in package.backup.rows("cover") {
            guard let sha = row.string("sha256") else { continue }
            if fm.fileExists(atPath: paths.coverURL(sha256: sha).path(percentEncoded: false)) {
                out.insert(sha)
            } else if includingPackage, package.fileSize("covers/\(sha).heic") != nil {
                out.insert(sha)
            }
        }
        return out
    }

    /// Файл версии: `Music/<id>.tmp.<ext>` → размер и SHA-256 как в манифесте → `Music/<id>.<ext>` (имя занято —
    /// новое). Возвращает rel_path. Убитое посреди приложение оставит `*.tmp.*` или файл без строки — их уберёт
    /// `StartupSweep`.
    func copyMusic(_ file: BackupMusicFile, from package: BackupPackage, created: inout [URL]) throws -> String {
        let fm = FileManager.default
        guard let source = package.url(file.path) else { throw BackupError.fileMismatch(file.path) }
        try fm.createDirectory(at: paths.musicDir, withIntermediateDirectories: true)
        let name = (file.path as NSString).lastPathComponent
        let ext = (name as NSString).pathExtension
        var base = (name as NSString).deletingPathExtension
        var final = paths.musicDir.appending(path: name)
        if fm.fileExists(atPath: final.path(percentEncoded: false)) {
            base = Self.newID()
            final = paths.musicDir.appending(path: ext.isEmpty ? base : "\(base).\(ext)")
        }
        let temporary = FileNaming.temporaryURL(base: paths.musicDir.appending(path: base), ext: ext.isEmpty ? "bin" : ext)
        try? fm.removeItem(at: temporary)
        try fm.copyItem(at: source, to: temporary)
        created.append(temporary)
        let (size, sha) = try LibraryExporter.digest(of: temporary)
        guard size == file.sizeBytes, sha == file.sha256 else { throw BackupError.fileMismatch(file.path) }
        try fm.moveItem(at: temporary, to: final)
        created.removeLast()
        created.append(final)
        guard let relative = paths.relativePath(of: final) else { throw LibraryError.outsideDocuments(name) }
        return relative
    }

    /// Свои обложки плейлистов — после транзакции, по плейлистам, которые есть: «Объединить» — где своей нет,
    /// «Заменить всё» — из копии. Возвращает, сколько не скопировалось.
    func copyPlaylistCovers(_ package: BackupPackage, mode: ImportMode) -> Int {
        let fm = FileManager.default
        let existing = Set((try? db.read { db in try String.fetchAll(db, sql: "SELECT id FROM playlist") }) ?? [])
        var failures = 0
        for (id, path) in package.backup.files.playlistCovers.sorted(by: { $0.key < $1.key }) where existing.contains(id) {
            guard let source = package.url(path), package.fileSize(path) != nil else { continue }
            let target = paths.playlistCoverURL(id: id)
            let exists = fm.fileExists(atPath: target.path(percentEncoded: false))
            guard mode == .replace || !exists else { continue }
            do {
                try fm.createDirectory(at: paths.coversDir, withIntermediateDirectories: true)
                if exists { try fm.removeItem(at: target) }
                try fm.copyItem(at: source, to: target)
            } catch {
                failures += 1
            }
        }
        return failures
    }
}
