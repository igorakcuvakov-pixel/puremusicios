import CoreGraphics
import Foundation
import ImageIO
import Core

/// Разовый проход «квадратные обложки» по уже сохранённым: `Covers/<sha256>.heic` и миниатюра `<sha256>_t.heic`
/// становятся квадратом, как новые (`SquareCover`: поля кадра YouTube срезаны, остальное — по центру).
///
/// - В фоне, по нескольку штук: после каждой пачки — отметка проверенных и `onBatch` с переписанными (приложение
///   перечитывает их в памяти, экран блокировки и цвет подложки).
/// - Проверенные — по строке sha256 в `Application Support/square-covers-v1.txt`: прерванный проход продолжается
///   с места, повтор ничего не меняет (квадрат без полей не трогается вовсе). Обложки, пришедшие позже (резервная
///   копия), проверит следующий проход.
/// - Файл переписывается через временный рядом и замену; любой сбой — оригинал на месте, обложка не отмечается
///   (следующий запуск попробует снова), причина — в debug.log.
public struct CoverSquaring: Sendable {
    /// Переписанная обложка и её новый средний цвет.
    public struct Rewritten: Sendable, Equatable {
        public let sha256: String
        public let tintHex: String

        public init(sha256: String, tintHex: String) {
            self.sha256 = sha256
            self.tintHex = tintHex
        }
    }

    /// Итог прохода.
    public struct Summary: Sendable, Equatable {
        public var checked = 0
        public var rewritten = 0
        public var failed = 0

        public init(checked: Int = 0, rewritten: Int = 0, failed: Int = 0) {
            self.checked = checked
            self.rewritten = rewritten
            self.failed = failed
        }
    }

    public let covers: CoverStore

    public init(covers: CoverStore) {
        self.covers = covers
    }

    var paths: StoragePaths { covers.paths }

    /// Журнал проверенных: строка — sha256. Новая версия правила — новое имя (и новый проход).
    public var progressURL: URL { paths.applicationSupport.appending(path: "square-covers-v1.txt") }

    /// Уже проверенные обложки.
    public func checked() -> Set<String> {
        guard let text = try? String(contentsOf: progressURL, encoding: .utf8) else { return [] }
        return Set(text.split(whereSeparator: \.isNewline).map(String.init).filter(Self.isSHA256))
    }

    /// Обложки на диске, которые ещё не проверены, по порядку имён.
    public func pending() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: paths.coversDir.path(percentEncoded: false))) ?? []
        let done = checked()
        return names.compactMap { name -> String? in
            guard name.hasSuffix(".heic") else { return nil }
            let sha = String(name.dropLast(".heic".count))
            return Self.isSHA256(sha) && !done.contains(sha) ? sha : nil
        }.sorted()
    }

    /// Весь проход: по `batch` обложек подряд, между пачками — уступить. Отмена задачи — остановиться после пачки.
    public func run(batch: Int = 6, onBatch: @Sendable ([Rewritten]) async -> Void) async -> Summary {
        var summary = Summary()
        let queue = pending()
        let clock = ContinuousClock()
        let started = clock.now
        defer {
            if summary.checked > 0 {
                let seconds = (clock.now - started) / .seconds(1)
                DebugLog.append("square-covers checked=\(summary.checked) rewritten=\(summary.rewritten) "
                                + "failed=\(summary.failed) left=\(queue.count - summary.checked) "
                                + "seconds=\(String(format: "%.1f", seconds))", paths: paths)
            }
        }
        var start = 0
        while start < queue.count, !Task.isCancelled {
            let chunk = queue[start..<min(start + max(1, batch), queue.count)]
            start += chunk.count
            var done: [String] = []
            var rewritten: [Rewritten] = []
            for sha in chunk {
                summary.checked += 1
                do {
                    if let result = try autoreleasepool(invoking: { try square(sha) }) { rewritten.append(result) }
                    done.append(sha)
                } catch {
                    summary.failed += 1
                    DebugLog.append("square-covers \(sha.prefix(12)) error=\(String(reflecting: error))", paths: paths)
                }
            }
            do {
                try markChecked(done)
            } catch {
                // Не записалось — следующий проход проверит их снова: квадрат без полей он не тронет.
                DebugLog.append("square-covers progress error=\(String(reflecting: error))", paths: paths)
            }
            summary.rewritten += rewritten.count
            if !rewritten.isEmpty { await onBatch(rewritten) }
            await Task.yield()
        }
        return summary
    }

    /// Одна обложка. nil — уже квадрат без полей (файлы не тронуты) или её уже нет. Бросает — оригинал на месте.
    public func square(_ sha256: String) throws -> Rewritten? {
        let fm = FileManager.default
        let fullURL = paths.coverURL(sha256: sha256)
        let thumbURL = paths.coverThumbURL(sha256: sha256)
        guard fm.fileExists(atPath: fullURL.path(percentEncoded: false)) else { return nil }
        let hasThumb = fm.fileExists(atPath: thumbURL.path(percentEncoded: false))
        // Быстро: миниатюра — уже квадрат без полей, значит и полная (одна картинка). Полная пишется первой, поэтому
        // оборванный прошлый проход оставляет неквадратной как раз миниатюру — и попадает сюда же.
        if hasThumb, let thumb = Self.decode(thumbURL), SquareCover.cropRect(for: thumb) == nil { return nil }
        guard let full = Self.decode(fullURL) else { throw CoverError.unreadable }
        let square: CGImage
        if let crop = SquareCover.cropRect(for: full) {
            guard let cropped = full.cropping(to: crop) else { throw CoverError.unreadable }
            square = cropped
            try CoverStore.writeHEIC(square, to: fullURL, quality: 0.8, replaceOnly: true)
        } else {
            square = full        // полная уже квадрат: осталась миниатюра
        }
        guard hasThumb || fm.fileExists(atPath: fullURL.path(percentEncoded: false)) else { return nil }
        try CoverStore.writeHEIC(SquareCover.fitted(square, maxPixels: CoverStore.thumbPixels), to: thumbURL,
                                 quality: 0.7, replaceOnly: hasThumb)
        return Rewritten(sha256: sha256, tintHex: try CoverStore.tintHex(square))
    }

    /// Дописать проверенные в журнал (одна строка на sha256).
    func markChecked(_ sha256s: [String]) throws {
        guard !sha256s.isEmpty else { return }
        let data = Data(sha256s.map { $0 + "\n" }.joined().utf8)
        let fm = FileManager.default
        let url = progressURL
        if !fm.fileExists(atPath: url.path(percentEncoded: false)) {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            return
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
    }

    /// Файл обложки целиком, уже декодированный (растр в памяти, а не ленивый).
    static func decode(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0 else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    static func isSHA256(_ text: String) -> Bool {
        text.count == 64 && text.allSatisfy { $0.isHexDigit && !$0.isUppercase }
    }
}
