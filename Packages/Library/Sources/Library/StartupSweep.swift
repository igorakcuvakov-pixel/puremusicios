import Foundation
import Core

/// Уборка при запуске (§4.1, Example D спеки). Вызывать до создания очереди загрузок и до любой упаковки:
/// - Music/*.tmp.* — недописанные версии;
/// - Music/*, на которые не ссылается ни одна file_version, — сироты (rename прошёл, транзакции не было);
/// - Staging: старше 72 ч, затем самые старые, пока сумма больше 2 ГБ.
/// Смотрит только верхний уровень Music и Staging: кэши стемов (Caches/Stems), байтов потоков (Caches/Streams,
/// с JSON-спутниками) и клипов миксапов (Caches/MashupClips) не трогает.
public enum StartupSweep {
    public struct Report: Equatable, Sendable {
        public var temporary = 0
        public var orphans = 0
        public var staging = 0
        /// Файлы, которые не удалось удалить (кроме уже исчезнувших). Они остаются на диске до следующего запуска.
        public var failed = 0

        public init(temporary: Int = 0, orphans: Int = 0, staging: Int = 0, failed: Int = 0) {
            self.temporary = temporary
            self.orphans = orphans
            self.staging = staging
            self.failed = failed
        }
    }

    /// Бросает, только если не удалось прочитать БД или список папки (до любого удаления).
    /// Сбой удаления одного файла не прерывает уборку: он считается в `Report.failed`.
    /// Граница TTL: старше TTL удаляется, ровно TTL остаётся.
    /// `removeOrphans: false` — запуск сразу после восстановления снимка (план 07): в снимке нет треков, добавленных
    /// позже, их файлы не «ничьи» и остаются; временные `*.tmp.*` и staging убираются как обычно.
    @discardableResult
    public static func run(store: LibraryStore, now: Date = .now,
                           stagingTTL: TimeInterval = QualityLadder.stagingTTL,
                           stagingCapBytes: Int64 = QualityLadder.stagingCapBytes,
                           removeOrphans: Bool = true) throws -> Report {
        let paths = store.paths
        var report = Report()

        // Всё, что может бросить, читаем до первого удаления.
        let referenced = try store.referencedRelativePaths()
        let music = try regularFileURLs(in: paths.musicDir)
        let staged = try files(in: paths.stagingDir).sorted { $0.modified < $1.modified }

        for url in music {
            if FileNaming.isTemporary(url.lastPathComponent) {
                remove(url, removed: { report.temporary += 1 }, failed: { report.failed += 1 })
            } else if removeOrphans, isOrphan(url, paths: paths, referenced: referenced) {
                remove(url, removed: { report.orphans += 1 }, failed: { report.failed += 1 })
            }
        }

        var kept: [StagedFile] = []
        for file in staged {
            if now.timeIntervalSince(file.modified) > stagingTTL {
                remove(file.url, removed: { report.staging += 1 }, failed: { report.failed += 1 })
            } else {
                kept.append(file)
            }
        }
        var total = kept.reduce(Int64(0)) { $0 + $1.size }
        for file in kept where total > stagingCapBytes {
            remove(file.url, removed: { report.staging += 1 }, failed: { report.failed += 1 })
            total -= file.size
        }
        return report
    }

    /// Сирота — файл, чей относительный путь известен и не значится в БД. Путь вычислить нельзя
    /// (за пределами Documents) — не знаем, чей файл, поэтому не сирота и не удаляется.
    static func isOrphan(_ url: URL, paths: StoragePaths, referenced: Set<String>) -> Bool {
        guard let relative = paths.relativePath(of: url) else { return false }
        return !referenced.contains(relative)
    }

    /// Удаляет один файл. Уже исчезнувший — ни удаление, ни сбой; любая другая ошибка — `failed`.
    static func remove(_ url: URL, removed: () -> Void, failed: () -> Void) {
        do {
            try FileManager.default.removeItem(at: url)
            removed()
        } catch where isNoSuchFile(error) {
            return
        } catch {
            failed()
        }
    }

    static func isNoSuchFile(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain, ns.code == NSFileNoSuchFileError || ns.code == NSFileReadNoSuchFileError {
            return true
        }
        if ns.domain == NSPOSIXErrorDomain, ns.code == Int(ENOENT) { return true }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError {
            return underlying.domain == NSPOSIXErrorDomain && underlying.code == Int(ENOENT)
        }
        return false
    }

    struct StagedFile {
        let url: URL
        let modified: Date
        let size: Int64
    }

    /// Только обычные файлы (без чтения даты и размера): для Music/ нужны только имена.
    static func regularFileURLs(in dir: URL) throws -> [URL] {
        let keys: [URLResourceKey] = [.isRegularFileKey]
        let urls: [URL]
        do {
            urls = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys,
                                                               options: [.skipsHiddenFiles])
        } catch CocoaError.fileReadNoSuchFile {
            return []
        }
        return try urls.filter { url in
            let values = try url.resourceValues(forKeys: [.isRegularFileKey])
            return values.isRegularFile == true
        }
    }

    /// Обычные файлы папки (без скрытых и подпапок). Нет папки — пустой список.
    static func files(in dir: URL) throws -> [StagedFile] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]
        let urls: [URL]
        do {
            urls = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys,
                                                               options: [.skipsHiddenFiles])
        } catch CocoaError.fileReadNoSuchFile {
            return []
        }
        return try urls.compactMap { url in
            let values = try url.resourceValues(forKeys: Set(keys))
            guard values.isRegularFile == true else { return nil }
            return StagedFile(url: url, modified: values.contentModificationDate ?? .distantPast,
                              size: Int64(values.fileSize ?? 0))
        }
    }
}
