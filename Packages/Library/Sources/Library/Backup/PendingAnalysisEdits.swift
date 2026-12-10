import Foundation
import Core

/// Правки анализа из резервной копии, ждущие первого анализа трека (план 23): трек пришёл без файла и перекачивается,
/// или файл есть, а анализа ещё нет. Ключ — источник «<provider>:<id>»: он переживает перекачку (у скачанного трека
/// новый id). `saveAnalysis` берёт правку, если у записи и прежней строки своих правок нет, и снимает её отсюда.
/// Файл `Application Support/analysis-edits-pending.json`; нет файла — правок нет.
enum PendingAnalysisEdits {
    struct Edit: Codable, Equatable, Sendable {
        var tempoFix: String?
        var downbeatShift: Int
    }

    static let lock = NSLock()

    static func url(_ paths: StoragePaths) -> URL {
        paths.applicationSupport.appending(path: "analysis-edits-pending.json")
    }

    static func load(_ paths: StoragePaths) -> [String: Edit] {
        lock.withLock { read(paths) }
    }

    /// Дописать правки (те же ключи — заменяются).
    static func add(_ edits: [String: Edit], paths: StoragePaths) throws {
        guard !edits.isEmpty else { return }
        try lock.withLock {
            var all = read(paths)
            all.merge(edits) { _, new in new }
            try write(all, paths: paths)
        }
    }

    /// Правка применена — убрать.
    static func remove(_ key: String, paths: StoragePaths) {
        lock.withLock {
            var all = read(paths)
            guard all.removeValue(forKey: key) != nil else { return }
            try? write(all, paths: paths)
        }
    }

    private static func read(_ paths: StoragePaths) -> [String: Edit] {
        guard let data = try? Data(contentsOf: url(paths)) else { return [:] }
        return (try? JSONDecoder().decode([String: Edit].self, from: data)) ?? [:]
    }

    private static func write(_ all: [String: Edit], paths: StoragePaths) throws {
        let file = url(paths)
        if all.isEmpty {
            try? FileManager.default.removeItem(at: file)
            return
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(all).write(to: file, options: .atomic)
    }
}
