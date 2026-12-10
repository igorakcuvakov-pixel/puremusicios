import Foundation
import Testing

/// Гигиена $TMPDIR: временные файлы и папки тестов. Созданное внутри теста с трейтом `.cleansTemp` удаляется сразу
/// после теста; созданное вне его (или пересозданное отложенной записью) — при выходе процесса тестов.
final class TempFiles: @unchecked Sendable {
    /// Файлы текущего теста (трейт `.cleansTemp`).
    @TaskLocal static var current: TempFiles?
    /// Всё, что создали тесты процесса: подчищается при выходе.
    static let process: TempFiles = {
        atexit { TempFiles.process.removeAll() }
        return TempFiles()
    }()

    private let lock = NSLock()
    private var urls: [URL] = []

    /// Путь `<tmp>/<prefix>-<UUID><suffix>` (сам не создаётся): удалится после теста и, на всякий случай, при выходе.
    static func url(_ prefix: String, suffix: String = "") -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(prefix)-\(UUID().uuidString)\(suffix)")
        current?.add(url)
        process.add(url)
        return url
    }

    func add(_ url: URL) { lock.withLock { urls.append(url) } }

    var all: [URL] { lock.withLock { urls } }

    func removeAll() {
        let taken = lock.withLock {
            defer { urls = [] }
            return urls
        }
        for url in taken { try? FileManager.default.removeItem(at: url) }
    }
}

/// Трейт набора или теста: временные файлы `TempFiles.url` удаляются сразу после каждого теста.
struct CleansTempTrait: SuiteTrait, TestTrait, TestScoping {
    var isRecursive: Bool { true }

    func provideScope(for test: Test, testCase: Test.Case?,
                      performing function: @Sendable () async throws -> Void) async throws {
        guard testCase != nil else { return try await function() }      // уровень набора — без своей корзины
        let files = TempFiles()
        defer { files.removeAll() }
        try await TempFiles.$current.withValue(files) { try await function() }
    }
}

extension Trait where Self == CleansTempTrait {
    /// Временные файлы теста удаляются сразу после него.
    static var cleansTemp: Self { CleansTempTrait() }
}
