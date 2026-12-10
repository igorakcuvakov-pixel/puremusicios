import Foundation
import GRDB
import Core

/// «Объединить» (по умолчанию) или «Заменить всё».
public enum ImportMode: String, Sendable, CaseIterable {
    case merge, replace
}

/// Что сделает импорт (предпросмотр) или сделал (итог). Предпросмотр — тот же проход в транзакции с откатом.
public struct ImportSummary: Equatable, Sendable {
    public var mode: ImportMode = .merge
    public var level: BackupLevel = .data
    public var exportedAt = ""
    public var tracksInBackup = 0
    /// Новые треки, восстановленные с файлом из копии.
    public var restoredWithFiles = 0
    /// Новые треки без файла — ожидающие, в очереди загрузок.
    public var queuedForDownload = 0
    /// Треки, которые в библиотеке уже есть (по id или по источнику).
    public var matched = 0
    /// У совпавших поля взяты из копии (она новее трека или «Заменить всё»).
    public var metadataUpdated = 0
    /// «Нет источника — нужен полный бэкап»: «Название — Исполнитель».
    public var unsourced: [String] = []
    /// «Заменить всё»: треки библиотеки, которых нет в копии.
    public var removedTracks = 0
    public var newPlaylists = 0
    public var mergedPlaylists = 0
    public var newLikes = 0
    public var newPlays = 0
    public var newMarks = 0
    public var newMashups = 0
    public var newFollows = 0
    public var newYandex = 0
    public var analysisEdits = 0
    /// Прочие таблицы — v12–v14 («Итоги», «Плейлист дня», «Распознанное») и общего пути: сколько строк легло.
    public var otherTables: [String: Int] = [:]
    /// Таблицы копии, которых нет в базе этой версии приложения: пропущены.
    public var unknownTables: [String] = []
    /// Строки общих таблиц, которые не легли (ограничения, внешние ключи).
    public var skippedRows = 0

    public init() {}
}

/// Импорт одной транзакцией (план 23). Правила — `docs/superpowers/specs/2026-12-06-plastinka-library-json.md` §4.
/// Вставка строк — общая: пересечение столбцов строки копии и таблицы базы плюс переназначенные id, поэтому новые
/// столбцы будущих версий проходят без кода. Доменная логика — только совпадения и переназначение id.
struct BackupImporter {
    enum Target: Equatable {
        /// Скачанный трек библиотеки (был или восстановлен с файлом).
        case saved(String)
        /// Ожидающий (был или создан) — качается очередью.
        case pending(String, key: String)
        /// Не вошёл: нет файла и источника.
        case skipped(key: String?)
    }

    struct LocalTrack {
        var id: String
        var status: String
        var createdAt: String
        var likedAt: String?
        var sourceKey: String?

        var isPending: Bool { status == "pending" }
    }

    struct Result {
        var summary: ImportSummary
        /// Версии файлов копии, легшие в базу.
        var usedMusic: Set<String>
        var pendingEdits: [String: PendingAnalysisEdits.Edit]
        /// sha256 обложек, строки которых ушли (правка метаданных): файлы удаляет вызывающий.
        var orphanCoverSHAs: [String]
    }

    let db: Database
    let backup: LibraryBackup
    let mode: ImportMode
    /// id версии файла копии → rel_path файла, который уже лежит в Music.
    let music: [String: String]
    /// sha256 обложек, файлы которых лежат в Covers.
    let covers: Set<String>
    let stamp: String
    let exportedAt: Date?

    private(set) var summary = ImportSummary()
    private var columnCache: [String: [String]] = [:]
    private var artistMap: [String: String?] = [:]
    private var albumMap: [String: String?] = [:]
    private var coverMap: [String: String?] = [:]
    private var targets: [String: Target] = [:]
    private var versionMap: [String: String] = [:]
    private var followMap: [Int64: Int64] = [:]
    private var usedMusic: Set<String> = []
    private var pendingEdits: [String: PendingAnalysisEdits.Edit] = [:]
    private var orphanCoverSHAs: [String] = []

    private let artistRows: [String: BackupRow]
    private let albumRows: [String: BackupRow]
    private let coverRows: [String: BackupRow]
    private let passports: [String: BackupRow]
    private let pendings: [String: BackupRow]
    private let versions: [String: [BackupRow]]

    init(db: Database, backup: LibraryBackup, mode: ImportMode, music: [String: String], covers: Set<String>,
         now: Date) {
        self.db = db
        self.backup = backup
        self.mode = mode
        self.music = music
        self.covers = covers
        stamp = LibraryStore.likeStamp(now)
        exportedAt = Self.parseDate(backup.exportedAt)
        func index(_ table: String, by column: String) -> [String: BackupRow] {
            var out: [String: BackupRow] = [:]
            for row in backup.rows(table) { if let key = row.string(column) { out[key] = row } }
            return out
        }
        artistRows = index("artist", by: "id")
        albumRows = index("album", by: "id")
        coverRows = index("cover", by: "id")
        passports = index("passport", by: "track_id")
        pendings = index("track_pending", by: "track_id")
        var byTrack: [String: [BackupRow]] = [:]
        for row in backup.rows("file_version") {
            if let track = row.string("track_id") { byTrack[track, default: []].append(row) }
        }
        versions = byTrack
    }

    mutating func run() throws -> Result {
        summary.mode = mode
        summary.level = backup.level
        summary.exportedAt = backup.exportedAt
        let tracks = backup.rows("track")
        summary.tracksInBackup = tracks.count
        if mode == .replace { try wipe(keeping: tracks) }
        for row in tracks { try importTrack(row) }
        try importTrackEdits()
        try importPlaylists()
        try importMarks()
        try importPlays()
        try importAnalysisEdits()
        try importMashups()
        try importYandex()
        try importFollows()
        try importStats()
        try importDaily()
        try importRecognized()
        try importGeneric()
        return Result(summary: summary, usedMusic: usedMusic, pendingEdits: pendingEdits,
                      orphanCoverSHAs: orphanCoverSHAs)
    }

    // MARK: - «Заменить всё»

    /// Всё, чего нет в копии, уходит: треки (файлы останутся на диске — их уберёт в Recovered вызывающий), списки,
    /// журнал, миксапы, Яндекс, подписки, строки общих таблиц из копии. Совпавшие треки остаются со своими файлами.
    private mutating func wipe(keeping tracks: [BackupRow]) throws {
        var keep = Set<String>()
        for row in tracks {
            if let local = try matchLocal(row) { keep.insert(local.id) }
        }
        for row in try Row.fetchAll(db, sql: "SELECT id, status FROM track ORDER BY rowid") {
            let id: String = row["id"]
            let status: String = row["status"]
            guard !keep.contains(id) else { continue }
            if status == "pending" {
                try LibraryStore.deletePending(db, trackID: id)
            } else {
                _ = try LibraryStore.delete(db, trackID: id)
            }
            summary.removedTracks += 1
        }
        for table in ["track_edit", "playlist_item", "playlist", "journal_mark", "plays", "mashup_source", "mashup_clip",
                      "mashup_lane", "mashup_project", "yandex_entry", "yandex_mark", "yandex_playlist", "yandex_track",
                      "artist_release", "followed_artist", "stat_event", "daily_mix", "recognized_song"]
            where try db.tableExists(table) {
            try db.execute(sql: "DELETE FROM \(table.quotedDatabaseIdentifier)")
        }
        try db.execute(sql: "UPDATE track SET liked_at = NULL WHERE liked_at IS NOT NULL")
        for table in backup.tables.keys.sorted() where BackupTables.isGeneric(table) {
            if try db.tableExists(table) { try db.execute(sql: "DELETE FROM \(table.quotedDatabaseIdentifier)") }
        }
        try LibraryStore.closeOrphanJobs(db, stamp: stamp)
    }

    // MARK: - Треки

    private mutating func importTrack(_ row: BackupRow) throws {
        guard let id = row.string("id") else { throw BackupError.corrupt("track без id") }
        let source = source(of: id)
        let key = source.map { "\($0.provider):\($0.providerID)" }
        if let local = try matchLocal(row) {
            summary.matched += 1
            targets[id] = local.isPending ? .pending(local.id, key: local.sourceKey ?? key ?? "") : .saved(local.id)
            try mergeExisting(local, row)
            return
        }
        let status = row.string("status") ?? "ok"
        if status != "pending", let passport = passports[id],
           let current = versions[id]?.first(where: { $0.int("is_current") == 1 }),
           let currentID = current.string("id"), music[currentID] != nil {
            try insertSaved(row, passport: passport)
            return
        }
        if let source, Provider(rawValue: source.provider) != nil,
           status == "pending" || LibraryStore.isRedownloadable(source.provider) {
            try insertPending(row, source: source)
            return
        }
        targets[id] = .skipped(key: key)
        summary.unsourced.append(display(row))
    }

    /// Совпавший трек: лайк объединением (в «Заменить» — как в копии), поля — из копии, если она новее трека.
    private mutating func mergeExisting(_ local: LocalTrack, _ row: BackupRow) throws {
        let liked = row.string("liked_at")
        if mode == .replace || local.likedAt == nil, let liked {
            try db.execute(sql: "UPDATE track SET liked_at = ? WHERE id = ?", arguments: [liked, local.id])
            summary.newLikes += 1
        }
        try mergePodcast(local.id, row)
        guard !local.isPending, row.string("status") != "pending" else { return }
        guard mode == .replace || isBackupNewer(than: local.createdAt) else { return }
        // v16: своя правка руками остаётся на экранах, а более новые поля копии становятся «исходным» под ней
        // (`underEdit`, как распознавание); «Заменить всё» правку уже убрало (`wipe`) — поля из копии, её правка
        // ляжет в `importTrackEdits`.
        // Сироты — один раз после всего: посреди слоя правки альбом пользователя может быть на миг без трека.
        let db = self.db
        var (refs, layered) = try LibraryStore.underEdit(db, trackID: local.id) {
            try writeMetadata(local.id, from: row)
        }
        refs.merge(layered)
        orphanCoverSHAs += try LibraryStore.dropOrphans(db, refs)
    }

    /// v16: правки руками из копии — к своим трекам (скачанным и ожидающим: ожидающий отдаст правку скачанному,
    /// `adoptEdit`). Своя правка остаётся (в «Заменить всё» своих уже нет). «Исходное» — то, что знала копия.
    private mutating func importTrackEdits() throws {
        guard try db.tableExists("track_edit") else { return }
        var refs = LibraryStore.SettledRefs()
        for row in backup.rows("track_edit") {
            guard let backupID = row.string("track_id"), row.string("title") != nil, row.string("source_title") != nil
            else { continue }
            let local: String
            switch targets[backupID] {
            case .saved(let id)?, .pending(let id, _)?: local = id
            default: continue
            }
            guard try LibraryStore.storedEdit(db, trackID: local) == nil else { continue }
            // album_id копии — подсказка про чужой id альбома: альбом ищется по названию.
            try insert("track_edit", row, ["track_id": dv(local), "album_id": .null])
            guard let edit = try LibraryStore.storedEdit(db, trackID: local) else { continue }
            refs.merge(try LibraryStore.writeIdentity(db, trackID: local, edit.user))
            summary.otherTables["track_edit", default: 0] += 1
        }
        orphanCoverSHAs += try LibraryStore.dropOrphans(db, refs)
    }

    /// План 26: вид и продолжение совпавшего трека. «Заменить всё» — как в копии. «Объединить»: ручной выбор копии
    /// побеждает наш авто-вид (свой ручной остаётся); позиция и «прослушано» — у того, кто записал их позже (`resume_at`).
    /// Копия до v15 этих столбцов не несёт — ничего не меняется.
    private mutating func mergePodcast(_ id: String, _ row: BackupRow) throws {
        guard row["kind"] != nil,
              let local = try Row.fetchOne(db, sql: "SELECT kind_manual, resume_at FROM track WHERE id = ?",
                                           arguments: [id]) else { return }
        let localManual = (local["kind_manual"] as Int?) == 1
        let backupManual = row.int("kind_manual") == 1
        if let kind = row.string("kind"), TrackKind(rawValue: kind) != nil,
           mode == .replace || (backupManual && !localManual) {
            try db.execute(sql: "UPDATE track SET kind = ?, kind_manual = ? WHERE id = ?",
                           arguments: [kind, backupManual ? 1 : 0, id])
        }
        let localAt: Double? = local["resume_at"]
        let backupAt = row.double("resume_at")
        guard mode == .replace || (backupAt ?? -.infinity) > (localAt ?? -.infinity) else { return }
        try db.execute(sql: "UPDATE track SET resume_seconds = ?, resume_at = ?, played = ? WHERE id = ?",
                       arguments: [row.double("resume_seconds"), backupAt, row.int("played") == 1 ? 1 : 0, id])
    }

    /// Поля совпавшего трека из копии. Без проверки сиротства: прежние исполнитель, альбом и обложка — на проверку
    /// вызывающему (после слоя правки, `underEdit`).
    private mutating func writeMetadata(_ id: String, from row: BackupRow) throws -> LibraryStore.SettledRefs {
        guard let old = try Row.fetchOne(db, sql: """
            SELECT title, artist_id, album_id, cover_id, year, track_no, artists, status FROM track WHERE id = ?
            """, arguments: [id]) else { return LibraryStore.SettledRefs() }
        let oldArtist: String? = old["artist_id"]
        let oldAlbum: String? = old["album_id"]
        let oldCover: String? = old["cover_id"]
        let artistID = try localArtist(row.string("artist_id"))
        let albumID = try localAlbum(row.string("album_id"))
        var coverID = oldCover
        if let backupCover = row.string("cover_id") {
            if let mapped = try localCover(backupCover) { coverID = mapped }
        } else if let albumID, try String.fetchOne(db, sql: "SELECT cover_id FROM album WHERE id = ?",
                                                    arguments: [albumID]) != nil {
            coverID = nil
        }
        let title = row.string("title") ?? (old["title"] as String)
        let year = row.int("year")
        let trackNo = row.int("track_no")
        let artists = row.string("artists")
        let status = row.string("status") ?? (old["status"] as String)
        let same = title == (old["title"] as String) && artistID == oldArtist && albumID == oldAlbum
            && coverID == oldCover && year == (old["year"] as Int64?) && trackNo == (old["track_no"] as Int64?)
            && artists == (old["artists"] as String?) && status == (old["status"] as String)
        guard !same else { return LibraryStore.SettledRefs() }
        try db.execute(sql: """
            UPDATE track SET title = ?, artist_id = ?, album_id = ?, cover_id = ?, year = ?, track_no = ?, artists = ?,
              status = ? WHERE id = ?
            """, arguments: [title, artistID, albumID, coverID, year, trackNo, artists, status, id])
        try db.execute(sql: "DELETE FROM track_fts WHERE track_id = ?", arguments: [id])
        try insertFTS(id: id, title: title, artistID: artistID, albumID: albumID, artistsJSON: artists)
        summary.metadataUpdated += 1
        return LibraryStore.SettledRefs(artistIDs: [oldArtist], albumIDs: [oldAlbum], coverIDs: [oldCover])
    }

    /// Новый трек с файлом из копии: те же id, если свободны.
    private mutating func insertSaved(_ row: BackupRow, passport: BackupRow) throws {
        let backupID = row.string("id")!
        let id = try freeID("track", backupID)
        let artistID = try localArtist(row.string("artist_id"))
        let albumID = try localAlbum(row.string("album_id"))
        let coverID = try localCover(row.string("cover_id"))
        try insert("track", row, ["id": dv(id), "artist_id": dv(artistID), "album_id": dv(albumID),
                                  "cover_id": dv(coverID)])
        try insert("passport", passport, ["track_id": dv(id)])
        for version in versions[backupID] ?? [] {
            guard let versionID = version.string("id"), let relative = music[versionID] else { continue }
            let localVersion = try freeID("file_version", versionID)
            versionMap[versionID] = localVersion
            try insert("file_version", version, ["id": dv(localVersion), "track_id": dv(id), "rel_path": dv(relative)])
            usedMusic.insert(versionID)
        }
        try insertFTS(id: id, title: row.string("title") ?? "", artistID: artistID, albumID: albumID,
                      artistsJSON: row.string("artists"))
        targets[backupID] = .saved(id)
        summary.restoredWithFiles += 1
    }

    /// Новый трек без файла: ожидающая строка плана 16 (с артистом, альбомом, обложкой, годом и датой добавления —
    /// их отдаст `settleRestored` скачанному) и задача очереди загрузок.
    private mutating func insertPending(_ row: BackupRow, source: (provider: String, providerID: String)) throws {
        let backupID = row.string("id")!
        let id = try freeID("track", backupID)
        let artistID = try localArtist(row.string("artist_id"))
        let albumID = try localAlbum(row.string("album_id"))
        let coverID = try localCover(row.string("cover_id"))
        try insert("track", row, ["id": dv(id), "status": dv("pending"), "artist_id": dv(artistID),
                                  "album_id": dv(albumID), "cover_id": dv(coverID), "loudness_lufs": .null,
                                  "peak_db": .null, "gain_db": 0.databaseValue])
        if let pending = pendings[backupID] {
            try insert("track_pending", pending, ["track_id": dv(id), "fail_reason": .null])
        } else {
            let artist = row.string("artist_id").flatMap { artistRows[$0] }
            let album = row.string("album_id").flatMap { albumRows[$0] }
            try insert("track_pending", [:], [
                "track_id": dv(id), "provider": dv(source.provider), "provider_id": dv(source.providerID),
                "artist_name": dv(artist?.string("name")), "album_title": dv(album?.string("title")),
                "album_browse_id": dv(album?.string("browse_id")), "thumbnail_url": .null, "fail_reason": .null,
                "requested_at": dv(stamp),
            ])
        }
        let provider = Provider(rawValue: source.provider)!
        try LibraryStore.insertDownloadJob(db, provider: provider, providerID: source.providerID, trackID: id,
                                           intent: "backup", stamp: stamp)
        targets[backupID] = .pending(id, key: "\(source.provider):\(source.providerID)")
        summary.queuedForDownload += 1
    }

    // MARK: - Списки, журнал

    private mutating func importPlaylists() throws {
        var items: [String: [(index: Int, row: BackupRow)]] = [:]
        for (index, row) in backup.rows("playlist_item").enumerated() {
            if let playlist = row.string("playlist_id") { items[playlist, default: []].append((index, row)) }
        }
        for playlist in backup.rows("playlist") {
            guard let id = playlist.string("id") else { throw BackupError.corrupt("playlist без id") }
            let ordered = (items[id] ?? []).sorted {
                ($0.row.double("position") ?? 0, $0.index) < ($1.row.double("position") ?? 0, $1.index)
            }.map(\.row)
            if try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM playlist WHERE id = ?)", arguments: [id]) == true {
                summary.mergedPlaylists += 1
                var present = Set(try String.fetchAll(db, sql: "SELECT track_id FROM playlist_item WHERE playlist_id = ?",
                                                      arguments: [id]))
                var last = try Double.fetchOne(db, sql: "SELECT MAX(position) FROM playlist_item WHERE playlist_id = ?",
                                               arguments: [id])
                for item in ordered {
                    guard let track = localTrackID(item.string("track_id")), !present.contains(track) else { continue }
                    let position = LibraryStore.between(last, nil)
                    try insert("playlist_item", item, ["playlist_id": dv(id), "track_id": dv(track),
                                                       "position": position.databaseValue])
                    present.insert(track)
                    last = position
                }
            } else {
                try insert("playlist", playlist)
                summary.newPlaylists += 1
                // Новый плейлист — строки в порядке вставки копии с прежними позициями: порядок тот же до бита.
                for (_, item) in items[id] ?? [] {
                    guard let track = localTrackID(item.string("track_id")) else { continue }
                    try insert("playlist_item", item, ["track_id": dv(track)], conflict: "OR IGNORE")
                }
            }
        }
    }

    /// Отметки «лайк/снял лайк» (G9): по содержимому; id — прежний, если свободен.
    private mutating func importMarks() throws {
        for mark in backup.rows("journal_mark") {
            guard let track = localTrackID(mark.string("track_id")) else { continue }
            let duplicate = try Bool.fetchOne(db, sql: """
                SELECT EXISTS (SELECT 1 FROM journal_mark WHERE track_id = ? AND at = ? AND kind = ?)
                """, arguments: [track, mark.string("at"), mark.string("kind")]) ?? false
            guard !duplicate else { continue }
            var overrides: [String: DatabaseValue] = ["track_id": dv(track)]
            if let id = mark.int("id"), try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM journal_mark WHERE id = ?)",
                                                          arguments: [id]) == true {
                overrides["id"] = .null
            }
            try insert("journal_mark", mark, overrides)
            summary.newMarks += 1
        }
    }

    /// Прослушивания по id. Трек, ставший ожидающим или не вошедший, — строка потока того же источника (как
    /// `detachPlays`): история остаётся, «Недавнее» узнает трек по паспорту, когда он скачается.
    private mutating func importPlays() throws {
        for play in backup.rows("plays") {
            guard let id = play.string("id") else { throw BackupError.corrupt("plays без id") }
            guard try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM plays WHERE id = ?)", arguments: [id]) != true
            else { continue }
            var track: String?
            var stream = play.string("stream_id")
            if let backupTrack = play.string("track_id") {
                switch targets[backupTrack] {
                case .saved(let local)?: track = local
                case .pending(_, let key)?: stream = stream ?? key
                case .skipped(let key)?: stream = stream ?? key
                case nil: break
                }
            }
            guard track != nil || stream != nil else { continue }
            try insert("plays", play, ["track_id": dv(track), "stream_id": dv(stream)])
            summary.newPlays += 1
        }
    }

    /// Правки анализа: есть анализ текущей версии — сразу (в «Объединить» — если своих правок нет); нет — ждут
    /// первого анализа по ключу источника.
    private mutating func importAnalysisEdits() throws {
        for edit in backup.analysisEdits {
            let value = PendingAnalysisEdits.Edit(tempoFix: edit.tempoFix, downbeatShift: edit.downbeatShift)
            switch targets[edit.trackId] {
            case .saved(let local)?:
                if let row = try Row.fetchOne(db, sql: """
                    SELECT ta.file_version_id, ta.user_tempo_fix, ta.user_downbeat_shift FROM track_analysis ta
                    JOIN file_version fv ON fv.id = ta.file_version_id AND fv.is_current = 1
                    WHERE ta.track_id = ?
                    """, arguments: [local]) {
                    let fix: String? = row["user_tempo_fix"]
                    let shift: Int = row["user_downbeat_shift"]
                    guard mode == .replace || (fix == nil && shift == 0) else { continue }
                    let version: String = row["file_version_id"]
                    try db.execute(sql: """
                        UPDATE track_analysis SET user_tempo_fix = ?, user_downbeat_shift = ? WHERE file_version_id = ?
                        """, arguments: [edit.tempoFix, edit.downbeatShift, version])
                } else if let key = try String.fetchOne(db, sql: """
                    SELECT provider || ':' || provider_id FROM passport WHERE track_id = ?
                    """, arguments: [local]) {
                    pendingEdits[key] = value
                } else {
                    continue
                }
            case .pending(_, let key)?:
                pendingEdits[key] = value
            default:
                continue
            }
            summary.analysisEdits += 1
        }
    }

    // MARK: - Миксапы, Яндекс, подписки

    private mutating func importMashups() throws {
        var projects = Set<String>()
        for project in backup.rows("mashup_project") {
            guard let id = project.string("id") else { throw BackupError.corrupt("mashup_project без id") }
            if let local = try String.fetchOne(db, sql: "SELECT updated_at FROM mashup_project WHERE id = ?",
                                               arguments: [id]) {
                guard mode == .replace || (project.string("updated_at") ?? "") > local else { continue }
                try db.execute(sql: "DELETE FROM mashup_project WHERE id = ?", arguments: [id])    // дорожки и клипы — каскадом
            }
            try insert("mashup_project", project,
                       ["last_render_track_id": dv(trackRef(project.string("last_render_track_id")))])
            projects.insert(id)
            summary.newMashups += 1
        }
        var lanes = Set<String>()
        for lane in backup.rows("mashup_lane") {
            guard let project = lane.string("project_id"), projects.contains(project), let id = lane.string("id")
            else { continue }
            try insert("mashup_lane", lane)
            lanes.insert(id)
        }
        for clip in backup.rows("mashup_clip") {
            guard let lane = clip.string("lane_id"), lanes.contains(lane) else { continue }
            let track = clip.string("source_track_id")
            try insert("mashup_clip", clip, [
                "source_track_id": dv(trackRef(track)),
                "source_file_version_id": dv(try versionRef(track: track, version: clip.string("source_file_version_id"))),
            ])
        }
        for source in backup.rows("mashup_source") {
            guard let render = source.string("track_id"), case .saved(let local)? = targets[render] else { continue }
            try insert("mashup_source", source, ["track_id": dv(local),
                                                 "source_track_id": dv(trackRef(source.string("source_track_id")))],
                       conflict: "OR IGNORE")
        }
    }

    /// Сопоставления Яндекса: новые — как в копии; у нас 'new' (ещё не искали), а в копии найдено — из копии.
    private mutating func importYandex() throws {
        for track in backup.rows("yandex_track") {
            guard let id = track.string("yandex_id") else { continue }
            if let state = try String.fetchOne(db, sql: "SELECT state FROM yandex_track WHERE yandex_id = ?",
                                               arguments: [id]) {
                guard state == "new", let theirs = track.string("state"), theirs != "new" else { continue }
                try db.execute(sql: """
                    UPDATE yandex_track SET state = ?, provider = ?, provider_id = ?, candidates = ?, updated_at = ?
                    WHERE yandex_id = ?
                    """, arguments: [theirs, track.string("provider"), track.string("provider_id"),
                                     track.string("candidates"), track.string("updated_at") ?? stamp, id])
            } else {
                try insert("yandex_track", track)
            }
            summary.newYandex += 1
        }
        for table in ["yandex_entry", "yandex_playlist", "yandex_mark"] {
            for row in backup.rows(table) { try insert(table, row, conflict: "OR IGNORE") }
        }
    }

    /// Подписки: по каналу, без канала — по имени (как `follow`); релизы — к своей подписке.
    private mutating func importFollows() throws {
        for artist in backup.rows("followed_artist") {
            guard let backupID = artist.int("id"), let name = artist.string("name") else { continue }
            let browse = artist.string("browse_id")
            let key = artist.string("name_key") ?? LibraryStore.followKey(name)
            var local: Int64?
            if let browse {
                local = try Int64.fetchOne(db, sql: "SELECT id FROM followed_artist WHERE browse_id = ?", arguments: [browse])
            }
            if local == nil {
                local = try Int64.fetchOne(db, sql: """
                    SELECT id FROM followed_artist WHERE browse_id IS NULL AND name_key = ? ORDER BY id LIMIT 1
                    """, arguments: [key])
                if let found = local, let browse {
                    try db.execute(sql: "UPDATE followed_artist SET browse_id = ? WHERE id = ?", arguments: [browse, found])
                }
            }
            if let local {
                followMap[backupID] = local
                continue
            }
            let taken = try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM followed_artist WHERE id = ?)",
                                          arguments: [backupID]) ?? false
            try insert("followed_artist", artist, taken ? ["id": .null] : [:])
            followMap[backupID] = taken ? db.lastInsertedRowID : backupID
            summary.newFollows += 1
        }
        for release in backup.rows("artist_release") {
            guard let artist = release.int("artist_id"), let local = followMap[artist] else { continue }
            try insert("artist_release", release, ["artist_id": local.databaseValue], conflict: "OR IGNORE")
        }
    }

    // MARK: - «Итоги», «Плейлист дня», «Распознанное» (v12–v14)

    /// События «Итогов» (v12): по содержимому — повторный импорт той же копии их не удваивает; id — прежний, если свободен.
    private mutating func importStats() throws {
        guard try db.tableExists("stat_event") else { return }
        for event in backup.rows("stat_event") {
            let duplicate = try Bool.fetchOne(db, sql: """
                SELECT EXISTS (SELECT 1 FROM stat_event WHERE at = ? AND kind = ? AND origin IS ? AND subject IS ?)
                """, arguments: [event["at"]?.databaseValue, event.string("kind"), event.string("origin"),
                                 event.string("subject")]) ?? false
            guard !duplicate else { continue }
            try insert("stat_event", event, try takenID("stat_event", event.int("id")) ? ["id": .null] : [:])
            summary.otherTables["stat_event", default: 0] += 1
        }
    }

    /// «Плейлист дня» (v13): день целиком — свой день остаётся своим (в «Объединить»), чужой ложится как был, строки
    /// ссылаются на наши треки (ожидающий — его id; не вошедший — прежний id: трек «удалён», играет потоком по ключу).
    /// Лишние старые дни уберёт следующее `saveDailyMix`.
    private mutating func importDaily() throws {
        guard try db.tableExists("daily_mix") else { return }
        let local = Set(try String.fetchAll(db, sql: "SELECT DISTINCT day FROM daily_mix"))
        for row in backup.rows("daily_mix") {
            guard let day = row.string("day"), !local.contains(day) else { continue }
            try insert("daily_mix", row, ["track_id": dv(trackRef(row.string("track_id")))], conflict: "OR IGNORE")
            summary.otherTables["daily_mix", default: 0] += db.changesCount
        }
    }

    /// «Распознанное» (v14): по времени, названию и исполнителю; id — прежний, если свободен.
    private mutating func importRecognized() throws {
        guard try db.tableExists("recognized_song") else { return }
        for song in backup.rows("recognized_song") {
            let duplicate = try Bool.fetchOne(db, sql: """
                SELECT EXISTS (SELECT 1 FROM recognized_song WHERE recognized_at = ? AND title = ? AND artist = ?)
                """, arguments: [song["recognized_at"]?.databaseValue, song.string("title"), song.string("artist")])
                ?? false
            guard !duplicate else { continue }
            try insert("recognized_song", song, try takenID("recognized_song", song.int("id")) ? ["id": .null] : [:])
            summary.otherTables["recognized_song", default: 0] += 1
        }
    }

    /// Целочисленный id уже занят у нас.
    private func takenID(_ table: String, _ id: Int64?) throws -> Bool {
        guard let id else { return false }
        return try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM \(table.quotedDatabaseIdentifier) WHERE id = ?)",
                                 arguments: [id]) ?? false
    }

    // MARK: - Общий путь (точка расширения)

    /// Таблицы, которых этот код не знает по имени: по первичному ключу, пересечением столбцов. Строка с тем же
    /// ключом уже есть — остаётся наша; строка, которая не легла по другой причине (NOT NULL, CHECK, внешний ключ),
    /// пропускается и считается. Таблицы нет в базе — пропуск с отметкой.
    private mutating func importGeneric() throws {
        for table in backup.tables.keys.sorted() where BackupTables.isGeneric(table) {
            guard try db.tableExists(table) else {
                summary.unknownTables.append(table)
                continue
            }
            var added = 0
            for row in backup.rows(table) {
                do {
                    try db.inSavepoint {
                        try insertRow(table, row, [:], conflict: "")
                        return .commit
                    }
                    added += 1
                } catch let error as DatabaseError where error.extendedResultCode == .SQLITE_CONSTRAINT_PRIMARYKEY
                    || error.extendedResultCode == .SQLITE_CONSTRAINT_UNIQUE {
                    continue
                } catch {
                    summary.skippedRows += 1
                }
            }
            summary.otherTables[table] = added
        }
    }

    // MARK: - Артисты, альбомы, обложки

    private mutating func localArtist(_ backupID: String?) throws -> String? {
        guard let backupID else { return nil }
        if let cached = artistMap[backupID] { return cached }
        guard let row = artistRows[backupID], let name = row.string("name") else {
            artistMap[backupID] = .some(nil)
            return nil
        }
        let sortName = row.string("sort_name") ?? LibraryStore.searchText(name)
        let id: String
        if let found = try String.fetchOne(db, sql: """
            SELECT id FROM artist WHERE sort_name = ? ORDER BY (id = ?) DESC LIMIT 1
            """, arguments: [sortName, backupID]) {
            id = found
        } else {
            id = try freeID("artist", backupID)
            try insert("artist", row, ["id": dv(id), "sort_name": dv(sortName)])
        }
        artistMap[backupID] = id
        return id
    }

    /// Обложка — только если её файл есть в Covers (уровень «данные» обложек не несёт: скачивание принесёт свою).
    private mutating func localCover(_ backupID: String?) throws -> String? {
        guard let backupID else { return nil }
        if let cached = coverMap[backupID] { return cached }
        guard let row = coverRows[backupID], let sha = row.string("sha256"), covers.contains(sha) else {
            coverMap[backupID] = .some(nil)
            return nil
        }
        let id: String
        if let found = try String.fetchOne(db, sql: "SELECT id FROM cover WHERE sha256 = ?", arguments: [sha]) {
            id = found
        } else {
            id = try freeID("cover", backupID)
            try insert("cover", row, ["id": dv(id)])
        }
        coverMap[backupID] = id
        return id
    }

    /// Альбом по названию и артисту (как `findOrCreateAlbum`); у найденного пустые год, browseID и обложка
    /// дописываются (в «Заменить всё» — значения копии важнее).
    private mutating func localAlbum(_ backupID: String?) throws -> String? {
        guard let backupID else { return nil }
        if let cached = albumMap[backupID] { return cached }
        guard let row = albumRows[backupID], let title = row.string("title") else {
            albumMap[backupID] = .some(nil)
            return nil
        }
        let artistID = try localArtist(row.string("artist_id"))
        let coverID = try localCover(row.string("cover_id"))
        let id: String
        if let found = try String.fetchOne(db, sql: """
            SELECT id FROM album WHERE title = ? AND artist_id IS ? ORDER BY (id = ?) DESC LIMIT 1
            """, arguments: [title, artistID, backupID]) {
            id = found
            let sql = mode == .replace
                ? "UPDATE album SET year = COALESCE(?, year), browse_id = COALESCE(?, browse_id), cover_id = COALESCE(?, cover_id) WHERE id = ?"
                : "UPDATE album SET year = COALESCE(year, ?), browse_id = COALESCE(browse_id, ?), cover_id = COALESCE(cover_id, ?) WHERE id = ?"
            try db.execute(sql: sql, arguments: [row.int("year"), row.string("browse_id"), coverID, id])
        } else {
            id = try freeID("album", backupID)
            try insert("album", row, ["id": dv(id), "artist_id": dv(artistID), "cover_id": dv(coverID)])
        }
        albumMap[backupID] = id
        return id
    }

    // MARK: - Помощники

    private func source(of trackID: String) -> (provider: String, providerID: String)? {
        for row in [passports[trackID], pendings[trackID]] {
            if let row, let provider = row.string("provider"), let id = row.string("provider_id") { return (provider, id) }
        }
        return nil
    }

    /// Трек библиотеки, совпавший с треком копии: по id, потом по источнику (паспорт, ожидающая строка).
    private func matchLocal(_ row: BackupRow) throws -> LocalTrack? {
        if let id = row.string("id"), let local = try fetchLocal(id) { return local }
        guard let id = row.string("id"), let source = source(of: id) else { return nil }
        for table in ["passport", "track_pending"] {
            if let found = try String.fetchOne(db, sql: """
                SELECT track_id FROM \(table) WHERE provider = ? AND provider_id = ? LIMIT 1
                """, arguments: [source.provider, source.providerID]), let local = try fetchLocal(found) {
                return local
            }
        }
        return nil
    }

    private func fetchLocal(_ id: String) throws -> LocalTrack? {
        try Row.fetchOne(db, sql: """
            SELECT t.id, t.status, t.created_at, t.liked_at,
                   COALESCE((SELECT provider || ':' || provider_id FROM passport WHERE track_id = t.id),
                            (SELECT provider || ':' || provider_id FROM track_pending WHERE track_id = t.id)) AS source_key
            FROM track t WHERE t.id = ?
            """, arguments: [id]).map {
            LocalTrack(id: $0["id"], status: $0["status"], createdAt: $0["created_at"], likedAt: $0["liked_at"],
                       sourceKey: $0["source_key"])
        }
    }

    /// Строка списка или отметки: скачанный или ожидающий; не вошедший — nil.
    private func localTrackID(_ backupID: String?) -> String? {
        guard let backupID else { return nil }
        switch targets[backupID] {
        case .saved(let id)?: return id
        case .pending(let id, _)?: return id
        default: return nil
        }
    }

    /// Ссылка без внешнего ключа (клип, источник рендера): на наш трек; не вошедший — прежний id («Трек удалён»).
    private func trackRef(_ backupID: String?) -> String? {
        guard let backupID else { return nil }
        return localTrackID(backupID) ?? backupID
    }

    /// Версия клипа: восстановленная — её новый id; совпавший трек — его версия с тем же id или текущая.
    private func versionRef(track: String?, version: String?) throws -> String? {
        guard let version else { return nil }
        if let mapped = versionMap[version] { return mapped }
        guard let track, case .saved(let local)? = targets[track] else { return version }
        if try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM file_version WHERE id = ? AND track_id = ?)",
                             arguments: [version, local]) == true {
            return version
        }
        return try String.fetchOne(db, sql: "SELECT id FROM file_version WHERE track_id = ? AND is_current = 1",
                                   arguments: [local]) ?? version
    }

    private func display(_ row: BackupRow) -> String {
        let title = row.string("title") ?? "Без названия"
        guard let artist = row.string("artist_id").flatMap({ artistRows[$0]?.string("name") }) else { return title }
        return "\(title) — \(artist)"
    }

    private func isBackupNewer(than createdAt: String) -> Bool {
        guard let exportedAt, let created = Self.parseDate(createdAt) else { return false }
        return exportedAt > created
    }

    /// ISO-8601 UTC с долями секунды и без.
    static func parseDate(_ text: String) -> Date? {
        (try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
            ?? (try? Date(text, strategy: .iso8601))
    }

    private func insertFTS(id: String, title: String, artistID: String?, albumID: String?, artistsJSON: String?) throws {
        let artist = try artistID.flatMap { try String.fetchOne(db, sql: "SELECT name FROM artist WHERE id = ?", arguments: [$0]) }
        let album = try albumID.flatMap { try String.fetchOne(db, sql: "SELECT title FROM album WHERE id = ?", arguments: [$0]) }
        try db.execute(sql: "INSERT INTO track_fts (track_id, title, artist, album) VALUES (?, ?, ?, ?)",
                       arguments: [id, LibraryStore.searchText(title),
                                   LibraryStore.ftsArtist(artist, credits: LibraryStore.artists(fromJSON: artistsJSON)),
                                   LibraryStore.searchText(album)])
    }

    /// id копии, если он свободен в таблице; иначе новый.
    private func freeID(_ table: String, _ id: String) throws -> String {
        let taken = try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM \(table.quotedDatabaseIdentifier) WHERE id = ?)",
                                      arguments: [id]) ?? false
        return taken ? LibraryStore.newID() : id
    }

    private mutating func columns(_ table: String) throws -> [String] {
        if let cached = columnCache[table] { return cached }
        let names = try db.columns(in: table).map(\.name)
        columnCache[table] = names
        return names
    }

    /// Вставка: столбцы таблицы, для которых есть значение в `overrides` или в строке копии. Остальные — по умолчанию
    /// схемы. Лишние ключи строки (столбцы, которых в этой базе нет) пропускаются.
    private mutating func insert(_ table: String, _ row: BackupRow, _ overrides: [String: DatabaseValue] = [:],
                                 conflict: String = "") throws {
        do {
            try insertRow(table, row, overrides, conflict: conflict)
        } catch let error as DatabaseError {
            throw BackupError.corrupt("\(table): \(error.message ?? error.description)")
        }
    }

    private mutating func insertRow(_ table: String, _ row: BackupRow, _ overrides: [String: DatabaseValue],
                                    conflict: String) throws {
        var names: [String] = []
        var values: [DatabaseValue] = []
        for column in try columns(table) {
            if let value = overrides[column] {
                names.append(column)
                values.append(value)
            } else if let value = row[column] {
                names.append(column)
                values.append(value.databaseValue)
            }
        }
        guard !names.isEmpty else { return }
        let marks = Array(repeating: "?", count: names.count).joined(separator: ", ")
        let list = names.map(\.quotedDatabaseIdentifier).joined(separator: ", ")
        try db.execute(sql: "INSERT \(conflict) INTO \(table.quotedDatabaseIdentifier) (\(list)) VALUES (\(marks))",
                       arguments: StatementArguments(values))
    }

    private func dv(_ value: String?) -> DatabaseValue { value?.databaseValue ?? .null }
}
