import Compression
import Foundation

/// Минимальное чтение zip (план 23): центральный каталог, Zip64, методы stored (0) и deflate (8, сырой DEFLATE
/// через Compression), проверка CRC-32. Шифрование, многотомные архивы и другие методы — честная ошибка.
/// Пути `..` и абсолютные отклоняются; служебное `__MACOSX/` пропускается.
public struct ZipArchive {
    public struct Entry: Equatable, Sendable {
        public var name: String
        public var method: UInt16
        public var flags: UInt16
        public var crc32: UInt32
        public var compressedSize: UInt64
        public var uncompressedSize: UInt64
        public var localHeaderOffset: UInt64

        public var isDirectory: Bool { name.hasSuffix("/") }
    }

    public let url: URL
    public let entries: [Entry]

    public init(url: URL) throws {
        self.url = url
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        entries = try Self.readCentralDirectory(handle)
    }

    /// Все файлы в `directory` (папки создаются). Возвращает распакованные файлы.
    @discardableResult
    public func extractAll(to directory: URL, isCancelled: () -> Bool = { false }) throws -> [URL] {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var out: [URL] = []
        for entry in entries {
            if isCancelled() { throw BackupError.cancelled }
            guard !entry.name.hasPrefix("__MACOSX/") else { continue }
            let target = try Self.safeURL(entry.name, in: directory)
            if entry.isDirectory {
                try fm.createDirectory(at: target, withIntermediateDirectories: true)
                continue
            }
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try extract(entry, from: handle, to: target)
            out.append(target)
        }
        return out
    }

    /// Один файл архива в `target` (перезаписывается).
    public func extract(_ entry: Entry, to target: URL) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try extract(entry, from: handle, to: target)
    }

    // MARK: - Распаковка

    func extract(_ entry: Entry, from handle: FileHandle, to target: URL) throws {
        guard entry.flags & 0x1 == 0 else { throw BackupError.zip("зашифрованный файл \(entry.name)") }
        guard entry.method == 0 || entry.method == 8 else {
            throw BackupError.zip("метод сжатия \(entry.method) у \(entry.name)")
        }
        // Локальный заголовок: 30 байт + имя + своё поле extra (может отличаться от центрального).
        try handle.seek(toOffset: entry.localHeaderOffset)
        let header = try Self.read(handle, 30)
        guard header.u32(0) == 0x0403_4b50 else { throw BackupError.zip("битый локальный заголовок \(entry.name)") }
        let dataOffset = entry.localHeaderOffset + 30 + UInt64(header.u16(26)) + UInt64(header.u16(28))
        try handle.seek(toOffset: dataOffset)

        let fm = FileManager.default
        try? fm.removeItem(at: target)
        guard fm.createFile(atPath: target.path(percentEncoded: false), contents: nil) else {
            throw BackupError.zip("не создать \(target.lastPathComponent)")
        }
        let output = try FileHandle(forWritingTo: target)
        defer { try? output.close() }
        let sink = Sink(output: output)
        var remaining = entry.compressedSize
        let chunkSize: UInt64 = 1 << 20
        if entry.method == 0 {
            while remaining > 0 {
                let chunk = try Self.read(handle, Int(min(remaining, chunkSize)))
                try sink.write(chunk)
                remaining -= UInt64(chunk.count)
            }
        } else {
            let filter = try OutputFilter(.decompress, using: .zlib) { data in
                if let data { try sink.write(data) }
            }
            while remaining > 0 {
                let chunk = try Self.read(handle, Int(min(remaining, chunkSize)))
                try filter.write(chunk)
                remaining -= UInt64(chunk.count)
            }
            try filter.finalize()
        }
        guard sink.count == entry.uncompressedSize else {
            throw BackupError.zip("размер \(entry.name): \(sink.count) вместо \(entry.uncompressedSize)")
        }
        guard sink.crc.value == entry.crc32 else { throw BackupError.zip("контрольная сумма \(entry.name)") }
    }

    /// Писатель с подсчётом размера и CRC-32.
    final class Sink {
        let output: FileHandle
        var crc = CRC32()
        var count: UInt64 = 0

        init(output: FileHandle) { self.output = output }

        func write(_ data: Data) throws {
            crc.update(data)
            count += UInt64(data.count)
            try output.write(contentsOf: data)
        }
    }

    // MARK: - Каталог

    static func readCentralDirectory(_ handle: FileHandle) throws -> [Entry] {
        let fileSize = try handle.seekToEnd()
        guard fileSize >= 22 else { throw BackupError.zip("не zip") }
        // Конец центрального каталога: последние 22 байта + комментарий до 65 535.
        let tailSize = min(fileSize, 22 + 65_535)
        try handle.seek(toOffset: fileSize - tailSize)
        let tail = try read(handle, Int(tailSize))
        guard let eocd = stride(from: tail.count - 22, through: 0, by: -1).first(where: { tail.u32($0) == 0x0605_4b50 }) else {
            throw BackupError.zip("не zip: нет конца каталога")
        }
        var total = UInt64(tail.u16(eocd + 10))
        var directorySize = UInt64(tail.u32(eocd + 12))
        var directoryOffset = UInt64(tail.u32(eocd + 16))
        guard tail.u16(eocd + 4) == tail.u16(eocd + 6) || tail.u16(eocd + 4) == 0xFFFF else {
            throw BackupError.zip("многотомный архив")
        }
        // Zip64: локатор — 20 байт перед концом каталога.
        let eocdAbsolute = fileSize - tailSize + UInt64(eocd)
        if total == 0xFFFF || directorySize == 0xFFFF_FFFF || directoryOffset == 0xFFFF_FFFF, eocdAbsolute >= 20 {
            try handle.seek(toOffset: eocdAbsolute - 20)
            let locator = try read(handle, 20)
            if locator.u32(0) == 0x0706_4b50 {
                try handle.seek(toOffset: locator.u64(8))
                let record = try read(handle, 56)
                guard record.u32(0) == 0x0606_4b50 else { throw BackupError.zip("битый Zip64") }
                total = record.u64(32)
                directorySize = record.u64(40)
                directoryOffset = record.u64(48)
            }
        }
        guard directoryOffset + directorySize <= fileSize else { throw BackupError.zip("каталог за концом файла") }
        try handle.seek(toOffset: directoryOffset)
        let directory = try read(handle, Int(directorySize))
        var entries: [Entry] = []
        var at = 0
        for _ in 0..<total {
            guard at + 46 <= directory.count, directory.u32(at) == 0x0201_4b50 else {
                throw BackupError.zip("битый центральный каталог")
            }
            let flags = directory.u16(at + 8)
            let method = directory.u16(at + 10)
            let crc = directory.u32(at + 16)
            var compressed = UInt64(directory.u32(at + 20))
            var uncompressed = UInt64(directory.u32(at + 24))
            let nameLength = Int(directory.u16(at + 28))
            let extraLength = Int(directory.u16(at + 30))
            let commentLength = Int(directory.u16(at + 32))
            var offset = UInt64(directory.u32(at + 42))
            let nameStart = at + 46
            guard nameStart + nameLength + extraLength <= directory.count else { throw BackupError.zip("битое имя") }
            let nameData = directory.subdata(in: nameStart..<(nameStart + nameLength))
            let name = String(data: nameData, encoding: .utf8) ?? String(decoding: nameData, as: UTF8.self)
            // Zip64 extra (0x0001): только те поля, что в основной записи равны 0xFFFFFFFF, по порядку.
            var extra = nameStart + nameLength
            let extraEnd = extra + extraLength
            while extra + 4 <= extraEnd {
                let id = directory.u16(extra)
                let size = Int(directory.u16(extra + 2))
                if id == 0x0001 {
                    var field = extra + 4
                    if uncompressed == 0xFFFF_FFFF { uncompressed = directory.u64(field); field += 8 }
                    if compressed == 0xFFFF_FFFF { compressed = directory.u64(field); field += 8 }
                    if offset == 0xFFFF_FFFF { offset = directory.u64(field); field += 8 }
                }
                extra += 4 + size
            }
            entries.append(Entry(name: name, method: method, flags: flags, crc32: crc, compressedSize: compressed,
                                 uncompressedSize: uncompressed, localHeaderOffset: offset))
            at = nameStart + nameLength + extraLength + commentLength
        }
        return entries
    }

    /// Путь внутри `directory`; `..`, абсолютный путь и обратная косая черта — отказ.
    static func safeURL(_ name: String, in directory: URL) throws -> URL {
        let parts = name.split(separator: "/", omittingEmptySubsequences: true)
        guard !name.hasPrefix("/"), !name.contains("\\"), !parts.isEmpty,
              !parts.contains(where: { $0 == ".." || $0 == "." }) else {
            throw BackupError.zip("недопустимый путь \(name)")
        }
        return parts.reduce(directory) { $0.appending(path: String($1)) }
    }

    static func read(_ handle: FileHandle, _ count: Int) throws -> Data {
        guard count > 0 else { return Data() }
        let data = try handle.read(upToCount: count) ?? Data()
        guard data.count == count else { throw BackupError.zip("файл обрывается") }
        return data
    }
}

/// CRC-32 (IEEE 802.3, как в zip), табличный.
public struct CRC32: Sendable {
    public private(set) var value: UInt32 = 0

    public init() {}

    static let table: [UInt32] = (0..<256).map { index -> UInt32 in
        var c = UInt32(index)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    public mutating func update(_ data: Data) {
        var c = ~value
        let table = Self.table
        data.withUnsafeBytes { buffer in
            for byte in buffer.bindMemory(to: UInt8.self) {
                c = table[Int((c ^ UInt32(byte)) & 0xFF)] ^ (c >> 8)
            }
        }
        value = ~c
    }
}

extension Data {
    func u16(_ at: Int) -> UInt16 {
        UInt16(self[startIndex + at]) | UInt16(self[startIndex + at + 1]) << 8
    }

    func u32(_ at: Int) -> UInt32 {
        UInt32(u16(at)) | UInt32(u16(at + 2)) << 16
    }

    func u64(_ at: Int) -> UInt64 {
        UInt64(u32(at)) | UInt64(u32(at + 4)) << 32
    }
}
