import CryptoKit
import Analysis
import Foundation
import Core
import Library
import Packer
import Recognizer

/// Итог импорта одного файла.
public enum ImportOutcome: Equatable, Sendable {
    case added(trackID: String)
    /// Тот же файл (sha256) уже в библиотеке.
    case alreadyThere(trackID: String)
    case failed(DownloadFailure)
}

/// Кто импортирует файл: `ImportQueue`, в тестах `ImportModel` — заглушка.
public protocol FileImporting: Sendable {
    func importFile(_ url: URL) async -> ImportOutcome
}

/// Импорт своих файлов («Файлы», «Открыть в Пластинке»):
/// копия в Staging → sha256 → `SourceProbe` → та же упаковка, что у сохранения → `commitVersion`.
/// - паспорт: provider `import`, providerID — sha256 файла (тот же файл второй раз — `alreadyThere`);
/// - обложка — картинка из тегов (cover.source = file), нет её — трек без обложки;
/// - файлы идут по одному: упаковка всё равно последовательная (`Offload`).
public actor ImportQueue: FileImporting {
    let store: LibraryStore
    let covers: CoverStore
    /// Ступень качества (план 07): читается на каждый файл — выбор в «Настройках» действует на следующий импорт.
    let stepSource: @Sendable () -> QualityStep
    var step: QualityStep { stepSource() }

    /// `step` задан — ступень постоянная; иначе — `stepSource` (по умолчанию выбранная в «Настройках»).
    public init(store: LibraryStore, covers: CoverStore, step: QualityStep? = nil,
                stepSource: @escaping @Sendable () -> QualityStep = { QualityStep.stored() }) {
        self.store = store
        self.covers = covers
        if let step { self.stepSource = { step } } else { self.stepSource = stepSource }
    }

    public func importFile(_ url: URL) async -> ImportOutcome {
        let paths = store.paths
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        defer { removeIfInbox(url) }
        let ext = url.pathExtension.lowercased()
        let staged = paths.stagingDir.appending(path: UUID().uuidString.lowercased() + (ext.isEmpty ? "" : ".\(ext)"))
        defer { try? FileManager.default.removeItem(at: staged) }
        do {
            try FileManager.default.createDirectory(at: paths.stagingDir, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: url, to: staged)
        } catch {
            log(url, "copy", error)
            return .failed(DownloadFailure(error))
        }

        let sha: String
        do {
            sha = try await Offload.run { try Self.sha256(of: staged) }
        } catch {
            log(url, "hash", error)
            return .failed(DownloadFailure(error))
        }
        do {
            if let existing = try store.trackID(provider: .fileImport, providerID: sha) {
                return .alreadyThere(trackID: existing)
            }
        } catch {
            log(url, "commit", error)
            return .failed(.commitFailed)
        }

        let tags = await ImportTags.read(staged, originalName: url.lastPathComponent)
        let versionID = UUID().uuidString.lowercased()
        let outputBase = paths.musicDir.appending(path: versionID)   // имя файла = id версии
        let step = self.step
        let probed: (SourceInfo, PackedFile, TrackAnalysis?)
        do {
            probed = try await Offload.run {
                let source = try SourceProbe.inspect(staged)
                // Анализ — с того же прохода PCM, что и громкость (спека миксапов §3.3).
                let analyzer = AudioAnalyzer()
                let packed = try Packer().pack(raw: staged, source: source, step: step, outputBase: outputBase,
                                               observer: analyzer)
                return (source, packed, try? analyzer.finish())
            }
        } catch {
            log(url, "pack", error)
            return .failed(DownloadFailure(error))
        }
        let (source, packed, analysis) = probed
        let cover = await ingestCover(tags.artwork, url: url)
        let version = PackedVersion(id: versionID, temporaryURL: packed.url, codec: packed.codec,
                                    kbps: packed.plan.storedKbps(source: source), mode: packed.plan.mode, step: step,
                                    sizeBytes: packed.sizeBytes, loudnessLUFS: packed.loudnessLUFS,
                                    peakDB: packed.peakDBFS, gainDB: packed.gainDB)
        let track = NewTrack(title: tags.title, artistName: tags.artist, albumTitle: tags.album,
                             durationMs: Int((packed.durationSeconds * 1_000).rounded()),
                             passport: Passport(provider: .fileImport, providerID: sha, source: source, fetchedAt: Date()),
                             cover: cover)
        do {
            let trackID = try store.commitVersion(version, newTrack: track)
            saveAnalysis(analysis, versionID: versionID, trackID: trackID, store: store)
            return .added(trackID: trackID)
        } catch {
            try? FileManager.default.removeItem(at: packed.url)
            log(url, "commit", error)
            return .failed(.commitFailed)
        }
    }

    func ingestCover(_ artwork: Data?, url: URL) async -> CoverRecord? {
        guard let artwork else { return nil }
        let covers = self.covers
        do {
            return try await Offload.run { try covers.ingest(artwork, source: .file) }
        } catch {
            log(url, "cover", error)
            return nil
        }
    }

    /// «Открыть в Пластинке» без открытия на месте кладёт копию в Documents/Inbox: после разбора она не нужна.
    /// Файлы вне Inbox (выбранные в «Файлах», открытые на месте) не трогаем.
    func removeIfInbox(_ url: URL) {
        func folder(_ u: URL) -> String {
            var path = u.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
            while path.count > 1, path.hasSuffix("/") { path.removeLast() }
            return path
        }
        let inbox = store.paths.documents.appending(path: "Inbox", directoryHint: .isDirectory)
        guard folder(url.deletingLastPathComponent()) == folder(inbox) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// Строка в debug.log: стадия и причина; от пути — только имя файла.
    func log(_ url: URL, _ stage: String, _ error: Error) {
        DebugLog.append("import \(url.lastPathComponent) stage=\(stage) error=\(String(reflecting: error))",
                        paths: store.paths)
    }

    static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
