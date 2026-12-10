import Foundation
import GRDB
import Core

/// Чью обложку менять: одного трека или всего альбома (шторка «Обложка», план 04).
public enum CoverScope: Sendable, Equatable, Hashable {
    case track(String)
    case album(String)
}

/// Распознанные или исправленные руками поля готового трека.
public struct MetadataEdit: Sendable, Equatable {
    public var title: String
    public var artistName: String?
    public var albumTitle: String?
    public var year: Int?

    public init(title: String, artistName: String?, albumTitle: String?, year: Int?) {
        self.title = title
        self.artistName = artistName
        self.albumTitle = albumTitle
        self.year = year
    }
}

/// Трек с кадром видео вместо обложки и то, что менять: свою обложку трека или обложку его альбома.
public struct VideoFrameCover: Sendable, Equatable {
    public var track: LibraryTrack
    public var scope: CoverScope

    public init(track: LibraryTrack, scope: CoverScope) {
        self.track = track
        self.scope = scope
    }
}

/// План 04: правка метаданных и обложки готового трека. Схема не меняется: происхождение обложки — `cover.source`,
/// распознанность полей — `track.status` (`ok` / `needs_review`).
extension LibraryStore {
    /// Поля трека одной транзакцией: название, артист, альбом, год, `track_fts`, статус `ok`.
    /// Обложка `cover`: у трека в альбоме — альбому, если у того её ещё нет (своя у трека снимается, когда у альбома
    /// есть обложка); у трека без альбома — самому треку. Нет `cover` — прежняя остаётся.
    /// Осиротевшие артист, альбом и обложки удаляются; файлы обложек — после транзакции (сбой — в debug.log).
    /// Трек правлен руками (`editTrack`) — поля ложатся в слой источника (`underEdit`): на экранах остаётся правка,
    /// «Вернуть исходные данные» поставит эти. Обложка — как обычно (её правка руками не держит).
    /// replacingEdit — явный выбор пользователя («Готово» в шторке распознавания): правка снимается, на экранах — то,
    /// что он выбрал (это и есть новое «исходное»).
    public func applyMetadata(trackID: String, _ edit: MetadataEdit, cover: CoverRecord? = nil,
                              replacingEdit: Bool = false) throws {
        let orphanCovers = try db.write { db -> [String] in
            if replacingEdit {
                try db.execute(sql: "DELETE FROM track_edit WHERE track_id = ?", arguments: [trackID])
            }
            var (refs, layered) = try Self.underEdit(db, trackID: trackID) {
                try Self.writeMetadata(db, trackID: trackID, edit, cover: cover)
            }
            refs.merge(layered)
            return try Self.dropOrphans(db, refs)
        }
        removeCoverFiles(orphanCovers, context: "metadata \(trackID)")
    }

    /// Запись `applyMetadata` без проверки сиротства: прежние артист, альбом и обложки — на проверку вызывающему.
    static func writeMetadata(_ db: Database, trackID: String, _ edit: MetadataEdit,
                              cover: CoverRecord?) throws -> SettledRefs {
        guard let old = try Row.fetchOne(db, sql: """
            SELECT artist_id, album_id, cover_id FROM track WHERE id = ? AND status != 'pending'
            """, arguments: [trackID]) else {
            throw LibraryError.trackNotFound(trackID)
        }
        let oldArtist: String? = old["artist_id"]
        let oldAlbum: String? = old["album_id"]
        let oldCover: String? = old["cover_id"]
        let artistID = try edit.artistName.map { try findOrCreateArtist(db, name: $0) }
        let coverID = try cover.map { try upsertCover(db, $0) }
        let albumID = try edit.albumTitle.map {
            try findOrCreateAlbum(db, title: $0, artistID: artistID, coverID: coverID, year: edit.year)
        }
        var trackCover = oldCover
        if let albumID {
            let albumCover = try String.fetchOne(db, sql: "SELECT cover_id FROM album WHERE id = ?", arguments: [albumID])
            if albumCover != nil { trackCover = nil }
        } else if let coverID {
            trackCover = coverID
        }
        // исполнители по отдельности (план 16) были про прежнего артиста — без них меню поделит строку
        try db.execute(sql: """
            UPDATE track SET title = ?, artist_id = ?, album_id = ?, year = ?, cover_id = ?, status = 'ok',
              artists = CASE WHEN artist_id IS ? THEN artists ELSE NULL END
            WHERE id = ?
            """, arguments: [edit.title, artistID, albumID, edit.year, trackCover, artistID, trackID])
        try db.execute(sql: "UPDATE track_fts SET title = ?, artist = ?, album = ? WHERE track_id = ?",
                       arguments: [searchText(edit.title), searchText(edit.artistName),
                                   searchText(edit.albumTitle), trackID])
        return SettledRefs(artistIDs: [oldArtist], albumIDs: [oldAlbum], coverIDs: [oldCover, coverID])
    }

    /// Обложка трека или всего альбома. `.album`: обложка у альбома, свои обложки треков альбома снимаются.
    /// Прежние обложки, на которые больше никто не ссылается, удаляются из `cover` и с диска.
    public func setCover(_ cover: CoverRecord, scope: CoverScope) throws {
        let orphanCovers = try db.write { db -> [String] in
            let coverID = try Self.upsertCover(db, cover)
            var previous: [String?] = []
            switch scope {
            case .track(let id):
                guard let old = try Row.fetchOne(db, sql: "SELECT cover_id FROM track WHERE id = ? AND status != 'pending'",
                                                 arguments: [id]) else {
                    throw LibraryError.trackNotFound(id)
                }
                previous.append(old["cover_id"])
                try db.execute(sql: "UPDATE track SET cover_id = ? WHERE id = ?", arguments: [coverID, id])
            case .album(let id):
                guard let old = try Row.fetchOne(db, sql: "SELECT cover_id FROM album WHERE id = ?", arguments: [id]) else {
                    throw LibraryError.albumNotFound(id)
                }
                previous.append(old["cover_id"])
                previous += try String?.fetchAll(db, sql: "SELECT cover_id FROM track WHERE album_id = ?", arguments: [id])
                try db.execute(sql: "UPDATE album SET cover_id = ? WHERE id = ?", arguments: [coverID, id])
                try db.execute(sql: "UPDATE track SET cover_id = NULL WHERE album_id = ?", arguments: [id])
            }
            return try Self.dropOrphans(db, artistIDs: [], albumIDs: [], coverIDs: previous)
        }
        removeCoverFiles(orphanCovers, context: "cover \(scope)")
    }

    /// Треки, у которых вместо обложки кадр видео: `cover.source = 'youtube_frame'` и картинка не квадрат.
    /// Квадратные миниатюры YouTube Music — настоящие обложки, их не трогаем.
    public func tracksWithVideoFrameCovers() throws -> [VideoFrameCover] {
        try db.read { db in
            var scopes: [String: CoverScope] = [:]
            for row in try Row.fetchAll(db, sql: """
                SELECT t.id, t.cover_id, t.album_id FROM track t
                LEFT JOIN album al ON al.id = t.album_id
                JOIN cover c ON c.id = COALESCE(t.cover_id, al.cover_id)
                WHERE c.source = ? AND c.width != c.height AND t.status != 'pending'
                """, arguments: [CoverSource.youtubeFrame.rawValue]) {
                let id: String = row["id"]
                let own: String? = row["cover_id"]
                let album: String? = row["album_id"]
                scopes[id] = own == nil ? album.map(CoverScope.album) ?? .track(id) : .track(id)
            }
            return try Self.fetchTracks(db).compactMap { track in
                scopes[track.id].map { VideoFrameCover(track: track, scope: $0) }
            }
        }
    }

    /// Разовый проход «квадратные обложки» переписал файлы (sha256 → средний цвет квадрата): подложка альбома — от
    /// самой обложки, а не от чёрных полей кадра. width/height не трогаем: это форма исходника («Кадр видео»).
    public func updateCoverTints(_ tints: [String: String]) throws {
        guard !tints.isEmpty else { return }
        try db.write { db in
            for (sha, tint) in tints {
                try db.execute(sql: "UPDATE cover SET tint_hex = ? WHERE sha256 = ?", arguments: [tint, sha])
            }
        }
    }

    /// Распознавание сомнительное: поля от TitleCleaner, кандидаты — в шторке. Трек виден везде, как раньше.
    /// Ожидающие (план 16) и правленные руками (`editTrack`: пользователь уже решил) не трогаем.
    public func markNeedsReview(_ trackID: String) throws {
        try db.write { db in
            try db.execute(sql: """
                UPDATE track SET status = 'needs_review' WHERE id = ? AND status != 'pending'
                  AND NOT EXISTS (SELECT 1 FROM track_edit WHERE track_id = track.id)
                """, arguments: [trackID])
        }
    }

    /// «Оставить как есть»: поля остаются, трек больше не ждёт проверки.
    public func markReviewed(_ trackID: String) throws {
        try db.write { db in
            try db.execute(sql: "UPDATE track SET status = 'ok' WHERE id = ? AND status = 'needs_review'",
                           arguments: [trackID])
        }
    }

    /// Треки, ждущие проверки распознавания, старые первыми: шторка откроется по очереди при следующем входе.
    public func tracksNeedingReview() throws -> [LibraryTrack] {
        try db.read { db in
            let ids = Set(try String.fetchAll(db, sql: "SELECT id FROM track WHERE status = 'needs_review'"))
            guard !ids.isEmpty else { return [] }
            return try Self.fetchTracks(db).filter { ids.contains($0.id) }.reversed()
        }
    }

    // MARK: - Сироты

    /// Альбомы без треков, артисты без треков и альбомов, обложки без ссылок — удаляются (кандидаты — переданные id).
    /// Возвращает sha256 удалённых обложек: их файлы удаляет вызывающий после транзакции. Одно правило для
    /// удаления трека и правки его метаданных.
    static func dropOrphans(_ db: Database, artistIDs: [String?], albumIDs: [String?], coverIDs: [String?]) throws -> [String] {
        var artists = artistIDs.compactMap { $0 }
        var covers = coverIDs.compactMap { $0 }
        for id in Set(albumIDs.compactMap { $0 }) {
            guard try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM track WHERE album_id = ?", arguments: [id]) == 0,
                  let album = try Row.fetchOne(db, sql: "SELECT artist_id, cover_id FROM album WHERE id = ?",
                                               arguments: [id]) else { continue }
            try db.execute(sql: "DELETE FROM album WHERE id = ?", arguments: [id])
            if let artist: String = album["artist_id"] { artists.append(artist) }
            if let cover: String = album["cover_id"] { covers.append(cover) }
        }
        for id in Set(artists) {
            try db.execute(sql: """
                DELETE FROM artist WHERE id = ?
                  AND NOT EXISTS (SELECT 1 FROM track WHERE artist_id = ?)
                  AND NOT EXISTS (SELECT 1 FROM album WHERE artist_id = ?)
                """, arguments: [id, id, id])
        }
        return try unusedCoverSHA256s(db, candidates: covers)
    }

    /// Обложки-кандидаты, на которые больше не ссылаются ни трек, ни альбом: строки удаляются, sha256 возвращаются.
    static func unusedCoverSHA256s(_ db: Database, candidates: [String]) throws -> [String] {
        var removed: [String] = []
        for id in Set(candidates) {
            let unused = try Bool.fetchOne(db, sql: """
                SELECT NOT EXISTS (SELECT 1 FROM track WHERE cover_id = ?) AND NOT EXISTS (SELECT 1 FROM album WHERE cover_id = ?)
                """, arguments: [id, id]) ?? false
            guard unused, let sha = try String.fetchOne(db, sql: "SELECT sha256 FROM cover WHERE id = ?", arguments: [id]) else {
                continue
            }
            try db.execute(sql: "DELETE FROM cover WHERE id = ?", arguments: [id])
            removed.append(sha)
        }
        return removed
    }

    /// Covers/<sha>.heic и <sha>_t.heic. Сбой удаления не откатывает базу — запись в debug.log.
    func removeCoverFiles(_ sha256s: [String], context: String) {
        let fm = FileManager.default
        for sha in sha256s {
            for file in [paths.coverURL(sha256: sha), paths.coverThumbURL(sha256: sha)]
            where fm.fileExists(atPath: file.path(percentEncoded: false)) {
                do {
                    try fm.removeItem(at: file)
                } catch {
                    DebugLog.append("\(context) stage=cover-file file=\(file.lastPathComponent) error=\(String(reflecting: error))",
                                    paths: paths)
                }
            }
        }
    }
}
