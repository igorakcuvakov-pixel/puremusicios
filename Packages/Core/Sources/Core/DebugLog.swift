import Darwin
import Foundation
import Synchronization

/// Маленький журнал, который телефон может отдать через «Файлы»: Documents/Logs/debug.log.
/// Одна строка на событие: время ISO-8601 UTC и текст.
public enum DebugLog {
    /// Потолок размера: при превышении отбрасывается старая половина.
    public static let maxBytes = 512 * 1024

    private static let lock = Mutex(())
    private static let queue = DispatchQueue(label: "com.illaitar.plastinka.debuglog", qos: .utility)

    public static func fileURL(paths: StoragePaths) -> URL {
        paths.documents.appending(path: "Logs/debug.log")
    }

    /// Асинхронная запись на фоновой очереди: вызывающий поток (включая MainActor и аудио-очередь) не ждёт диск.
    public static func appendAsync(_ line: String, paths: StoragePaths) {
        let stamp = fastUTCStamp(Date())
        queue.async {
            writeFormatted(stamp: stamp, line: line, paths: paths)
        }
    }

    /// Синхронная запись (используется там, где вызывающий ждёт запись сразу, и в тестах).
    /// Сбой журнала молчит намеренно: журнал диагностический, он не вправе ронять или менять поведение.
    public static func append(_ line: String, paths: StoragePaths) {
        writeFormatted(stamp: fastUTCStamp(Date()), line: line, paths: paths)
    }

    private static func writeFormatted(stamp: String, line: String, paths: StoragePaths) {
        let oneLine = line.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
        let data = Data("\(stamp) \(oneLine)\n".utf8)
        let url = fileURL(paths: paths)
        let path = url.path(percentEncoded: false)
        lock.withLock { _ in
            do {
                var fd = Darwin.open(path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
                if fd < 0 && errno == ENOENT {
                    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                            withIntermediateDirectories: true)
                    fd = Darwin.open(path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
                }
                guard fd >= 0 else { return }
                defer { Darwin.close(fd) }
                _ = data.withUnsafeBytes { raw -> Int in
                    guard let base = raw.baseAddress else { return 0 }
                    var written = 0
                    while written < raw.count {
                        let n = Darwin.write(fd, base.advanced(by: written), raw.count - written)
                        if n <= 0 { break }
                        written += n
                    }
                    return written
                }
                var st = stat()
                if fstat(fd, &st) == 0 && st.st_size > Int64(maxBytes) {
                    try trim(url)
                }
            } catch {
                // см. комментарий выше: молчим
            }
        }
    }

    /// Быстрое форматирование UTC ISO-8601 (`2026-12-10T17:05:00Z`) через `gmtime_r` без `FormatStyle`.
    private static func fastUTCStamp(_ date: Date) -> String {
        var t = time_t(date.timeIntervalSince1970)
        var tmVal = tm()
        gmtime_r(&t, &tmVal)
        let y = Int(tmVal.tm_year) + 1900
        let mo = Int(tmVal.tm_mon) + 1
        let d = Int(tmVal.tm_mday)
        let h = Int(tmVal.tm_hour)
        let mi = Int(tmVal.tm_min)
        let s = Int(tmVal.tm_sec)
        let bytes: [UInt8] = [
            UInt8(48 + (y / 1000) % 10), UInt8(48 + (y / 100) % 10), UInt8(48 + (y / 10) % 10), UInt8(48 + y % 10),
            UInt8(ascii: "-"),
            UInt8(48 + mo / 10), UInt8(48 + mo % 10),
            UInt8(ascii: "-"),
            UInt8(48 + d / 10), UInt8(48 + d % 10),
            UInt8(ascii: "T"),
            UInt8(48 + h / 10), UInt8(48 + h % 10),
            UInt8(ascii: ":"),
            UInt8(48 + mi / 10), UInt8(48 + mi % 10),
            UInt8(ascii: ":"),
            UInt8(48 + s / 10), UInt8(48 + s % 10),
            UInt8(ascii: "Z"),
        ]
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Оставляет новую половину файла, начиная с границы строки.
    private static func trim(_ url: URL) throws {
        let all = try Data(contentsOf: url)
        var tail = all.suffix(all.count / 2)
        if let newline = tail.firstIndex(of: UInt8(ascii: "\n")) {
            tail = tail[(newline + 1)...]
        }
        try Data(tail).write(to: url, options: .atomic)
    }
}
