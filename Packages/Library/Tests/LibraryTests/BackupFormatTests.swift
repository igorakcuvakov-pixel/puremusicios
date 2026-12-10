import Foundation
import GRDB
import Testing
import Core
@testable import Library

/// Формат `library.json` (план 23): заголовок, версии, терпимость к незнакомому.
@Suite(.serialized, .cleansTemp)
struct BackupFormatTests {
    @Test func headerIsSelfDescribing() throws {
        let store = try backupStore()
        try buildRealisticLibrary(store)
        let now = Date(timeIntervalSince1970: 1_796_550_000)
        let backup = try store.exportBackup(level: .covers, appVersion: "1.0", appBuild: "12", now: now)
        let json = try #require(try JSONSerialization.jsonObject(with: backup.encoded()) as? [String: Any])
        #expect(json["format"] as? String == "plastinka-library")
        #expect(json["version"] as? Int == 1)
        #expect(json["appBuild"] as? String == "12")
        #expect(json["appVersion"] as? String == "1.0")
        #expect(json["exportedAt"] as? String == LibraryStore.likeStamp(now))
        #expect(json["level"] as? String == "covers")
        let schema = try #require(json["schema"] as? [String])
        #expect(schema.first == "v1" && schema.contains("v14"))
        let tables = try #require(json["tables"] as? [String: Any])
        #expect(tables["track_fts"] == nil && tables["download_job"] == nil && tables["track_analysis"] == nil)
        #expect(tables["stat_event"] != nil && tables["daily_mix"] != nil && tables["recognized_song"] != nil)
        // Переносимые источники: YouTube — ссылка, Internet Archive — страница, свои файлы — не перекачать.
        let youtube = try #require(backup.sources.first { $0.providerId == "yt01abcdefg" })
        #expect(youtube.url == "https://music.youtube.com/watch?v=yt01abcdefg" && youtube.redownloadable)
        let archive = try #require(backup.sources.first { $0.provider == "archive" })
        #expect(archive.url == "https://archive.org/details/folk1950" && archive.redownloadable)
        let own = try #require(backup.sources.first { $0.provider == "import" })
        #expect(own.url == nil && !own.redownloadable)
        #expect(backup.sources.contains { $0.providerId == "pendingAAAA1" })
        #expect(backup.counts["track"] == backup.rows("track").count)
    }

    @Test func encodeDecodeRoundTrips() throws {
        let store = try backupStore()
        try buildRealisticLibrary(store)
        var backup = try store.exportBackup(level: .full, appVersion: "1.0", appBuild: "12",
                                            settings: .object(["a": .object(["int": .int(6)])]),
                                            equalizer: .object(["schemaVersion": .int(1)]),
                                            sections: ["mashupStyles": .object(["p1": .object(["project": .null])]),
                                                       "sourceAliases": .object(["youtube:a": .string("archive:b/c")])])
        backup.files = BackupFiles(music: [BackupMusicFile(fileVersionId: "v", path: "music/v.caf", sizeBytes: 9,
                                                           sha256: String(repeating: "ab", count: 32))],
                                   covers: ["covers/x.heic"], playlistCovers: ["p": "covers/playlist-p.jpg"])
        let decoded = try LibraryBackup.decode(backup.encoded())
        // Целое REAL (200.0) JSON пишет как 200 и читает целым: в базу оно ложится REAL по типу столбца (SS1 это
        // проверяет через базу). Остальное — без потерь: BLOB, большие целые, дробные, null.
        var expected = backup
        expected.tables = backup.tables.mapValues { $0.map { $0.mapValues(Self.integral) } }
        #expect(decoded == expected)
        #expect(decoded.rows("plays").contains { $0["played_seconds"] == .double(9.75) })
    }

    static func integral(_ value: BackupValue) -> BackupValue {
        if case .double(let number) = value, number == number.rounded(), abs(number) < 1e15 { return .int(Int64(number)) }
        return value
    }

    @Test func valuesSurviveJSON() throws {
        let values: [BackupValue] = [.null, .bool(true), .bool(false), .int(Int64.max), .int(-7), .double(0.1),
                                     .double(-9.25), .string("Кино — «Звезда»"), .array([.int(1), .null]),
                                     .object(["base64": .string("AAEC")])]
        for value in values {
            let data = try JSONEncoder().encode(value)
            #expect(try JSONDecoder().decode(BackupValue.self, from: data) == value)
        }
        let blob = BackupValue(Data([0, 1, 2, 255]).databaseValue)
        #expect(blob == .object(["base64": .string("AAEC/w==")]))
        #expect(blob.databaseValue == Data([0, 1, 2, 255]).databaseValue)
        #expect(BackupValue(3.databaseValue) == .int(3))
        #expect(BackupValue(2.5.databaseValue) == .double(2.5))
        #expect(BackupValue(DatabaseValue.null) == .null)
    }

    @Test func foreignAndNewerFilesAreRefusedHonestly() throws {
        func error(_ json: String) -> BackupError? {
            do {
                _ = try LibraryBackup.decode(Data(json.utf8))
                return nil
            } catch {
                return error as? BackupError
            }
        }
        #expect(error(#"{"format": "something-else", "version": 1}"#) == .notABackup)
        #expect(error(#"{"version": 1}"#) == .notABackup)
        #expect(error("не json") == .notABackup)
        #expect(error(#"{"format": "plastinka-library", "version": 2, "tables": "что-то новое"}"#) == .newerVersion(2))
        if case .corrupt? = error(#"{"format": "plastinka-library", "version": 0}"#) {} else {
            Issue.record("версия 0 — повреждённая копия")
        }
        if case .corrupt? = error(#"{"format": "plastinka-library", "version": 1, "tables": {"track": 5}}"#) {} else {
            Issue.record("таблица не массивом — повреждённая копия")
        }
        #expect(BackupError.newerVersion(2).messageRU.contains("обновите приложение"))
        #expect(BackupError.notABackup.messageRU == "Это не резервная копия Н.Музыки")
    }

    /// Незнакомые поля, разделы и столбцы (копия чуть более новой версии того же формата) — пропускаются; нет
    /// необязательных разделов — пустые.
    @Test func unknownFieldsAreTolerated() throws {
        let minimal = try LibraryBackup.decode(Data(#"""
            {"format": "plastinka-library", "version": 1, "exportedAt": "2026-12-06T10:00:00.000Z",
             "futureSection": {"anything": [1, 2, 3]}}
            """#.utf8))
        #expect(minimal.tables.isEmpty && minimal.sources.isEmpty && minimal.files == BackupFiles())
        #expect(minimal.level == .data && minimal.settings == nil && minimal.sections.isEmpty)

        let source = try backupStore("format-a")
        try buildRealisticLibrary(source)
        var backup = try source.exportBackup(level: .data)
        backup.tables["track"] = backup.rows("track").map { row in
            var row = row
            row["future_column"] = .string("из будущего")
            return row
        }
        backup.tables["table_from_v20"] = [["id": .int(1), "x": .string("y")]]
        var json = try #require(try JSONSerialization.jsonObject(with: backup.encoded()) as? [String: Any])
        json["futureSection"] = ["k": "v"]
        let data = try JSONSerialization.data(withJSONObject: json)
        let decoded = try LibraryBackup.decode(data)
        #expect(decoded.rows("track").first?["future_column"] == .string("из будущего"))

        let target = try backupStore("format-b")
        let summary = try target.importBackup(BackupPackage(backup: decoded, root: TempFiles.url("format-root")),
                                              mode: .merge).summary
        #expect(summary.unknownTables == ["table_from_v20"])
        #expect(summary.queuedForDownload > 0)
        let titles = try target.db.read { try String.fetchAll($0, sql: "SELECT title FROM track ORDER BY rowid") }
        #expect(titles.contains("Группа крови 1"))
    }

    @Test func folderNameIsTheLocalDate() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Moscow")!
        let date = Date(timeIntervalSince1970: 1_796_504_400)       // 2026-12-06 00:00 по Москве
        #expect(LibraryExporter.folderName(for: date, calendar: calendar) == "Plastinka-2026-12-06")
    }

    @Test func packageOpensFolderJSONAndNestedFolder() throws {
        let store = try backupStore()
        try buildRealisticLibrary(store)
        let parent = TempFiles.url("format-out")
        let folder = try LibraryExporter.export(store: store, level: .data, into: parent)
        let second = try LibraryExporter.export(store: store, level: .data, into: parent)
        #expect(second.lastPathComponent == folder.lastPathComponent + "-2")
        let scratch = TempFiles.url("format-scratch")
        #expect(try BackupPackage.open(folder, scratch: scratch).root == folder)
        #expect(try BackupPackage.open(folder.appending(path: "library.json"), scratch: scratch).root
                    .standardizedFileURL == folder.standardizedFileURL)
        // Папка с одной папкой копии внутри (распакованный архив).
        let wrapper = TempFiles.url("format-wrapper")
        try FileManager.default.createDirectory(at: wrapper, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: folder, to: wrapper.appending(path: folder.lastPathComponent))
        #expect(try BackupPackage.open(wrapper, scratch: scratch).root.lastPathComponent == folder.lastPathComponent)
        // Пустая папка и чужой файл.
        let empty = TempFiles.url("format-empty")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        #expect(throws: BackupError.missingLibraryJSON) { try BackupPackage.open(empty, scratch: scratch) }
        let foreign = TempFiles.url("format-foreign", suffix: ".json")
        try Data(#"{"hello": "world"}"#.utf8).write(to: foreign)
        #expect(throws: BackupError.notABackup) { try BackupPackage.open(foreign, scratch: scratch) }
    }

    @Test func estimateCountsEachLevel() throws {
        let store = try backupStore()
        let fx = try buildRealisticLibrary(store)
        let estimate = try LibraryExporter.estimate(store: store)
        let files = try libraryFiles(store)
        let music = files.filter { $0.key.hasPrefix("Music/") }.values.reduce(0) { $0 + Int64($1.count) }
        let covers = files.filter { $0.key.hasPrefix("Covers/") }.values.reduce(0) { $0 + Int64($1.count) }
        #expect(estimate.musicBytes == music)
        #expect(estimate.coverBytes == covers)
        #expect(estimate.tracks == fx.saved.count + fx.pending.count)
        #expect(estimate.redownloadable == fx.saved.count + fx.pending.count - fx.unsourcedTitles.count)
        #expect(estimate.total(.data) == estimate.jsonBytes)
        #expect(estimate.total(.full) > estimate.total(.covers) && estimate.total(.covers) > estimate.total(.data))
    }

    @Test func exportProgressAndCancel() throws {
        let store = try backupStore()
        try buildRealisticLibrary(store)
        let parent = TempFiles.url("format-cancel")
        let calls = Counter()
        #expect(throws: BackupError.cancelled) {
            try LibraryExporter.export(store: store, level: .full, into: parent,
                                       isCancelled: { calls.increment() > 3 })
        }
        let left = try FileManager.default.contentsOfDirectory(atPath: parent.path(percentEncoded: false))
        #expect(left.isEmpty, "отменённая копия убирается целиком")

        let steps = Recorder()
        let folder = try LibraryExporter.export(store: store, level: .full, into: parent, isCancelled: { false },
                                                progress: { steps.append($0) })
        let last = try #require(steps.all.last)
        #expect(last.doneFiles == last.totalFiles && last.doneBytes == last.totalBytes && last.fraction == 1)
        #expect(steps.all.first?.doneFiles == 0)
        let backup = try LibraryBackup.decode(Data(contentsOf: folder.appending(path: "library.json")))
        #expect(backup.files.music.count == last.totalFiles - backup.files.covers.count - backup.files.playlistCovers.count)
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    /// Новое значение.
    func increment() -> Int { lock.withLock { value += 1; return value } }
}

final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [BackupProgress] = []

    func append(_ item: BackupProgress) { lock.withLock { items.append(item) } }
    var all: [BackupProgress] { lock.withLock { items } }
}
