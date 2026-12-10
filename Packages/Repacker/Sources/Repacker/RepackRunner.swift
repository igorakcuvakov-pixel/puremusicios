import Foundation
import Core
import Library
import Separation
import Packer

/// Исполнитель перепаковки (план 07). Перекодирует тем же путём, что первичная упаковка: `Packer.pack` →
/// `PackDecision` → `.encode(kbps)` → Opus/CAF; затем `LibraryStore.replaceVersion` — исходник жив, пока новая
/// версия не записана в базу.
/// - Отмена — между треками: трек в работе дописывается и коммитится целиком (1–3 с).
/// - Возобновление — повторным планом из базы: перекодированный трек правилу уже не подходит.
/// - Треки очереди плеера (`protectedTrackIDs`) откладываются на конец и берутся, только если ушли из очереди: иначе
///   плеер держал бы путь удалённого файла.
public actor RepackRunner {
    public struct Failure: Equatable, Sendable {
        public var trackID: String
        public var reason: String

        public init(trackID: String, reason: String) {
            self.trackID = trackID
            self.reason = reason
        }
    }

    public enum StopReason: Equatable, Sendable {
        /// Свободного места меньше, чем `minFreeBytes + 2 × оценка`; `neededBytes` — сколько не хватает.
        case noSpace(neededBytes: Int64)

        /// «Нужно ещё ≈ 30 МБ» (Example D спеки).
        public var messageRU: String {
            switch self {
            case .noSpace(let needed):
                let mb = max(1, Int64((Double(needed) / 1_000_000).rounded(.up)))
                return "Не хватает места на iPhone. Нужно ещё ≈ \(mb) МБ"
            }
        }
    }

    public struct Report: Equatable, Sendable {
        public var total = 0
        public var done = 0
        public var failed: [Failure] = []
        /// Остались в очереди плеера до конца прогона — не тронуты.
        public var deferred = 0
        /// Уже не подходят (заменены параллельно, удалены, правило не пустило).
        public var skipped = 0
        public var savedBytes: Int64 = 0
        public var cancelled = false
        public var stopReason: StopReason?
        /// Не дошла очередь (отмена или нехватка места).
        public var remaining: Int { max(0, total - done - failed.count - deferred - skipped) }

        public init() {}
    }

    public typealias Pack = @Sendable (_ raw: URL, _ source: SourceInfo, _ step: QualityStep,
                                       _ outputBase: URL) throws -> PackedFile

    let store: LibraryStore
    let protectedTrackIDs: @Sendable () async -> Set<String>
    let freeBytes: @Sendable () -> Int64
    let pack: Pack
    /// Кэш стемов (`Caches/Stems`): после замены версии папка стемов переезжает на новый id.
    let stemsDirectory: URL

    public init(store: LibraryStore,
                protectedTrackIDs: @escaping @Sendable () async -> Set<String> = { [] },
                freeBytes: (@Sendable () -> Int64)? = nil,
                stemsDirectory: URL = StemSeparator.defaultCacheDirectory,
                pack: @escaping Pack = { raw, source, step, base in
                    try Packer().pack(raw: raw, source: source, step: step, outputBase: base)
                }) {
        self.store = store
        self.protectedTrackIDs = protectedTrackIDs
        let paths = store.paths
        self.freeBytes = freeBytes ?? { RepackRunner.systemFreeBytes(paths: paths) }
        self.pack = pack
        self.stemsDirectory = stemsDirectory
    }

    /// Свободное место тома с Documents (для «важного» использования); не узнать — 0 (ничего не трогаем).
    public static func systemFreeBytes(paths: StoragePaths) -> Int64 {
        let values = try? paths.documents.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? 0
    }

    /// Прогон задач по порядку. `snapshotFirst` — снимок базы `before-repack` один раз на прогон.
    /// `progress(обработано, всего)` — после каждого трека.
    public func run(_ jobs: [RepackJob], snapshotFirst: Bool = true,
                    progress: @escaping @Sendable (_ handled: Int, _ total: Int) -> Void = { _, _ in }) async -> Report {
        var report = Report()
        report.total = jobs.count
        guard !jobs.isEmpty else { return report }
        if snapshotFirst {
            do {
                try SnapshotStore.snapshot(of: store, kind: .beforeRepack)
            } catch {
                DebugLog.append("repack snapshot error=\(String(reflecting: error))", paths: store.paths)
            }
        }
        let protected = await protectedTrackIDs()
        let later = jobs.filter { protected.contains($0.trackID) }
        let ordered = jobs.filter { !protected.contains($0.trackID) } + later
        let laterIDs = Set(later.map(\.trackID))
        var handled = 0
        for job in ordered {
            if Task.isCancelled {
                report.cancelled = true
                break
            }
            if laterIDs.contains(job.trackID), await protectedTrackIDs().contains(job.trackID) {
                report.deferred += 1                      // всё ещё в очереди плеера
                handled += 1
                progress(handled, jobs.count)
                continue
            }
            let needed = QualityLadder.minFreeBytes + 2 * job.estimatedBytes
            let free = freeBytes()
            guard free >= needed else {
                report.stopReason = .noSpace(neededBytes: needed - free)
                break
            }
            do {
                let packed = try await Self.offload { [store, pack, stemsDirectory] in
                    try Self.reencode(job, store: store, pack: pack, stemsDirectory: stemsDirectory)
                }
                if let packed {
                    report.done += 1
                    report.savedBytes += max(0, job.sizeBytes - packed)
                } else {
                    report.skipped += 1
                }
            } catch LibraryError.versionChanged {
                report.skipped += 1                       // версию заменили или трек удалили — пропуск
            } catch LibraryError.trackNotFound {
                report.skipped += 1
            } catch {
                report.failed.append(Failure(trackID: job.trackID, reason: Self.reason(error)))
                DebugLog.append("repack \(job.trackID) error=\(String(reflecting: error))", paths: store.paths)
            }
            handled += 1
            progress(handled, jobs.count)
        }
        return report
    }

    /// Перекодирует один трек и заменяет версию. nil — правило не пустило (уже подходит): ничего не тронуто.
    /// Возвращает размер новой версии.
    static func reencode(_ job: RepackJob, store: LibraryStore, pack: Pack,
                         stemsDirectory: URL = StemSeparator.defaultCacheDirectory) throws -> Int64? {
        let paths = store.paths
        let oldURL = paths.url(forRelativePath: job.relativePath)
        guard FileManager.default.fileExists(atPath: oldURL.path(percentEncoded: false)) else {
            // трек удалили или версию уже заменили — пропуск; версия на месте, а файла нет — честный сбой
            if (try? store.currentFileVersion(trackID: job.trackID))??.id != job.versionID {
                throw LibraryError.versionChanged(job.trackID)
            }
            throw RepackError.missingFile(job.relativePath)
        }
        let source = SourceInfo(codec: job.codec, container: try container(for: job.relativePath), kbps: job.kbps,
                                lossless: false, sampleRate: QualityLadder.opusSampleRate)
        let newID = UUID().uuidString.lowercased()
        let packed = try pack(oldURL, source, job.target, paths.musicDir.appending(path: newID))
        guard packed.plan == .encode(nominalKbps: job.target.nominalKbps) else {
            try? FileManager.default.removeItem(at: packed.url)
            return nil
        }
        let version = PackedVersion(id: newID, temporaryURL: packed.url, codec: .opus, kbps: job.target.nominalKbps,
                                    mode: .encode, step: job.target, sizeBytes: packed.sizeBytes,
                                    loudnessLUFS: packed.loudnessLUFS, peakDB: packed.peakDBFS, gainDB: packed.gainDB)
        do {
            try store.replaceVersion(trackID: job.trackID, oldVersionID: job.versionID, with: version)
        } catch {
            try? FileManager.default.removeItem(at: packed.url)        // если rename не дошёл — tmp остался
            throw error
        }
        // Тот же звук: стемы (дорогие на телефоне) едут на новый id. Не вышло — остаются под старым ключом целыми,
        // перепаковка от этого не падает.
        do {
            try StemSeparator.rekey(in: stemsDirectory, from: job.versionID, to: newID)
        } catch {
            DebugLog.append("repack \(job.trackID) stage=rekey-stems error=\(String(reflecting: error))", paths: paths)
        }
        return packed.sizeBytes
    }

    /// Контейнер по расширению файла версии: caf → CAF, m4a → MP4, mp3 → MP3.
    static func container(for relativePath: String) throws -> AudioContainer {
        switch (relativePath as NSString).pathExtension.lowercased() {
        case "caf": .caf
        case "m4a", "mp4": .mp4
        case "mp3": .mp3
        case let other: throw RepackError.unsupportedFormat(other)
        }
    }

    /// Причина по-русски для списка «не вышло».
    static func reason(_ error: Error) -> String {
        switch error {
        case let repack as RepackError: return repack.messageRU
        case let pack as PackError:
            switch pack {
            case .outOfSpace: return "Не хватает места на iPhone"
            case .sourceUnreadable: return "Файл не читается"
            case .unsupportedCodec(let codec): return "Формат не поддерживается (\(codec))"
            case .verificationFailed: return "После перекодирования не сошлась длительность — оставлен прежний файл"
            case .coreAudio(let status, _): return "Сбой кодека (код \(status))"
            default: return "Файл повреждён"
            }
        default:
            let ns = error as NSError
            return "Не перепаковался (\(ns.domain) \(ns.code))"
        }
    }

    /// Тяжёлая синхронная работа — не на пуле Swift Concurrency; очередь последовательная.
    static let queue = DispatchQueue(label: "plastinka.repack", qos: .utility)

    static func offload<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result { try work() }) }
        }
    }
}

public enum RepackError: Error, Equatable, Sendable {
    case missingFile(String)
    case unsupportedFormat(String)

    public var messageRU: String {
        switch self {
        case .missingFile: "Файла трека нет на месте"
        case .unsupportedFormat(let ext): "Формат «\(ext)» не перепаковывается"
        }
    }
}
