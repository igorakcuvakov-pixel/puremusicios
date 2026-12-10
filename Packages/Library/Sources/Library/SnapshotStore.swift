import Foundation
import GRDB
import Core

/// Снимок базы в `Documents/Backup` (спека G12, §6): виден в «Файлах», его можно скопировать с телефона.
public struct SnapshotInfo: Equatable, Sendable, Identifiable {
    public enum Kind: String, Sendable, CaseIterable {
        case weekly
        /// «Сделать копию сейчас» в «Резервных копиях»: своя ротация, недельные не вытесняет.
        case manual
        case beforeRepack = "before-repack"
        case beforeRestore = "before-restore"
        /// План 23: перед импортом резервной копии в режиме «Заменить всё».
        case beforeImport = "before-import"
        /// `pre-migration-<v>.sqlite` — копии перед миграцией (`LibraryStore.backUpBeforeMigrating`); не ротируются.
        case preMigration = "pre-migration"
        /// Любой другой `.sqlite` в Backup (например, положенный через «Файлы»).
        case other
    }

    public var url: URL
    public var kind: Kind
    public var date: Date
    public var sizeBytes: Int64
    /// nil — снимок не читается (повреждён или не база).
    public var trackCount: Int?
    public var id: String { url.lastPathComponent }

    public init(url: URL, kind: Kind, date: Date, sizeBytes: Int64, trackCount: Int?) {
        self.url = url
        self.kind = kind
        self.date = date
        self.sizeBytes = sizeBytes
        self.trackCount = trackCount
    }
}

/// Итог отложенного восстановления при запуске.
public enum RestoreOutcome: Equatable, Sendable {
    /// Восстанавливать нечего.
    case none
    /// База подменена снимком от `snapshotDate` (nil — дата снимка неизвестна).
    case restored(snapshotDate: Date?)
    /// Рабочая база не тронута; строка — причина по-русски.
    case failed(String)
}

/// Снимки базы: раз в 7 суток (последние 4), перед рискованным (перепаковка, восстановление — последние 3), вручную
/// (последние 4), плюс `pre-migration-<v>`. Имя — `library-<yyyy-MM-dd-HHmmss UTC>-<вид>.sqlite`: сортируется по времени.
/// Восстановление отложенное: открытую `DatabasePool` не подменить, поэтому «Восстановить» кладёт копию в
/// `Backup/pending-restore-<имя снимка>`, а `applyPendingRestore` подменяет базу при следующем запуске до её открытия.
public enum SnapshotStore {
    public static let weeklyKeep = 4
    public static let manualKeep = 4
    public static let riskyKeep = 3
    public static let weeklyInterval: TimeInterval = 7 * 24 * 3600
    static let pendingPrefix = "pending-restore-"

    static func keep(_ kind: SnapshotInfo.Kind) -> Int? {
        switch kind {
        case .weekly: weeklyKeep
        case .manual: manualKeep
        case .beforeRepack, .beforeRestore, .beforeImport: riskyKeep
        case .preMigration, .other: nil
        }
    }

    // MARK: - Снимок

    /// Консистентный снимок: GRDB `backup(to:)` — онлайн-API SQLite, WAL не мешает. Файл появляется целиком или никак
    /// (`.partial` → rename). После — ротация снимков того же вида.
    @discardableResult
    public static func snapshot(of store: LibraryStore, kind: SnapshotInfo.Kind, now: Date = .now) throws -> URL {
        let paths = store.paths
        let fm = FileManager.default
        try fm.createDirectory(at: paths.backupDir, withIntermediateDirectories: true)
        let url = paths.backupDir.appending(path: fileName(kind: kind, date: now))
        let partial = paths.backupDir.appending(path: url.lastPathComponent + ".partial")
        try? fm.removeItem(at: partial)
        do {
            try store.backUp(to: partial)
            if fm.fileExists(atPath: url.path(percentEncoded: false)) { try fm.removeItem(at: url) }  // та же секунда
            try fm.moveItem(at: partial, to: url)
        } catch {
            try? fm.removeItem(at: partial)
            throw error
        }
        try rotate(kind: kind, paths: paths)
        return url
    }

    /// Недельный снимок, если последнему «weekly» больше 7 суток (или его нет). nil — ещё рано.
    @discardableResult
    public static func takeWeeklyIfDue(store: LibraryStore, now: Date = .now) throws -> URL? {
        let last = try snapshotFiles(paths: store.paths).filter { $0.kind == .weekly }.map(\.date).max()
        if let last, now.timeIntervalSince(last) <= weeklyInterval { return nil }
        return try snapshot(of: store, kind: .weekly, now: now)
    }

    /// Снимок перед рискованной операцией («repack», «restore»; план 09 — свой вид через `snapshot(of:kind:)`).
    @discardableResult
    public static func beforeRisky(_ store: LibraryStore, kind: SnapshotInfo.Kind = .beforeRepack,
                                   now: Date = .now) throws -> URL {
        try snapshot(of: store, kind: kind, now: now)
    }

    /// Снимки, новые сверху; у каждого — число треков (nil — не читается).
    public static func list(paths: StoragePaths) -> [SnapshotInfo] {
        let files = (try? snapshotFiles(paths: paths)) ?? []
        return files.map { file in
            var info = file
            info.trackCount = try? readOnly(file.url) { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM track") ?? 0 }
            return info
        }.sorted { ($0.date, $0.id) > ($1.date, $1.id) }
    }

    /// Сколько файлов, на которые ссылается снимок, уже нет на диске (перепакованы или удалены после снимка).
    /// nil — снимок не читается.
    public static func missingFileCount(in info: SnapshotInfo, paths: StoragePaths) -> Int? {
        guard let relative = try? readOnly(info.url, { db in
            try String.fetchAll(db, sql: "SELECT rel_path FROM file_version WHERE is_current = 1")
        }) else { return nil }
        let fm = FileManager.default
        return relative.filter { !fm.fileExists(atPath: paths.url(forRelativePath: $0).path(percentEncoded: false)) }.count
    }

    // MARK: - Отложенное восстановление

    /// Восстановление, ждущее перезапуска; nil — нет.
    public static func pendingRestore(paths: StoragePaths) -> URL? {
        pendingFiles(paths: paths).first
    }

    /// Кладёт копию снимка в `Backup/pending-restore-<имя>`: база подменится при следующем запуске.
    public static func stageRestore(of info: SnapshotInfo, paths: StoragePaths) throws {
        cancelPendingRestore(paths: paths)
        let fm = FileManager.default
        let target = paths.backupDir.appending(path: pendingPrefix + info.url.lastPathComponent)
        let partial = paths.backupDir.appending(path: target.lastPathComponent + ".partial")
        try? fm.removeItem(at: partial)
        try fm.copyItem(at: info.url, to: partial)
        try fm.moveItem(at: partial, to: target)
    }

    /// «Отменить» ждущее восстановление.
    public static func cancelPendingRestore(paths: StoragePaths) {
        for url in pendingFiles(paths: paths) { try? FileManager.default.removeItem(at: url) }
    }

    /// Подменяет базу ждущим снимком. Вызывать ДО `LibraryStore(paths:)`: открытую базу не подменить.
    /// Порядок: проверить, что снимок читается как библиотека → текущая база в снимок `before-restore` → снимок рядом
    /// (`library.sqlite.restoring`) → `-wal`, `-shm` старой базы прочь → замена. Нечитаемый снимок — рабочая база
    /// не тронута, `.failed`. Ждущий файл удаляется в любом случае.
    public static func applyPendingRestore(paths: StoragePaths, now: Date = .now) -> RestoreOutcome {
        guard let pending = pendingRestore(paths: paths) else { return .none }
        let fm = FileManager.default
        defer { cancelPendingRestore(paths: paths) }
        let originalName = String(pending.lastPathComponent.dropFirst(pendingPrefix.count))
        guard (try? readOnly(pending, { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM file_version") })) != nil else {
            return .failed("Копия не читается, база осталась прежней")
        }
        do {
            try fm.createDirectory(at: paths.backupDir, withIntermediateDirectories: true)
            if fm.fileExists(atPath: paths.databaseURL.path(percentEncoded: false)) {
                try copyDatabase(from: paths.databaseURL,
                                 to: paths.backupDir.appending(path: fileName(kind: .beforeRestore, date: now)))
                try? rotate(kind: .beforeRestore, paths: paths)
            }
            try fm.createDirectory(at: paths.applicationSupport, withIntermediateDirectories: true)
            let staged = paths.databaseURL.appendingPathExtension("restoring")
            try? fm.removeItem(at: staged)
            try fm.copyItem(at: pending, to: staged)
            for suffix in ["-wal", "-shm"] {
                try? fm.removeItem(at: URL(fileURLWithPath: paths.databaseURL.path(percentEncoded: false) + suffix))
            }
            if fm.fileExists(atPath: paths.databaseURL.path(percentEncoded: false)) {
                _ = try fm.replaceItemAt(paths.databaseURL, withItemAt: staged)
            } else {
                try fm.moveItem(at: staged, to: paths.databaseURL)
            }
            return .restored(snapshotDate: parse(originalName)?.date)
        } catch {
            return .failed("Не удалось подменить базу: \(error.localizedDescription)")
        }
    }

    /// Папка для файлов, о которых восстановленная база не знает (треки новее снимка): `Documents/Recovered`,
    /// видна в «Файлах», уборка при запуске её не трогает (смотрит только верхний уровень Music).
    public static func recoveredDir(paths: StoragePaths) -> URL {
        paths.documents.appending(path: "Recovered", directoryHint: .isDirectory)
    }

    /// После восстановления: файлы Music без строки в базе не удаляются, а переносятся в `Recovered` — иначе следующая
    /// уборка стёрла бы их как сирот. Временные `*.tmp.*` не трогает (их уберёт уборка). Возвращает число файлов.
    @discardableResult
    public static func setAsideUnreferencedMusic(store: LibraryStore) throws -> Int {
        let paths = store.paths
        let referenced = try store.referencedRelativePaths()
        let fm = FileManager.default
        let target = recoveredDir(paths: paths)
        var moved = 0
        for file in try StartupSweep.files(in: paths.musicDir) {
            let name = file.url.lastPathComponent
            guard !FileNaming.isTemporary(name), let relative = paths.relativePath(of: file.url),
                  !referenced.contains(relative) else { continue }
            try fm.createDirectory(at: target, withIntermediateDirectories: true)
            var destination = target.appending(path: name)
            if fm.fileExists(atPath: destination.path(percentEncoded: false)) {
                destination = target.appending(path: "\(UUID().uuidString.prefix(8))-\(name)")
            }
            try fm.moveItem(at: file.url, to: destination)
            moved += 1
        }
        return moved
    }

    // MARK: - Внутреннее

    /// Текущая база → снимок через `backup(to:)` (рядом может лежать неслитый WAL). База не читается (повреждена —
    /// как раз повод восстанавливать) — файл как есть вместе с `-wal`.
    static func copyDatabase(from source: URL, to target: URL) throws {
        let fm = FileManager.default
        let partial = target.deletingLastPathComponent().appending(path: target.lastPathComponent + ".partial")
        try? fm.removeItem(at: partial)
        do {
            let queue = try DatabaseQueue(path: source.path(percentEncoded: false))
            defer { try? queue.close() }
            try backUp(queue, to: partial)
        } catch {
            try? fm.removeItem(at: partial)
            try fm.copyItem(at: source, to: partial)
            let wal = URL(fileURLWithPath: source.path(percentEncoded: false) + "-wal")
            if fm.fileExists(atPath: wal.path(percentEncoded: false)) {
                try? fm.copyItem(at: wal, to: URL(fileURLWithPath: target.path(percentEncoded: false) + "-wal"))
            }
        }
        if fm.fileExists(atPath: target.path(percentEncoded: false)) { try fm.removeItem(at: target) }
        try fm.moveItem(at: partial, to: target)
    }

    /// Копия `source` в новый файл `target`: самостоятельная база без WAL (журнал DELETE), открывается и только на чтение.
    static func backUp(_ source: some DatabaseReader, to target: URL) throws {
        let copy = try DatabaseQueue(path: target.path(percentEncoded: false))
        do {
            try source.backup(to: copy)
            try copy.writeWithoutTransaction { try $0.execute(sql: "PRAGMA journal_mode = DELETE") }
            try copy.close()
        } catch {
            try? copy.close()
            removeSideFiles(of: target)
            throw error
        }
        removeSideFiles(of: target)        // страница заголовка пришла из WAL-базы: после закрытия остаётся пустой -shm
    }

    static func removeSideFiles(of url: URL) {
        for suffix in ["-wal", "-shm", "-journal"] {
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: url.path(percentEncoded: false) + suffix))
        }
    }

    /// Чтение снимка, не меняя его; не база — ошибка. Копии с флагом WAL в заголовке (`pre-migration-*`) только на
    /// чтение без `-shm` не открываются — их читаем из временной копии.
    static func readOnly<T>(_ url: URL, _ body: (Database) throws -> T) throws -> T {
        do {
            var config = Configuration()
            config.readonly = true
            let queue = try DatabaseQueue(path: url.path(percentEncoded: false), configuration: config)
            defer { try? queue.close() }
            return try queue.read(body)
        } catch {
            let fm = FileManager.default
            let scratch = fm.temporaryDirectory.appending(path: "plastinka-snapshot-\(UUID().uuidString).sqlite")
            defer {
                try? fm.removeItem(at: scratch)
                removeSideFiles(of: scratch)
            }
            try fm.copyItem(at: url, to: scratch)
            let queue = try DatabaseQueue(path: scratch.path(percentEncoded: false))
            defer { try? queue.close() }
            return try queue.read(body)
        }
    }

    static func rotate(kind: SnapshotInfo.Kind, paths: StoragePaths) throws {
        guard let keep = keep(kind) else { return }
        let same = try snapshotFiles(paths: paths).filter { $0.kind == kind }
            .sorted { $0.url.lastPathComponent > $1.url.lastPathComponent }
        for old in same.dropFirst(keep) { try? FileManager.default.removeItem(at: old.url) }
    }

    /// Снимки в Backup без чтения содержимого (trackCount = nil). Нет папки — пусто.
    static func snapshotFiles(paths: StoragePaths) throws -> [SnapshotInfo] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]
        let urls: [URL]
        do {
            urls = try FileManager.default.contentsOfDirectory(at: paths.backupDir, includingPropertiesForKeys: keys,
                                                               options: [.skipsHiddenFiles])
        } catch CocoaError.fileReadNoSuchFile {
            return []
        }
        return urls.compactMap { url in
            let name = url.lastPathComponent
            guard name.hasSuffix(".sqlite"), !name.hasPrefix(pendingPrefix),
                  let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { return nil }
            let modified = values.contentModificationDate ?? .distantPast
            let parsed = parse(name) ?? (kind: name.hasPrefix("pre-migration-") ? .preMigration : .other, date: modified)
            return SnapshotInfo(url: url, kind: parsed.kind, date: parsed.date,
                                sizeBytes: Int64(values.fileSize ?? 0), trackCount: nil)
        }
    }

    static func pendingFiles(paths: StoragePaths) -> [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: paths.backupDir, includingPropertiesForKeys: nil,
                                                                 options: [.skipsHiddenFiles])) ?? []
        return urls.filter { $0.lastPathComponent.hasPrefix(pendingPrefix) && $0.pathExtension == "sqlite" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    static func fileName(kind: SnapshotInfo.Kind, date: Date) -> String {
        "library-\(stampFormatter.string(from: date))-\(kind.rawValue).sqlite"
    }

    /// `library-2026-11-29-031500-weekly.sqlite` → (.weekly, дата); чужое имя — nil.
    static func parse(_ name: String) -> (kind: SnapshotInfo.Kind, date: Date)? {
        let prefix = "library-", suffix = ".sqlite", stampLength = 17
        guard name.hasPrefix(prefix), name.hasSuffix(suffix) else { return nil }
        let body = name.dropFirst(prefix.count).dropLast(suffix.count)
        guard body.count > stampLength + 1 else { return nil }
        let stamp = String(body.prefix(stampLength))
        let rest = body.dropFirst(stampLength)
        guard rest.first == "-", let kind = SnapshotInfo.Kind(rawValue: String(rest.dropFirst())),
              let date = stampFormatter.date(from: stamp) else { return nil }
        return (kind, date)
    }

    nonisolated(unsafe) static let stampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return formatter
    }()
}

extension LibraryStore {
    /// Консистентная копия базы в новый файл (снимки `SnapshotStore`).
    func backUp(to url: URL) throws {
        try SnapshotStore.backUp(db, to: url)
    }
}
