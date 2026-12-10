import Foundation

/// Раскладка хранилища на телефоне (§4.1 спеки). В тестах — init(root:) во временной папке.
public struct StoragePaths: Sendable, Equatable {
    public let documents: URL
    public let applicationSupport: URL
    public let caches: URL

    public init(documents: URL, applicationSupport: URL, caches: URL) {
        self.documents = documents
        self.applicationSupport = applicationSupport
        self.caches = caches
    }

    /// root/Documents, root/Library/Application Support, root/Library/Caches — как в контейнере приложения.
    public init(root: URL) {
        self.init(documents: root.appending(path: "Documents", directoryHint: .isDirectory),
                  applicationSupport: root.appending(path: "Library/Application Support", directoryHint: .isDirectory),
                  caches: root.appending(path: "Library/Caches", directoryHint: .isDirectory))
    }

    /// Папки контейнера приложения.
    public static func app() -> StoragePaths {
        StoragePaths(documents: .documentsDirectory, applicationSupport: .applicationSupportDirectory,
                     caches: .cachesDirectory)
    }

    /// Documents/Music — видна в «Файлах».
    public var musicDir: URL { documents.appending(path: "Music") }
    public var databaseURL: URL { applicationSupport.appending(path: "library.sqlite") }
    public var coversDir: URL { applicationSupport.appending(path: "Covers") }
    public var stagingDir: URL { caches.appending(path: "Staging") }
    /// Caches/Streams — общее хранилище байтов потоков (план 19). Система может очистить его при нехватке места.
    public var streamsDir: URL { caches.appending(path: "Streams") }
    /// Documents/Backup — копии базы перед миграцией (§6 спеки), видны в «Файлах».
    public var backupDir: URL { documents.appending(path: "Backup") }

    /// Covers/<sha256>.heic — 1200 px.
    public func coverURL(sha256: String) -> URL { coversDir.appending(path: "\(sha256).heic") }
    /// Covers/<sha256>_t.heic — 200 px.
    public func coverThumbURL(sha256: String) -> URL { coversDir.appending(path: "\(sha256)_t.heic") }

    /// Covers/playlist-<id>.jpg — своя обложка плейлиста (до 1200 px); файла нет — коллаж.
    public func playlistCoverURL(id: String) -> URL { coversDir.appending(path: "playlist-\(id).jpg") }

    /// rel_path из базы ("Music/f001.caf") → URL. Пути в базе относительные: контейнер меняет путь при обновлении.
    public func url(forRelativePath relativePath: String) -> URL {
        documents.appending(path: relativePath)
    }

    /// URL внутри Documents → "Music/f001.caf"; nil, если файл вне Documents.
    public func relativePath(of url: URL) -> String? {
        let base = documents.resolvingSymlinksInPath().path(percentEncoded: false)
        let full = url.resolvingSymlinksInPath().path(percentEncoded: false)
        let prefix = base.hasSuffix("/") ? base : base + "/"
        guard full.hasPrefix(prefix) else { return nil }
        return String(full.dropFirst(prefix.count))
    }

    public func createDirectories() throws {
        for dir in [musicDir, applicationSupport, coversDir, stagingDir, streamsDir] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }
}
