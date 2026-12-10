import Foundation
import GRDB
import Synchronization
import Core

/// Трек, которому меняют звук («Скачать из другого источника…»): его текущая версия, источник, вид, есть ли обложка.
public struct AudioReplaceTarget: Equatable, Sendable {
    public var trackID: String
    /// Текущая версия файла — её и заменяем (`LibraryStore.replaceAudio`).
    public var versionID: String
    /// «yandex:123» — ключ текущего паспорта.
    public var sourceKey: String
    public var kind: TrackKind
    /// Обложка у трека или его альбома есть: новую не берём.
    public var hasCover: Bool

    public init(trackID: String, versionID: String, sourceKey: String, kind: TrackKind, hasCover: Bool) {
        self.trackID = trackID
        self.versionID = versionID
        self.sourceKey = sourceKey
        self.kind = kind
        self.hasCover = hasCover
    }
}

/// Новый звук трека: упакованный и проверенный файл, паспорт нового источника, длительность файла, обложка (только
/// если у трека её не было).
public struct ReplacementAudio: Equatable, Sendable {
    public var version: PackedVersion
    public var passport: Passport
    public var durationMs: Int
    public var cover: CoverRecord?

    public init(version: PackedVersion, passport: Passport, durationMs: Int, cover: CoverRecord? = nil) {
        self.version = version
        self.passport = passport
        self.durationMs = durationMs
        self.cover = cover
    }
}

/// Звук трека заменён (`LibraryStore.replaceAudio`): новая версия уже в базе, старый файл, если его оставили
/// (`keepingOldFile`), ещё на диске. Плеер переключается по `track`, файл удаляет `removeReplacedFile`.
public struct ReplacedAudio: Equatable, Sendable {
    /// Трек после замены: тот же id, новый файл, длительность и громкость нового источника.
    public var track: LibraryTrack
    /// "Music/<id>.<ext>" прежней версии.
    public var oldRelativePath: String
    /// Длительность прежней записи по библиотеке, мс.
    public var oldDurationMs: Int
    /// «yandex:123» — прежний ключ источника.
    public var oldSourceKey: String

    public init(track: LibraryTrack, oldRelativePath: String, oldDurationMs: Int, oldSourceKey: String) {
        self.track = track
        self.oldRelativePath = oldRelativePath
        self.oldDurationMs = oldDurationMs
        self.oldSourceKey = oldSourceKey
    }
}

/// Кто держит файлы библиотеки открытыми (плеер), узнаёт о замене звука ДО удаления старого файла: переключается на
/// новый и только потом отпускает старый (`DownloadQueue.commitReplacement`). Приложение подключает обработчик один
/// раз; без него (тесты, фон без плеера) старый файл удаляется сразу.
public final class AudioSwapRelay: Sendable {
    public typealias Handler = @Sendable (ReplacedAudio) async -> Void

    private let handler = Mutex<(run: Handler, limit: Duration)?>(nil)

    public init() {}

    /// Обработчик замены: вернулся — старый файл больше никто не держит. limit — сколько его ждать (`release`).
    public func connect(within limit: Duration = .seconds(15), _ handler: @escaping Handler) {
        self.handler.withLock { $0 = (handler, limit) }
    }

    /// Отдать замену обработчику и дождаться, пока он отпустит старый файл: true — отпустил (или обработчика нет),
    /// старый файл можно удалять. false — не уложился в свой предел: файл не трогать (его, возможно, ещё держат);
    /// сироту Music/ подберёт StartupSweep при следующем запуске. Загрузка из-за зависшего плеера не висит.
    public func release(_ replaced: ReplacedAudio) async -> Bool {
        guard let (handler, limit) = handler.withLock({ $0 }) else { return true }
        let gate = Mutex<CheckedContinuation<Bool, Never>?>(nil)
        let finish: @Sendable (Bool) -> Void = { released in
            gate.withLock { waiting in
                waiting?.resume(returning: released)
                waiting = nil
            }
        }
        return await withCheckedContinuation { continuation in
            gate.withLock { $0 = continuation }
            Task {
                await handler(replaced)
                finish(true)
            }
            Task {
                try? await Task.sleep(for: limit)
                finish(false)
            }
        }
    }
}

extension LibraryStore {
    /// Трек со скачанным файлом; нет трека или он ещё ожидает — nil.
    public func audioReplaceTarget(trackID: String) throws -> AudioReplaceTarget? {
        try db.read { db in
            guard let row = try Row.fetchOne(db, sql: """
                SELECT fv.id AS version_id, p.provider, p.provider_id, t.kind,
                       COALESCE(t.cover_id, al.cover_id) AS cover_id
                FROM track t
                JOIN file_version fv ON fv.track_id = t.id AND fv.is_current = 1
                JOIN passport p ON p.track_id = t.id
                LEFT JOIN album al ON al.id = t.album_id
                WHERE t.id = ?
                """, arguments: [trackID]) else { return nil }
            let provider: String = row["provider"]
            let providerID: String = row["provider_id"]
            let cover: String? = row["cover_id"]
            return AudioReplaceTarget(trackID: trackID, versionID: row["version_id"], sourceKey: "\(provider):\(providerID)",
                                      kind: Self.kind(row["kind"]), hasCover: cover != nil)
        }
    }

    /// Заменить звук трека звуком другого источника, сохранив сам трек. Порядок — как у перепаковки: tmp → rename
    /// в "Music/<id>.<ext>" → одна транзакция → удаление старого файла. Старый файл удаляется только после того, как
    /// новый уже на месте и записан в базу.
    /// В транзакции: новая версия становится текущей, старая строка удаляется; анализ старой версии удаляется (звук
    /// другой — доли и тональность посчитает упаковка или фоновый догон), клипы миксапов переходят на новую версию;
    /// паспорт — новый источник (перекачка, копия, «Информация» берут его); длительность и громкость — нового файла;
    /// обложка — только если у трека и альбома её не было.
    /// Не меняются: id, название, исполнитель, альбом, дата добавления, лайк, плейлисты, журнал прослушиваний и
    /// «Итоги» (по track_id), текст песни, вид (музыка/подкаст) и его продолжение.
    /// Отказ (трека нет — trackNotFound, версия уже другая — versionChanged, источник уже у другого трека —
    /// sourceTaken) → новый файл убирается, старая версия цела.
    /// keepingOldFile — старый файл не удаляется: его может держать плеер; удалит `removeReplacedFile`, когда отпустят
    /// (упало приложение раньше — сироту Music/ подберёт StartupSweep).
    @discardableResult
    public func replaceAudio(trackID: String, oldVersionID: String, with audio: ReplacementAudio,
                             keepingOldFile: Bool = false, now: Date = .now) throws -> ReplacedAudio {
        let version = audio.version
        guard let finalURL = FileNaming.finalURL(fromTemporary: version.temporaryURL) else {
            throw LibraryError.notTemporary(version.temporaryURL.lastPathComponent)
        }
        guard let relativePath = paths.relativePath(of: finalURL) else {
            throw LibraryError.outsideDocuments(finalURL.lastPathComponent)
        }
        let fm = FileManager.default
        guard !fm.fileExists(atPath: finalURL.path(percentEncoded: false)) else {
            throw LibraryError.fileExists(finalURL.lastPathComponent)
        }
        try fm.moveItem(at: version.temporaryURL, to: finalURL)
        let replaced: ReplacedAudio
        do {
            replaced = try db.write { db in
                try Self.swapAudio(db, trackID: trackID, oldVersionID: oldVersionID, audio: audio,
                                   relativePath: relativePath, now: now)
            }
        } catch {
            try? fm.removeItem(at: finalURL)
            throw error
        }
        if !keepingOldFile { removeReplacedFile(replaced) }
        return replaced
    }

    /// Старый файл заменённого звука — с диска. Не вышло — строка в журнал, сироту Music/ подберёт StartupSweep.
    public func removeReplacedFile(_ replaced: ReplacedAudio) {
        let url = paths.url(forRelativePath: replaced.oldRelativePath)
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            guard (error as? CocoaError)?.code != .fileNoSuchFile else { return }
            DebugLog.append("replace-audio \(replaced.track.id) stage=remove-old file=\(replaced.oldRelativePath) "
                            + "error=\(String(reflecting: error))", paths: paths)
        }
    }

    /// Транзакция замены: прежний файл, длительность и источник — и трек, каким он стал.
    static func swapAudio(_ db: Database, trackID: String, oldVersionID: String, audio: ReplacementAudio,
                          relativePath: String, now: Date) throws -> ReplacedAudio {
        guard let track = try Row.fetchOne(db, sql: """
            SELECT t.album_id, t.cover_id, t.duration_ms, p.provider, p.provider_id
            FROM track t LEFT JOIN passport p ON p.track_id = t.id WHERE t.id = ?
            """, arguments: [trackID]) else {
            throw LibraryError.trackNotFound(trackID)
        }
        let oldDurationMs: Int = track["duration_ms"] ?? 0
        let oldProvider: String? = track["provider"]
        let oldProviderID: String? = track["provider_id"]
        guard let old = try String.fetchOne(db, sql: """
            SELECT rel_path FROM file_version WHERE id = ? AND track_id = ? AND is_current = 1
            """, arguments: [oldVersionID, trackID]) else {
            throw LibraryError.versionChanged(trackID)
        }
        let p = audio.passport
        if try String.fetchOne(db, sql: """
            SELECT track_id FROM passport WHERE provider = ? AND provider_id = ? AND track_id != ? LIMIT 1
            """, arguments: [p.provider.rawValue, p.providerID, trackID]) != nil {
            throw LibraryError.sourceTaken("\(p.provider.rawValue):\(p.providerID)")
        }
        let v = audio.version
        try db.execute(sql: "UPDATE file_version SET is_current = 0 WHERE id = ?", arguments: [oldVersionID])
        try db.execute(sql: """
            INSERT INTO file_version (id, track_id, rel_path, codec, kbps, mode, step, size_bytes, zimtohrli_ratio,
                                      is_current, created_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, NULL, 1, ?)
            """, arguments: [v.id, trackID, relativePath, v.codec.rawValue, v.kbps, v.mode.rawValue, v.step.rawValue,
                             v.sizeBytes, iso(now)])
        try db.execute(sql: "DELETE FROM track_analysis WHERE file_version_id = ?", arguments: [oldVersionID])
        try db.execute(sql: "UPDATE mashup_clip SET source_file_version_id = ? WHERE source_file_version_id = ?",
                       arguments: [v.id, oldVersionID])
        try db.execute(sql: "DELETE FROM file_version WHERE id = ?", arguments: [oldVersionID])
        try db.execute(sql: """
            UPDATE passport SET provider = ?, provider_id = ?, source_codec = ?, source_container = ?, source_kbps = ?,
                                source_lossless = ?, source_sample_rate = ?, fetched_at = ?
            WHERE track_id = ?
            """, arguments: [p.provider.rawValue, p.providerID, p.source.codec.rawValue, p.source.container.rawValue,
                             p.source.kbps, p.source.lossless ? 1 : 0, p.source.sampleRate, iso(p.fetchedAt), trackID])
        try db.execute(sql: """
            UPDATE track SET duration_ms = ?, loudness_lufs = ?, peak_db = ?, gain_db = ? WHERE id = ?
            """, arguments: [audio.durationMs, v.loudnessLUFS, v.peakDB, v.gainDB, trackID])
        if let cover = audio.cover {
            let albumID: String? = track["album_id"]
            let trackCover: String? = track["cover_id"]
            let albumCover = try albumID.flatMap {
                try String.fetchOne(db, sql: "SELECT cover_id FROM album WHERE id = ?", arguments: [$0])
            }
            if trackCover == nil, albumCover == nil {
                let coverID = try upsertCover(db, cover)
                if let albumID {
                    try db.execute(sql: "UPDATE album SET cover_id = ? WHERE id = ?", arguments: [coverID, albumID])
                } else {
                    try db.execute(sql: "UPDATE track SET cover_id = ? WHERE id = ?", arguments: [coverID, trackID])
                }
            }
        }
        guard let fresh = try fetchTrack(db, id: trackID) else { throw LibraryError.trackNotFound(trackID) }
        return ReplacedAudio(track: fresh, oldRelativePath: old, oldDurationMs: oldDurationMs,
                             oldSourceKey: "\(oldProvider ?? ""):\(oldProviderID ?? "")")
    }
}
