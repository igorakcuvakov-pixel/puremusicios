import Foundation
import GRDB
import Core

/// Библиотека в SQLite (GRDB, WAL). Срез плана 02: только то, что нужно для «скачать → Моё → играть».
public final class LibraryStore: Sendable {
    public let paths: StoragePaths
    let db: DatabasePool
    /// Замена звука трека («Скачать из другого источника…»): плеер переключается до удаления старого файла.
    public let audioSwaps = AudioSwapRelay()

    public init(paths: StoragePaths) throws {
        try paths.createDirectories()
        self.paths = paths
        db = try DatabasePool(path: paths.databaseURL.path(percentEncoded: false), configuration: Self.configuration())
        let migrator = Schema.migrator()
        try Self.backUpBeforeMigrating(db, migrator: migrator, paths: paths)
        try migrator.migrate(db)
    }

    /// Соединения пула: сравнение строк для сортировки (план 27, `LibraryCollation`) и кэш страниц — на каждом.
    static func configuration() -> Configuration {
        var configuration = Configuration()
        configuration.prepareDatabase { db in
            db.add(collation: LibraryCollation.collation)
            try db.execute(sql: "PRAGMA cache_size = -16000")
            try db.execute(sql: "PRAGMA temp_store = MEMORY")
            try db.execute(sql: "PRAGMA mmap_size = 67108864")
        }
        return configuration
    }

    /// §6 спеки: перед миграцией существующей базы — копия Documents/Backup/pre-migration-<версия>.sqlite.
    /// Новая установка (ничего не применено) и база без новых миграций — без копии. Копия не вышла — миграции нет:
    /// ошибка уходит на экран запуска («Не открылась библиотека: …»), база остаётся как была.
    static func backUpBeforeMigrating(_ db: DatabasePool, migrator: DatabaseMigrator, paths: StoragePaths) throws {
        let applied = try db.read { try migrator.appliedMigrations($0) }
        guard !applied.isEmpty, let next = migrator.migrations.first(where: { !applied.contains($0) }) else { return }
        try FileManager.default.createDirectory(at: paths.backupDir, withIntermediateDirectories: true)
        let url = paths.backupDir.appending(path: "pre-migration-\(next).sqlite")
        if FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
            try FileManager.default.removeItem(at: url)            // прошлая попытка той же миграции
        }
        let copy = try DatabaseQueue(path: url.path(percentEncoded: false))
        try db.backup(to: copy)
        try copy.close()
    }

    /// Новый трек с первой версией файла. Порядок (§3.5, заметка n4): tmp → rename в "Music/<id>.<ext>" →
    /// одна транзакция (artist, cover, album, track, passport, file_version, track_fts).
    /// Если транзакция упала, переименованный файл удаляется. Если приложение убито между rename и транзакцией,
    /// файл-сироту удалит StartupSweep. Staging чистит вызывающий.
    @discardableResult
    public func commitVersion(_ version: PackedVersion, newTrack: NewTrack, now: Date = .now) throws -> String {
        switch try commitVersion(version, newTrack: newTrack, unlessSaved: nil, now: now) {
        case .saved(let trackID), .alreadySaved(let trackID): trackID
        }
    }

    /// Итог `commitVersion(_:newTrack:unlessSaved:)`.
    public enum VersionCommit: Equatable, Sendable {
        case saved(trackID: String)
        /// Источник `unlessSaved` уже в библиотеке этим треком: ничего не записано, файл снова лежит во временном
        /// `version.temporaryURL` — вызывающий решает, что с ним делать (заменить звук того трека).
        case alreadySaved(trackID: String)
    }

    /// Как `commitVersion`, но в той же транзакции проверяется, не появился ли трек с источником unlessSaved
    /// («Скачать из другого источника…» у ожидающего: его собственная загрузка могла записаться за миг до «стопа»).
    /// Появился — второго трека не будет (`.alreadySaved`). Проверка и запись — одна транзакция: между ними чужая
    /// запись не вклинится.
    public func commitVersion(_ version: PackedVersion, newTrack: NewTrack,
                              unlessSaved other: (provider: Provider, providerID: String)?,
                              now: Date = .now) throws -> VersionCommit {
        guard let finalURL = FileNaming.finalURL(fromTemporary: version.temporaryURL) else {
            throw LibraryError.notTemporary(version.temporaryURL.lastPathComponent)
        }
        let fm = FileManager.default
        guard !fm.fileExists(atPath: finalURL.path(percentEncoded: false)) else {
            throw LibraryError.fileExists(finalURL.lastPathComponent)
        }
        // Проверка пути до переноса: отклонённый вызов оставляет временный файл на месте.
        guard let relativePath = paths.relativePath(of: finalURL) else {
            throw LibraryError.outsideDocuments(finalURL.lastPathComponent)
        }
        try fm.moveItem(at: version.temporaryURL, to: finalURL)
        let outcome: VersionCommit
        do {
            outcome = try db.write { db in
                if let other, let existing = try String.fetchOne(db, sql: """
                    SELECT track_id FROM passport WHERE provider = ? AND provider_id = ? LIMIT 1
                    """, arguments: [other.provider.rawValue, other.providerID]) {
                    return .alreadySaved(trackID: existing)
                }
                return .saved(trackID: try Self.insert(db, version: version, track: newTrack,
                                                       relativePath: relativePath, now: now))
            }
        } catch {
            try? fm.removeItem(at: finalURL)
            throw error
        }
        if case .alreadySaved = outcome {
            do {
                try fm.moveItem(at: finalURL, to: version.temporaryURL)
            } catch {
                try? fm.removeItem(at: finalURL)
                throw error
            }
        }
        return outcome
    }

    /// Трек с таким паспортом уже в библиотеке?
    public func trackID(provider: Provider, providerID: String) throws -> String? {
        try db.read { db in
            try String.fetchOne(db, sql: "SELECT track_id FROM passport WHERE provider = ? AND provider_id = ? LIMIT 1",
                                arguments: [provider.rawValue, providerID])
        }
    }

    /// Все треки, новые сверху.
    public func allTracks() throws -> [LibraryTrack] {
        try db.read { db in try Self.fetchTracks(db) }
    }

    /// Выборка треков по набору id (восстановление сессии без чтения всей библиотеки).
    public func tracks(ids: Set<String>) throws -> [LibraryTrack] {
        guard !ids.isEmpty else { return [] }
        let ordered = Array(ids)
        return try db.read { db in
            var result: [LibraryTrack] = []
            result.reserveCapacity(ordered.count)
            let chunkSize = 500
            for start in stride(from: 0, to: ordered.count, by: chunkSize) {
                let slice = Array(ordered[start..<min(start + chunkSize, ordered.count)])
                let placeholders = Array(repeating: "?", count: slice.count).joined(separator: ", ")
                let rows = try Row.fetchAll(db, sql: Self.trackSelect + " WHERE t.id IN (\(placeholders))",
                                            arguments: StatementArguments(slice))
                for row in rows { result.append(try Self.libraryTrack(row)) }
            }
            return result
        }
    }

    /// Поток списков треков: сразу текущий, потом после каждой транзакции, которая его меняет.
    public func observeTracks() -> AsyncThrowingStream<[LibraryTrack], Error> {
        let db = self.db
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let observation = ValueObservation.tracking { db in try LibraryStore.fetchTracks(db) }
                        .removeDuplicates()
                    for try await tracks in observation.values(in: db) {
                        continuation.yield(tracks)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Альбомы со скачанной музыкой (план 26: подкасты — свой раздел), новые (по последнему добавленному) сверху.
    public func albums() throws -> [LibraryAlbum] {
        try db.read { db in try Self.fetchAlbums(db) }
    }

    /// Поток списков альбомов: сразу текущий, потом после каждой транзакции, которая его меняет.
    public func observeAlbums() -> AsyncThrowingStream<[LibraryAlbum], Error> {
        let db = self.db
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let observation = ValueObservation.tracking { db in try LibraryStore.fetchAlbums(db) }
                        .removeDuplicates()
                    for try await albums in observation.values(in: db) {
                        continuation.yield(albums)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Год и browseID альбома, узнанные со страницы альбома YouTube Music. Пишутся только туда, где пусто:
    /// известное раньше не перезаписывается.
    public func annotateAlbum(id: String, browseID: String?, year: Int?) throws {
        try db.write { db in
            try db.execute(sql: """
                UPDATE album SET browse_id = COALESCE(browse_id, ?), year = COALESCE(year, ?) WHERE id = ?
                """, arguments: [browseID, year, id])
        }
    }

    /// Всё о треке для «Информации»; нет такого трека — nil.
    public func trackDetails(id: String) throws -> TrackDetails? {
        try db.read { db in
            guard let row = try Row.fetchOne(db, sql: """
                SELECT t.id, t.title, t.duration_ms, t.loudness_lufs, t.peak_db, t.gain_db, t.created_at, t.artists,
                       a.name AS artist_name, al.title AS album_title, COALESCE(t.year, al.year) AS album_year,
                       EXISTS (SELECT 1 FROM track_edit e WHERE e.track_id = t.id) AS edited,
                       p.provider, p.provider_id, p.source_codec, p.source_container, p.source_kbps,
                       p.source_lossless, p.source_sample_rate, p.fetched_at,
                       fv.rel_path, fv.codec, fv.kbps, fv.mode, fv.size_bytes
                FROM track t
                JOIN file_version fv ON fv.track_id = t.id AND fv.is_current = 1
                JOIN passport p ON p.track_id = t.id
                LEFT JOIN artist a ON a.id = t.artist_id
                LEFT JOIN album al ON al.id = t.album_id
                WHERE t.id = ?
                """, arguments: [id]) else { return nil }
            let provider: Provider = try Self.decode(row["provider"])
            let sourceCodec: Codec = try Self.decode(row["source_codec"])
            let container: AudioContainer = try Self.decode(row["source_container"])
            let codec: Codec = try Self.decode(row["codec"])
            let mode: PackMode = try Self.decode(row["mode"])
            let lossless: Int = row["source_lossless"]
            return TrackDetails(
                id: row["id"], title: row["title"], artistName: row["artist_name"], albumTitle: row["album_title"],
                albumYear: row["album_year"], durationMs: row["duration_ms"], provider: provider,
                providerID: row["provider_id"],
                source: SourceInfo(codec: sourceCodec, container: container, kbps: row["source_kbps"],
                                   lossless: lossless != 0, sampleRate: row["source_sample_rate"]),
                fetchedAt: row["fetched_at"], codec: codec, kbps: row["kbps"], mode: mode, sizeBytes: row["size_bytes"],
                fileRelativePath: row["rel_path"], loudnessLUFS: row["loudness_lufs"], peakDB: row["peak_db"],
                gainDB: row["gain_db"], createdAt: row["created_at"], artists: Self.artists(fromJSON: row["artists"]),
                isEdited: row["edited"])
        }
    }

    /// Значение перечисления из строки базы; незнакомое — LibraryError.corruptRow.
    static func decode<T: RawRepresentable>(_ raw: String) throws -> T where T.RawValue == String {
        guard let value = T(rawValue: raw) else { throw LibraryError.corruptRow("\(T.self) \(raw)") }
        return value
    }

    /// rel_path всех версий: остальные файлы в Music — сироты (StartupSweep).
    public func referencedRelativePaths() throws -> Set<String> {
        try db.read { db in Set(try String.fetchAll(db, sql: "SELECT rel_path FROM file_version")) }
    }

    /// Удаляет трек одной транзакцией: track, passport, file_version, track_fts, playlist_item, текст песни (track_lyrics,
    /// lyrics_fts), анализ (track_analysis), источники миксапа (mashup_source), правку руками (track_edit); альбом/артист
    /// без треков — тоже.
    /// Журнал прослушиваний (plays) остаётся: его строки становятся строками потока того же источника.
    /// После транзакции удаляет файлы версий (Music/…) и файлы обложки (Covers/<sha>.heic и _t.heic), если на обложку
    /// больше не ссылаются ни трек, ни альбом. Сбой удаления файла не откатывает базу: сироту Music/ подберёт StartupSweep.
    /// Неизвестный id — LibraryError.trackNotFound, на диске ничего не меняется.
    public func deleteTrack(id: String) throws {
        let removed = try db.write { db in try Self.delete(db, trackID: id) }
        let fm = FileManager.default
        var files = removed.relativePaths.map { paths.url(forRelativePath: $0) }
        for sha in removed.coverSHA256s {
            files += [paths.coverURL(sha256: sha), paths.coverThumbURL(sha256: sha)]
        }
        for file in files where fm.fileExists(atPath: file.path(percentEncoded: false)) {
            do {
                try fm.removeItem(at: file)
            } catch {
                DebugLog.append("delete \(id) stage=file file=\(file.lastPathComponent) error=\(String(reflecting: error))",
                                paths: paths)
            }
        }
    }

    // MARK: - SQL

    /// Строки трека и всё, что после него осталось без ссылок. Возвращает файлы, которые надо удалить с диска.
    /// Порядок — от зависимых к главным: внешние ключи GRDB включены.
    static func delete(_ db: Database, trackID: String) throws -> (relativePaths: [String], coverSHA256s: [String]) {
        guard let track = try Row.fetchOne(db, sql: "SELECT artist_id, album_id, cover_id FROM track WHERE id = ?",
                                           arguments: [trackID]) else {
            throw LibraryError.trackNotFound(trackID)
        }
        let artistID: String? = track["artist_id"]
        let albumID: String? = track["album_id"]
        let trackCoverID: String? = track["cover_id"]
        let relativePaths = try String.fetchAll(db, sql: "SELECT rel_path FROM file_version WHERE track_id = ?",
                                                arguments: [trackID])
        // Журнал (план 03): прослушивания остаются строками потока того же источника.
        let sourceKey = try String.fetchOne(db, sql: "SELECT provider || ':' || provider_id FROM passport WHERE track_id = ?",
                                            arguments: [trackID])
        try detachPlays(db, trackID: trackID, sourceKey: sourceKey)
        // track_analysis ссылается на file_version — удаляется раньше неё; mashup_source — источники трека-миксапа.
        for table in ["track_analysis", "file_version", "passport", "track_fts", "playlist_item", "track_pending",
                      "track_lyrics", "lyrics_fts", "mashup_source", "track_edit"] {
            try db.execute(sql: "DELETE FROM \(table) WHERE track_id = ?", arguments: [trackID])
        }
        try db.execute(sql: "DELETE FROM track WHERE id = ?", arguments: [trackID])
        // альбом без треков, артист без треков и альбомов, обложка без ссылок — то же правило, что у правки (план 04)
        let coverSHA256s = try dropOrphans(db, artistIDs: [artistID], albumIDs: [albumID], coverIDs: [trackCoverID])
        return (relativePaths, coverSHA256s)
    }

    static func insert(_ db: Database, version: PackedVersion, track: NewTrack, relativePath: String,
                       now: Date) throws -> String {
        let created = iso(now)
        let artistID = try track.artistName.map { try findOrCreateArtist(db, name: $0) }
        let coverID = try track.cover.map { try upsertCover(db, $0) }
        let albumID = try track.albumTitle.map {
            try findOrCreateAlbum(db, title: $0, artistID: artistID, coverID: coverID, browseID: track.albumBrowseID,
                                  year: track.albumYear)
        }
        // Обложка у альбома, если он есть; иначе — переопределение у самого трека.
        let trackCoverID = albumID == nil ? coverID : nil
        let trackID = newID()
        try db.execute(sql: """
            INSERT INTO track (id, title, artist_id, album_id, track_no, year, duration_ms, cover_id, liked_at,
                               status, loudness_lufs, peak_db, gain_db, created_at, artists, kind)
            VALUES (?, ?, ?, ?, NULL, NULL, ?, ?, NULL, 'ok', ?, ?, ?, ?, ?, ?)
            """, arguments: [trackID, track.title, artistID, albumID, track.durationMs, trackCoverID,
                             version.loudnessLUFS, version.peakDB, version.gainDB, created,
                             Self.artistsJSON(track.artists), track.kind.rawValue])
        let p = track.passport
        try db.execute(sql: """
            INSERT INTO passport (track_id, provider, provider_id, source_codec, source_container, source_kbps,
                                  source_lossless, source_sample_rate, fetched_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, arguments: [trackID, p.provider.rawValue, p.providerID, p.source.codec.rawValue,
                             p.source.container.rawValue, p.source.kbps, p.source.lossless ? 1 : 0,
                             p.source.sampleRate, iso(p.fetchedAt)])
        try db.execute(sql: """
            INSERT INTO file_version (id, track_id, rel_path, codec, kbps, mode, step, size_bytes, zimtohrli_ratio,
                                      is_current, created_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, NULL, 1, ?)
            """, arguments: [version.id, trackID, relativePath, version.codec.rawValue, version.kbps,
                             version.mode.rawValue, version.step.rawValue, version.sizeBytes, created])
        try db.execute(sql: "INSERT INTO track_fts (track_id, title, artist, album) VALUES (?, ?, ?, ?)",
                       arguments: [trackID, searchText(track.title), ftsArtist(track.artistName, credits: track.artists),
                                   searchText(track.albumTitle)])
        return trackID
    }

    static func findOrCreateArtist(_ db: Database, name: String) throws -> String {
        let sortName = searchText(name)
        if let id = try String.fetchOne(db, sql: "SELECT id FROM artist WHERE sort_name = ? LIMIT 1", arguments: [sortName]) {
            return id
        }
        let id = newID()
        try db.execute(sql: "INSERT INTO artist (id, name, sort_name) VALUES (?, ?, ?)", arguments: [id, name, sortName])
        return id
    }

    static func upsertCover(_ db: Database, _ cover: CoverRecord) throws -> String {
        try db.execute(sql: """
            INSERT INTO cover (id, sha256, source, width, height, tint_hex) VALUES (?, ?, ?, ?, ?, ?)
            ON CONFLICT(sha256) DO NOTHING
            """, arguments: [newID(), cover.sha256, cover.source.rawValue, cover.width, cover.height, cover.tintHex])
        guard let id = try String.fetchOne(db, sql: "SELECT id FROM cover WHERE sha256 = ?", arguments: [cover.sha256]) else {
            throw LibraryError.corruptRow("cover \(cover.sha256)")
        }
        return id
    }

    /// Обложка, год и browseID дописываются в найденный альбом, только если там пусто.
    static func findOrCreateAlbum(_ db: Database, title: String, artistID: String?, coverID: String?,
                                  browseID: String? = nil, year: Int? = nil) throws -> String {
        if let row = try Row.fetchOne(db, sql: "SELECT id, cover_id FROM album WHERE title = ? AND artist_id IS ? LIMIT 1",
                                      arguments: [title, artistID]) {
            let id: String = row["id"]
            let existingCover: String? = row["cover_id"]
            if existingCover == nil, let coverID {
                try db.execute(sql: "UPDATE album SET cover_id = ? WHERE id = ?", arguments: [coverID, id])
            }
            if browseID != nil || year != nil {
                try db.execute(sql: """
                    UPDATE album SET browse_id = COALESCE(browse_id, ?), year = COALESCE(year, ?) WHERE id = ?
                    """, arguments: [browseID, year, id])
            }
            return id
        }
        let id = newID()
        try db.execute(sql: "INSERT INTO album (id, title, artist_id, year, cover_id, browse_id) VALUES (?, ?, ?, ?, ?, ?)",
                       arguments: [id, title, artistID, year, coverID, browseID])
        return id
    }

    static func fetchAlbums(_ db: Database) throws -> [LibraryAlbum] {
        try Row.fetchAll(db, sql: """
            SELECT al.id, al.title, al.year, al.browse_id, a.name AS artist_name,
                   c.sha256 AS cover_sha256, c.tint_hex AS cover_tint,
                   COUNT(t.id) AS track_count, SUM(t.duration_ms) AS total_ms, MAX(t.created_at) AS last_added
            FROM album al
            JOIN track t ON t.album_id = al.id
            JOIN file_version fv ON fv.track_id = t.id AND fv.is_current = 1
            LEFT JOIN artist a ON a.id = al.artist_id
            LEFT JOIN cover c ON c.id = al.cover_id
            WHERE t.kind = 'music'
            GROUP BY al.id
            ORDER BY last_added DESC, MAX(t.rowid) DESC
            """).map { row in
            LibraryAlbum(id: row["id"], title: row["title"], artistName: row["artist_name"], year: row["year"],
                         browseID: row["browse_id"], coverSHA256: row["cover_sha256"], coverTintHex: row["cover_tint"],
                         trackCount: row["track_count"], totalDurationMs: row["total_ms"], lastAddedAt: row["last_added"])
        }
    }

    static func fetchTracks(_ db: Database) throws -> [LibraryTrack] {
        try Row.fetchAll(db, sql: trackSelect + " ORDER BY t.created_at DESC, t.rowid DESC").map(libraryTrack)
    }

    /// Один трек тем же запросом, что у `fetchTracks`; нет (или ещё ожидает) — nil.
    static func fetchTrack(_ db: Database, id: String) throws -> LibraryTrack? {
        try Row.fetchOne(db, sql: trackSelect + " WHERE t.id = ?", arguments: [id]).map(libraryTrack)
    }

    /// Скачанные треки со всем, что нужно `LibraryTrack`.
    static let trackSelect = """
        SELECT t.id, t.title, t.duration_ms, t.gain_db, t.peak_db, t.created_at, t.album_id, t.artists,
               \(podcastColumns),
               a.name AS artist_name, al.title AS album_title,
               p.provider, p.provider_id,
               fv.rel_path, fv.codec, fv.kbps, fv.size_bytes,
               c.sha256 AS cover_sha256, c.tint_hex AS cover_tint
        FROM track t
        JOIN file_version fv ON fv.track_id = t.id AND fv.is_current = 1
        JOIN passport p ON p.track_id = t.id
        LEFT JOIN artist a ON a.id = t.artist_id
        LEFT JOIN album al ON al.id = t.album_id
        LEFT JOIN cover c ON c.id = COALESCE(t.cover_id, al.cover_id)
        """

    /// План 26: вид в каждом запросе, который строит `LibraryTrack` (`libraryTrack`). Позиции и «прослушано» здесь нет:
    /// наблюдение треков GRDB следит за прочитанными столбцами, и запись позиции его не будит.
    static let podcastColumns = "t.kind, t.kind_manual"

    /// Строка запроса `fetchTracks` → трек (план 16: и для списков).
    static func libraryTrack(_ row: Row) throws -> LibraryTrack {
        let providerRaw: String = row["provider"]
        let codecRaw: String = row["codec"]
        guard let provider = Provider(rawValue: providerRaw) else { throw LibraryError.corruptRow("provider \(providerRaw)") }
        guard let codec = Codec(rawValue: codecRaw) else { throw LibraryError.corruptRow("codec \(codecRaw)") }
        return LibraryTrack(id: row["id"], title: row["title"], artistName: row["artist_name"],
                            albumTitle: row["album_title"], durationMs: row["duration_ms"], gainDB: row["gain_db"],
                            createdAt: row["created_at"], provider: provider, providerID: row["provider_id"],
                            fileRelativePath: row["rel_path"], codec: codec, kbps: row["kbps"],
                            sizeBytes: row["size_bytes"], coverSHA256: row["cover_sha256"],
                            coverTintHex: row["cover_tint"], albumID: row["album_id"], peakDB: row["peak_db"],
                            artists: artists(fromJSON: row["artists"]), kind: kind(row["kind"]),
                            kindManual: (row["kind_manual"] as Int?) == 1)
    }

    /// Незнакомый вид (база из будущей версии) — музыка: подкаст никогда не прячет музыку по ошибке.
    static func kind(_ raw: String?) -> TrackKind {
        raw.flatMap(TrackKind.init(rawValue:)) ?? .music
    }

    // MARK: - Помощники

    /// Текст для FTS и sort_name (§4.4): нижний регистр, ё → е.
    static func searchText(_ text: String?) -> String {
        (text ?? "").lowercased().replacingOccurrences(of: "ё", with: "е")
    }

    /// ISO-8601 UTC без долей секунды: "2026-12-05T18:02:11Z".
    static func iso(_ date: Date) -> String {
        date.formatted(.iso8601)
    }

    static func newID() -> String {
        UUID().uuidString.lowercased()
    }

    /// Исполнители трека в базе: JSON-массив с упорядоченными ключами; пусто — NULL («неизвестно»).
    static func artistsJSON(_ credits: [ArtistCredit]) -> String? {
        guard !credits.isEmpty else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(credits)).map { String(decoding: $0, as: UTF8.self) }
    }

    /// Обратно. Нечитаемый JSON — пусто: исполнители — подсказка для меню, меню поделит строку (решение 9).
    static func artists(fromJSON json: String?) -> [ArtistCredit] {
        guard let json, !json.isEmpty,
              let raw = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]] else {
            return []
        }
        var result: [ArtistCredit] = []
        result.reserveCapacity(raw.count)
        for item in raw {
            guard let name = item["name"] as? String else { return [] }
            let browseID = item["browseID"] as? String
            result.append(ArtistCredit(name: name, browseID: browseID))
        }
        return result
    }
}
