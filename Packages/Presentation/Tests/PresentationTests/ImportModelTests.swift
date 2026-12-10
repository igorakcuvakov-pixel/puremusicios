import Foundation
import Testing
import Downloader
@testable import Presentation

/// Импорт без файлов: ответ по имени файла, порядок вызовов записан.
actor ScriptedImporter: FileImporting {
    let outcomes: [String: ImportOutcome]
    private(set) var seen: [String] = []

    init(_ outcomes: [String: ImportOutcome]) { self.outcomes = outcomes }

    func importFile(_ url: URL) async -> ImportOutcome {
        seen.append(url.lastPathComponent)
        return outcomes[url.lastPathComponent] ?? .failed(.corruptSource)
    }
}

@MainActor
struct ImportModelTests {
    @Test func filesGoOneByOneAndEndWithOneLine() async {
        let importer = ScriptedImporter(["a.mp3": .added(trackID: "1"), "b.flac": .alreadyThere(trackID: "2"),
                                         "c.ogg": .failed(.unsupportedCodec)])
        let model = ImportModel(importer: importer)
        model.enqueue(["a.mp3", "b.flac", "c.ogg"].map { URL(filePath: "/tmp/\($0)") })
        #expect(model.isImporting)
        await model.waitUntilIdle()
        #expect(!model.isImporting)
        #expect(model.summary == "Добавлено 1 · уже были 1 · не получилось 1: Этот формат не поддерживается")
        #expect(await importer.seen == ["a.mp3", "b.flac", "c.ogg"])
        model.clearSummary()
        #expect(model.summary == nil)
    }

    @Test func summaryWording() {
        #expect(ImportModel.summarize([.added(trackID: "1"), .added(trackID: "2")]) == "Добавлено 2")
        #expect(ImportModel.summarize([.alreadyThere(trackID: "1")]) == "Уже были 1")
        #expect(ImportModel.summarize([.failed(.corruptSource), .failed(.corruptSource)])
                == "Не получилось 2: Файл не читается — он повреждён или недоступен")
        #expect(ImportModel.summarize([]) == "Ничего не добавлено")
    }
}
