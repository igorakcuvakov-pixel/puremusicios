import Foundation
import Testing
import Core
import Library
import Recognizer
@testable import Downloader

struct ImportTests {
    func makeImporter() throws -> (ImportQueue, LibraryStore) {
        let root = FileManager.default.temporaryDirectory.appending(path: "import-\(UUID().uuidString)", directoryHint: .isDirectory)
        let store = try LibraryStore(paths: StoragePaths(root: root))
        return (ImportQueue(store: store, covers: CoverStore(paths: store.paths)), store)
    }

    /// Копия фикстуры под именем name — как файл пользователя из «Файлов».
    func userFile(_ fixture: String, as name: String, in folder: URL? = nil) throws -> URL {
        let dir = folder ?? FileManager.default.temporaryDirectory.appending(path: "user-\(UUID().uuidString)",
                                                                            directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: name)
        try FileManager.default.copyItem(at: PackerFixture.url(fixture), to: url)
        return url
    }

    @Test func tagsComeFromID3() async {
        let tags = await ImportTags.read(PackerFixture.url("mp3-tagged-5s.mp3"), originalName: "x.mp3")
        #expect(tags == ImportTags(title: "Звезда по имени Солнце", artist: "Кино", album: "Звезда по имени Солнце",
                                   artwork: nil))
    }

    @Test func withoutTagsTheFileNameSpeaks() async {
        let tags = await ImportTags.read(PackerFixture.url("flac-10s.flac"), originalName: "Кино - Группа крови.flac")
        #expect(tags.title == "Группа крови")
        #expect(tags.artist == "Кино")
        #expect(ImportTags.fromFileName("demo.flac") == ImportTags(title: "demo", artist: nil, album: nil, artwork: nil))
        #expect(ImportTags.fromFileName("A - B - C.mp3") == ImportTags(title: "B - C", artist: "A", album: nil, artwork: nil))
        #expect(ImportTags.fromFileName("").title == "Без названия")
    }

    @Test func taggedMP3IsAddedAsIs() async throws {
        let (importer, store) = try makeImporter()
        let outcome = await importer.importFile(try userFile("mp3-tagged-5s.mp3", as: "track.mp3"))
        guard case .added(let id) = outcome else {
            Issue.record("ожидали .added, получили \(outcome)")
            return
        }
        let t = try #require(try store.allTracks().first)
        #expect(t.id == id)
        #expect(t.title == "Звезда по имени Солнце")
        #expect(t.artistName == "Кино")
        #expect(t.albumTitle == "Звезда по имени Солнце")
        #expect(t.provider == .fileImport)
        #expect(t.providerID.count == 64)                     // sha256 файла
        #expect(t.codec == .mp3)                               // 128 на «прозрачно» не пережимается
        #expect(abs(t.kbps - 128) <= 8)
        #expect(abs(t.durationMs - 5_000) <= 100)
        #expect(try files(in: store.paths.stagingDir).isEmpty)
        // Анализ — с прохода упаковки, в track_analysis текущей версии (спека миксапов §3.3).
        let analysis = try #require(try store.currentAnalysis(trackID: id))
        #expect(analysis.analyzer == "dsp-1")
        #expect(!analysis.features.isEmpty)
        #expect(try store.analysisBacklogCount() == 0)
    }

    @Test func sameFileTwiceIsAlreadyThere() async throws {
        let (importer, store) = try makeImporter()
        guard case .added(let id) = await importer.importFile(try userFile("mp3-tagged-5s.mp3", as: "a.mp3")) else {
            Issue.record("первый импорт не прошёл")
            return
        }
        let again = try userFile("mp3-tagged-5s.mp3", as: "b.mp3")
        #expect(await importer.importFile(again) == .alreadyThere(trackID: id))
        #expect(try store.allTracks().count == 1)
    }

    @Test func flacIsEncodedToOpus() async throws {
        let (importer, store) = try makeImporter()
        _ = await importer.importFile(try userFile("flac-10s.flac", as: "Кино - Группа крови.flac"))
        let t = try #require(try store.allTracks().first)
        #expect(t.title == "Группа крови")
        #expect(t.codec == .opus)
        #expect(t.kbps == 128)
    }

    @Test func unknownFormatFailsHonestlyAndLeavesNothing() async throws {
        let (importer, store) = try makeImporter()
        #expect(await importer.importFile(try userFile("garbage.webm", as: "x.webm")) == .failed(.unsupportedCodec))
        #expect(try files(in: store.paths.musicDir).isEmpty)
        #expect(try files(in: store.paths.stagingDir).isEmpty)
        #expect(DownloadFailure.unsupportedCodec.messageRU(provider: .fileImport) == "Этот формат не поддерживается")
    }

    @Test func inboxCopyIsRemovedOtherFilesStay() async throws {
        let (importer, store) = try makeImporter()
        let inbox = store.paths.documents.appending(path: "Inbox", directoryHint: .isDirectory)
        let mine = try userFile("mp3-tagged-5s.mp3", as: "inbox.mp3", in: inbox)
        let theirs = try userFile("flac-10s.flac", as: "keep.flac")
        _ = await importer.importFile(mine)
        _ = await importer.importFile(theirs)
        #expect(!FileManager.default.fileExists(atPath: mine.path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(atPath: theirs.path(percentEncoded: false)))
    }
}
