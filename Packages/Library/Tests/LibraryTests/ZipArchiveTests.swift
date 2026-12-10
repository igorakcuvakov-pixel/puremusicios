import Foundation
import Testing
@testable import Library

/// Распаковщик копий (план 23): stored + deflate, Zip64-поля, CRC и размер, пути только внутрь.
@Suite(.serialized, .cleansTemp)
struct ZipArchiveTests {
    /// Папка с вложенными папками: сжимаемый текст, случайные байты (deflate их не берёт — stored у системного zip
    /// или deflate с ростом), пустой файл, русское имя.
    static func makeFolder() throws -> URL {
        let folder = TempFiles.url("zip-src").appending(path: "Plastinka-2026-12-06", directoryHint: .isDirectory)
        let fm = FileManager.default
        try fm.createDirectory(at: folder.appending(path: "music"), withIntermediateDirectories: true)
        try fm.createDirectory(at: folder.appending(path: "covers"), withIntermediateDirectories: true)
        try Data(String(repeating: "{\"track\": \"Кино — Группа крови\"}\n", count: 4_000).utf8)
            .write(to: folder.appending(path: "library.json"))
        try randomBytes(300_000).write(to: folder.appending(path: "music/a1b2.caf"))
        try randomBytes(2_500_000).write(to: folder.appending(path: "music/c3d4.m4a"))       // больше чанка 1 МБ
        try Data().write(to: folder.appending(path: "covers/empty.heic"))
        try randomBytes(1_000).write(to: folder.appending(path: "covers/Обложка плейлиста.jpg"))
        return folder
    }

    static func contents(_ root: URL) throws -> [String: Data] {
        var out: [String: Data] = [:]
        let base = root.standardizedFileURL.path(percentEncoded: false)
        let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])
        while let url = enumerator?.nextObject() as? URL {
            guard (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true else { continue }
            let path = url.standardizedFileURL.path(percentEncoded: false)
            out[String(path.dropFirst(base.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))] =
                try Data(contentsOf: url)
        }
        return out
    }

    /// Системный zip (`NSFileCoordinator.forUploading`, как у «Поделиться»): распаковка — байт в байт.
    @Test func systemZipRoundTrips() throws {
        let folder = try Self.makeFolder()
        let archive = TempFiles.url("zip-system", suffix: ".zip")
        try BackupZip.zip(folder: folder, to: archive)
        let zip = try ZipArchive(url: archive)
        #expect(zip.entries.contains { $0.method == 8 }, "системный zip сжимает deflate")
        let out = TempFiles.url("zip-out")
        try zip.extractAll(to: out)
        // Внутри архива — сама папка копии.
        #expect(try Self.contents(out.appending(path: folder.lastPathComponent)) == Self.contents(folder))
    }

    /// `/usr/bin/zip`: stored (-0) и deflate (-9) — те же байты.
    @Test(arguments: ["-0", "-9"])
    func commandLineZipRoundTrips(level: String) throws {
        let tool = URL(fileURLWithPath: "/usr/bin/zip")
        guard FileManager.default.isExecutableFile(atPath: tool.path(percentEncoded: false)) else { return }
        let folder = try Self.makeFolder()
        let archive = TempFiles.url("zip-cli", suffix: ".zip")
        let process = Process()
        process.executableURL = tool
        process.currentDirectoryURL = folder.deletingLastPathComponent()
        process.arguments = ["-q", "-r", level, archive.path(percentEncoded: false), folder.lastPathComponent]
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        let zip = try ZipArchive(url: archive)
        if level == "-0" {
            #expect(zip.entries.allSatisfy { $0.method == 0 })
        } else {
            #expect(zip.entries.contains { $0.method == 8 }, "текст сжат; случайные байты zip хранит как есть")
        }
        let out = TempFiles.url("zip-out")
        try zip.extractAll(to: out)
        #expect(try Self.contents(out.appending(path: folder.lastPathComponent)) == Self.contents(folder))
    }

    @Test func storedEntriesFromHandWrittenArchive() throws {
        let files: [(String, Data)] = [("dir/", Data()), ("dir/a.txt", Data("привет".utf8)), ("b.bin", randomBytes(5_000)),
                                       ("__MACOSX/._b.bin", Data("мусор Finder".utf8))]
        let archive = try StoredZip.write(files)
        let zip = try ZipArchive(url: archive)
        #expect(zip.entries.map(\.name) == files.map(\.0))
        let out = TempFiles.url("zip-out")
        let extracted = try zip.extractAll(to: out)
        #expect(extracted.count == 2)
        #expect(try Self.contents(out) == ["dir/a.txt": files[1].1, "b.bin": files[2].1])
    }

    @Test func emptyArchiveHasNoEntries() throws {
        let archive = try StoredZip.write([])
        #expect(try ZipArchive(url: archive).entries.isEmpty)
    }

    @Test func pathsOutsideTheTargetAreRefused() throws {
        for name in ["../evil.txt", "a/../../evil.txt", "/etc/evil", "a\\..\\evil", "./a"] {
            let archive = try StoredZip.write([(name, Data("x".utf8))])
            let out = TempFiles.url("zip-out")
            #expect(throws: BackupError.self, "\(name)") { try ZipArchive(url: archive).extractAll(to: out) }
            let parent = out.deletingLastPathComponent()
            #expect(!FileManager.default.fileExists(atPath: parent.appending(path: "evil.txt").path(percentEncoded: false)))
        }
    }

    @Test func checksumMismatchIsAnError() throws {
        let archive = try StoredZip.write([("a.txt", Data("Звезда по имени Солнце".utf8))], corruptCRC: true)
        #expect(throws: BackupError.zip("контрольная сумма a.txt")) {
            try ZipArchive(url: archive).extractAll(to: TempFiles.url("zip-out"))
        }
    }

    /// Битые данные внутри deflate-потока системного zip: ошибка, не мусорный файл молча.
    @Test func corruptDeflateIsAnError() throws {
        let folder = try Self.makeFolder()
        let archive = TempFiles.url("zip-system", suffix: ".zip")
        try BackupZip.zip(folder: folder, to: archive)
        let zip = try ZipArchive(url: archive)
        let entry = try #require(zip.entries.first { $0.name.hasSuffix("library.json") })
        var bytes = try Data(contentsOf: archive)
        let header = Int(entry.localHeaderOffset)
        let nameLength = Int(bytes[header + 26]) | Int(bytes[header + 27]) << 8
        let extraLength = Int(bytes[header + 28]) | Int(bytes[header + 29]) << 8
        let middle = header + 30 + nameLength + extraLength + Int(entry.compressedSize) / 2
        bytes[middle] ^= 0xFF
        bytes[middle + 1] ^= 0xFF
        try bytes.write(to: archive)
        #expect(throws: (any Error).self) {
            try ZipArchive(url: archive).extract(entry, to: TempFiles.url("zip-one"))
        }
    }

    @Test func notAZipIsAnError() throws {
        let file = TempFiles.url("zip-not", suffix: ".zip")
        try Data("просто текст, не архив".utf8).write(to: file)
        #expect(throws: BackupError.self) { try ZipArchive(url: file) }
    }

    @Test func encryptedEntriesAreRefused() throws {
        let archive = try StoredZip.write([("secret.txt", Data("x".utf8))], flags: 0x1)
        #expect(throws: BackupError.zip("зашифрованный файл secret.txt")) {
            try ZipArchive(url: archive).extractAll(to: TempFiles.url("zip-out"))
        }
    }

    @Test func crcMatchesKnownValues() {
        var crc = CRC32()
        crc.update(Data("123456789".utf8))
        #expect(crc.value == 0xCBF4_3926)
        var split = CRC32()
        split.update(Data("1234".utf8))
        split.update(Data("56789".utf8))
        #expect(split.value == crc.value)
        #expect(CRC32().value == 0)
    }

    /// Архив копии через импорт: zip → `BackupPackage.open` распаковывает в scratch.
    @Test func backupPackageOpensZip() throws {
        let store = try backupStore()
        try buildRealisticLibrary(store)
        let folder = try LibraryExporter.export(store: store, level: .covers, into: TempFiles.url("zip-export"))
        let archive = TempFiles.url("zip-backup", suffix: ".zip")
        try BackupZip.zip(folder: folder, to: archive)
        let scratch = TempFiles.url("zip-scratch")
        let package = try BackupPackage.open(archive, scratch: scratch)
        #expect(package.root.lastPathComponent == folder.lastPathComponent)
        #expect(try Self.contents(package.root) == Self.contents(folder))
    }
}

/// Писатель stored-zip для тестов: локальные заголовки, центральный каталог, конец каталога.
enum StoredZip {
    static func write(_ files: [(String, Data)], corruptCRC: Bool = false, flags: UInt16 = 0x0800) throws -> URL {
        var out = Data()
        var directory = Data()
        func u16(_ value: UInt16, _ data: inout Data) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        func u32(_ value: UInt32, _ data: inout Data) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        for (name, content) in files {
            var crc = CRC32()
            crc.update(content)
            let value = corruptCRC ? crc.value ^ 0xFFFF : crc.value
            let nameData = Data(name.utf8)
            let offset = UInt32(out.count)
            u32(0x0403_4b50, &out); u16(20, &out); u16(flags, &out); u16(0, &out); u16(0, &out); u16(0, &out)
            u32(value, &out); u32(UInt32(content.count), &out); u32(UInt32(content.count), &out)
            u16(UInt16(nameData.count), &out); u16(0, &out)
            out.append(nameData)
            out.append(content)
            u32(0x0201_4b50, &directory); u16(20, &directory); u16(20, &directory); u16(flags, &directory)
            u16(0, &directory); u16(0, &directory); u16(0, &directory)
            u32(value, &directory); u32(UInt32(content.count), &directory); u32(UInt32(content.count), &directory)
            u16(UInt16(nameData.count), &directory); u16(0, &directory); u16(0, &directory); u16(0, &directory)
            u16(0, &directory); u32(0, &directory); u32(offset, &directory)
            directory.append(nameData)
        }
        let directoryOffset = UInt32(out.count)
        out.append(directory)
        u32(0x0605_4b50, &out); u16(0, &out); u16(0, &out)
        u16(UInt16(files.count), &out); u16(UInt16(files.count), &out)
        u32(UInt32(directory.count), &out); u32(directoryOffset, &out); u16(0, &out)
        let url = TempFiles.url("zip-hand", suffix: ".zip")
        try out.write(to: url)
        return url
    }
}
