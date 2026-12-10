import CryptoKit
import Foundation
import GRDB
import Core

/// Ход экспорта или импорта: байты файлов.
public struct BackupProgress: Equatable, Sendable {
    public var doneBytes: Int64
    public var totalBytes: Int64
    public var doneFiles: Int
    public var totalFiles: Int

    public init(doneBytes: Int64 = 0, totalBytes: Int64 = 0, doneFiles: Int = 0, totalFiles: Int = 0) {
        self.doneBytes = doneBytes
        self.totalBytes = totalBytes
        self.doneFiles = doneFiles
        self.totalFiles = totalFiles
    }

    public var fraction: Double { totalBytes > 0 ? min(1, Double(doneBytes) / Double(totalBytes)) : 0 }
}

/// Сколько займёт экспорт.
public struct BackupEstimate: Equatable, Sendable {
    public var jsonBytes: Int64
    public var coverBytes: Int64
    public var musicBytes: Int64
    public var tracks: Int
    /// Треки без файла, которые можно перекачать (для подписи «Только данные»).
    public var redownloadable: Int

    public func total(_ level: BackupLevel) -> Int64 {
        jsonBytes + (level.includesCovers ? coverBytes : 0) + (level.includesMusic ? musicBytes : 0)
    }
}

/// Экспорт в папку `Plastinka-YYYY-MM-DD/`: `library.json`, `covers/` (уровень ≥ «обложки»), `music/` («полный»).
/// Файлы копируются клоном APFS (`copyItem`), у звука считается SHA-256 для проверки при импорте. `library.json`
/// пишется последним — с готовым манифестом. Отмена или сбой — папка удаляется целиком.
public enum LibraryExporter {
    /// `Plastinka-2026-12-06` по местной дате.
    public static func folderName(for date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "Plastinka-%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// Размеры по уровням: JSON — по-настоящему закодированный документ, обложки и музыка — по файлам на диске.
    public static func estimate(store: LibraryStore) throws -> BackupEstimate {
        let backup = try store.exportBackup(level: .full)
        let json = Int64(try backup.encoded().count)
        let plan = try FilePlan(store: store)
        let tracks = backup.rows("track").count
        return BackupEstimate(jsonBytes: json,
                              coverBytes: (plan.covers + plan.playlistCovers.map(\.file)).reduce(0) { $0 + $1.size },
                              musicBytes: plan.music.reduce(0) { $0 + $1.size }, tracks: tracks,
                              redownloadable: backup.sources.filter(\.redownloadable).count)
    }

    /// Экспорт в `parent` (папка создаётся, если её нет). Возвращает папку копии.
    @discardableResult
    public static func export(store: LibraryStore, level: BackupLevel, into parent: URL, appVersion: String? = nil,
                              appBuild: String? = nil, settings: BackupValue? = nil, equalizer: BackupValue? = nil,
                              sections: [String: BackupValue] = [:], now: Date = .now, calendar: Calendar = .current,
                              isCancelled: @Sendable () -> Bool = { Task.isCancelled },
                              progress: @Sendable (BackupProgress) -> Void = { _ in }) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let folder = uniqueFolder(parent.appending(path: folderName(for: now, calendar: calendar), directoryHint: .isDirectory))
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            var backup = try store.exportBackup(level: level, appVersion: appVersion, appBuild: appBuild,
                                                settings: settings, equalizer: equalizer, sections: sections, now: now)
            let plan = try FilePlan(store: store)
            let covers = level.includesCovers ? plan.covers : []
            let playlistCovers = level.includesCovers ? plan.playlistCovers : []
            let music = level.includesMusic ? plan.music : []
            var state = BackupProgress(totalBytes: (covers + playlistCovers.map(\.file) + music).reduce(0) { $0 + $1.size },
                                       totalFiles: covers.count + playlistCovers.count + music.count)
            progress(state)
            func step(_ size: Int64) throws {
                state.doneBytes += size
                state.doneFiles += 1
                progress(state)
                if isCancelled() { throw BackupError.cancelled }
            }
            if !covers.isEmpty || !playlistCovers.isEmpty {
                try fm.createDirectory(at: folder.appending(path: "covers"), withIntermediateDirectories: true)
            }
            for cover in covers {
                let path = "covers/\(cover.url.lastPathComponent)"
                try fm.copyItem(at: cover.url, to: folder.appending(path: path))
                backup.files.covers.append(path)
                try step(cover.size)
            }
            for (playlistID, cover) in playlistCovers {
                let path = "covers/\(cover.url.lastPathComponent)"
                try fm.copyItem(at: cover.url, to: folder.appending(path: path))
                backup.files.playlistCovers[playlistID] = path
                try step(cover.size)
            }
            if !music.isEmpty {
                try fm.createDirectory(at: folder.appending(path: "music"), withIntermediateDirectories: true)
            }
            for file in music {
                let path = "music/\(file.url.lastPathComponent)"
                let target = folder.appending(path: path)
                try fm.copyItem(at: file.url, to: target)
                let (size, sha) = try digest(of: target)
                backup.files.music.append(BackupMusicFile(fileVersionId: file.versionID, path: path, sizeBytes: size,
                                                          sha256: sha))
                try step(file.size)
            }
            backup.counts["files.music"] = backup.files.music.count
            backup.counts["files.covers"] = backup.files.covers.count
            try backup.encoded().write(to: folder.appending(path: LibraryBackup.fileName), options: .atomic)
            return folder
        } catch {
            try? fm.removeItem(at: folder)
            throw error
        }
    }

    /// Размер и SHA-256 (hex) файла, читая кусками по 1 МБ.
    public static func digest(of url: URL) throws -> (size: Int64, sha256: String) {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        var size: Int64 = 0
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
            size += Int64(chunk.count)
        }
        return (size, hasher.finalize().map { String(format: "%02x", $0) }.joined())
    }

    /// Свободное имя: `Plastinka-2026-12-06`, `Plastinka-2026-12-06-2`, …
    static func uniqueFolder(_ url: URL) -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path(percentEncoded: false)) else { return url }
        var index = 2
        while true {
            let candidate = url.deletingLastPathComponent()
                .appending(path: "\(url.lastPathComponent)-\(index)", directoryHint: .isDirectory)
            if !fm.fileExists(atPath: candidate.path(percentEncoded: false)) { return candidate }
            index += 1
        }
    }

    /// Файлы библиотеки, которые есть на диске: обложки (`Covers/<sha>.heic`, `_t.heic`), свои обложки плейлистов,
    /// версии файлов треков.
    struct FilePlan {
        struct File {
            var url: URL
            var size: Int64
            var versionID = ""
        }

        var covers: [File] = []
        var playlistCovers: [(id: String, file: File)] = []
        var music: [File] = []

        init(store: LibraryStore) throws {
            let paths = store.paths
            let (shas, playlists, versions) = try store.db.read { db in
                (try String.fetchAll(db, sql: "SELECT sha256 FROM cover ORDER BY rowid"),
                 try String.fetchAll(db, sql: "SELECT id FROM playlist ORDER BY rowid"),
                 try Row.fetchAll(db, sql: "SELECT id, rel_path FROM file_version ORDER BY rowid"))
            }
            for sha in shas {
                for url in [paths.coverURL(sha256: sha), paths.coverThumbURL(sha256: sha)] {
                    if let size = Self.size(url) { covers.append(File(url: url, size: size)) }
                }
            }
            for id in playlists {
                let url = paths.playlistCoverURL(id: id)
                if let size = Self.size(url) { playlistCovers.append((id, File(url: url, size: size))) }
            }
            for row in versions {
                let relative: String = row["rel_path"]
                let url = paths.url(forRelativePath: relative)
                if let size = Self.size(url) { music.append(File(url: url, size: size, versionID: row["id"])) }
            }
        }

        static func size(_ url: URL) -> Int64? {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false)),
                  (attributes[.type] as? FileAttributeType) == .typeRegular else { return nil }
            return (attributes[.size] as? NSNumber)?.int64Value
        }
    }
}

/// Системный zip папки (`NSFileCoordinator.forUploading`) — без сторонних зависимостей.
public enum BackupZip {
    /// Архив папки в `destination` (перезаписывается). Внутри — папка целиком: `Plastinka-…/library.json`.
    public static func zip(folder: URL, to destination: URL) throws {
        let fm = FileManager.default
        try? fm.removeItem(at: destination)
        var coordinationError: NSError?
        var moveError: Error?
        NSFileCoordinator().coordinate(readingItemAt: folder, options: .forUploading, error: &coordinationError) { zipURL in
            do {
                try fm.copyItem(at: zipURL, to: destination)
            } catch {
                moveError = error
            }
        }
        if let error = coordinationError ?? moveError { throw error }
    }
}
