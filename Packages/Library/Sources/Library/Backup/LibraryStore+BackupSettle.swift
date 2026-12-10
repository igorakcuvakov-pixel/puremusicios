import Foundation
import GRDB

/// План 23: ожидающий трек из резервной копии скачался — восстановленное переходит на скачанный.
extension LibraryStore {
    /// Строки, на которые ссылался ожидающий: после его удаления проверяются на сиротство (`dropOrphans`).
    struct SettledRefs {
        var artistIDs: [String?] = []
        var albumIDs: [String?] = []
        var coverIDs: [String?] = []
    }

    /// Всегда: клипы миксапов, источники рендеров и «последний рендер», указывавшие на ожидающий, — на скачанный трек
    /// и его текущую версию (импорт копии сохраняет id клипа, а у скачанного трека id новый).
    /// Ожидающий из копии (у обычного ожидающего нет артиста, альбома, обложки, года и номера — их пишет скачивание):
    /// скачанному — исходная дата добавления (порядок «Треков» как был), год и номер, своя обложка трека.
    /// Обложка, скачанная с источника, остаётся без ссылок, если у восстановленного альбома своя, — она в кандидатах
    /// на удаление.
    static func settleRestored(_ db: Database, pendingID: String, into trackID: String) throws -> SettledRefs {
        try db.execute(sql: """
            UPDATE mashup_clip SET source_track_id = ?,
              source_file_version_id = COALESCE((SELECT id FROM file_version WHERE track_id = ? AND is_current = 1),
                                                source_file_version_id)
            WHERE source_track_id = ?
            """, arguments: [trackID, trackID, pendingID])
        try db.execute(sql: "UPDATE mashup_source SET source_track_id = ? WHERE source_track_id = ?",
                       arguments: [trackID, pendingID])
        try db.execute(sql: "UPDATE mashup_project SET last_render_track_id = ? WHERE last_render_track_id = ?",
                       arguments: [trackID, pendingID])
        var refs = SettledRefs()
        // Задача очереди — единственное, что отличает перекачку (копия, Яндекс) от обычного ⤓: её данные главнее
        // того, что принесла загрузка (название видео, кадр).
        let intent = try String.fetchOne(db, sql: """
            SELECT j.intent FROM download_job j JOIN track_pending tp
              ON tp.provider = j.provider AND tp.provider_id = j.provider_id WHERE tp.track_id = ?
            """, arguments: [pendingID])
        if let intent, isRestoreIntent(intent) {
            refs = try applyQueuedIdentity(db, pendingID: pendingID, into: trackID)
        }
        try settlePodcast(db, pendingID: pendingID, into: trackID)
        guard let pending = try Row.fetchOne(db, sql: """
            SELECT artist_id, album_id, cover_id, year, track_no, created_at FROM track WHERE id = ?
            """, arguments: [pendingID]) else { return refs }
        let artistID: String? = pending["artist_id"]
        let albumID: String? = pending["album_id"]
        let coverID: String? = pending["cover_id"]
        let year: Int? = pending["year"]
        let trackNo: Int? = pending["track_no"]
        guard artistID != nil || albumID != nil || coverID != nil || year != nil || trackNo != nil else {
            return refs
        }
        refs.artistIDs.append(artistID)
        refs.albumIDs.append(albumID)
        refs.coverIDs.append(coverID)
        let createdAt: String = pending["created_at"]
        try db.execute(sql: """
            UPDATE track SET created_at = ?, year = COALESCE(?, year), track_no = COALESCE(?, track_no) WHERE id = ?
            """, arguments: [createdAt, year, trackNo, trackID])
        if let coverID, try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM cover WHERE id = ?)",
                                          arguments: [coverID]) == true {
            let old = try String.fetchOne(db, sql: "SELECT cover_id FROM track WHERE id = ?", arguments: [trackID])
            try db.execute(sql: "UPDATE track SET cover_id = ? WHERE id = ?", arguments: [coverID, trackID])
            refs.coverIDs.append(old)
        }
        // Скачанная обложка не нужна, если у восстановленного альбома своя: строка без ссылок.
        refs.coverIDs += try String.fetchAll(db, sql: """
            SELECT id FROM cover c WHERE NOT EXISTS (SELECT 1 FROM track WHERE cover_id = c.id)
              AND NOT EXISTS (SELECT 1 FROM album WHERE cover_id = c.id)
            """)
        return refs
    }

    /// План 26: ручной вид ожидающего (из копии или выбранный до скачивания) побеждает авто-правило загрузки;
    /// продолжение и «прослушано» из копии переходят на скачанный.
    private static func settlePodcast(_ db: Database, pendingID: String, into trackID: String) throws {
        guard let pending = try Row.fetchOne(db, sql: """
            SELECT kind, kind_manual, resume_seconds, resume_at, played FROM track WHERE id = ?
            """, arguments: [pendingID]) else { return }
        if (pending["kind_manual"] as Int?) == 1 {
            try db.execute(sql: "UPDATE track SET kind = ?, kind_manual = 1 WHERE id = ?",
                           arguments: [pending["kind"] as String?, trackID])
        }
        if let at = pending["resume_at"] as Double? {
            try db.execute(sql: "UPDATE track SET resume_seconds = ?, resume_at = ?, played = ? WHERE id = ?",
                           arguments: [pending["resume_seconds"] as Double?, at, pending["played"] as Int?, trackID])
        }
    }

    /// Перекачка по задаче очереди: копия (`backup`) и переезд из Яндекса (`yandex`). Их сохранения не распознаются
    /// заново (ни шторки, ни автоперезаписи) — данные пришли готовыми.
    public static func isRestoreIntent(_ intent: String) -> Bool {
        intent == "backup" || intent == "yandex"
    }

    /// Название, исполнители, артист и альбом ожидающего из перекачки (то, что знала копия или Яндекс) побеждают
    /// скачанное: загрузка принесла название видео и канал. Чего ожидающий не знал — остаётся от загрузки.
    /// Обложка, год, номер и дата — в `settleRestored`. Возвращает строки на проверку сиротства.
    private static func applyQueuedIdentity(_ db: Database, pendingID: String, into trackID: String) throws -> SettledRefs {
        guard let known = try Row.fetchOne(db, sql: """
            SELECT t.title, t.artists, t.artist_id, t.album_id, t.year, tp.artist_name, tp.album_title
            FROM track t JOIN track_pending tp ON tp.track_id = t.id WHERE t.id = ?
            """, arguments: [pendingID]),
              let old = try Row.fetchOne(db, sql: "SELECT artist_id, album_id, cover_id FROM track WHERE id = ?",
                                         arguments: [trackID]) else { return SettledRefs() }
        let artistName: String? = known["artist_name"]
        let albumTitle: String? = known["album_title"]
        var artistID: String? = known["artist_id"]
        if artistID == nil, let artistName, !artistName.isEmpty {
            artistID = try findOrCreateArtist(db, name: artistName)
        }
        var albumID: String? = known["album_id"]
        if albumID == nil, let albumTitle, !albumTitle.isEmpty {
            albumID = try findOrCreateAlbum(db, title: albumTitle, artistID: artistID ?? old["artist_id"], coverID: nil,
                                            year: known["year"])
        }
        let title: String = known["title"]
        let credits: String? = known["artists"]
        try db.execute(sql: """
            UPDATE track SET title = ?, artist_id = COALESCE(?, artist_id), album_id = COALESCE(?, album_id),
              artists = COALESCE(?, artists)
            WHERE id = ?
            """, arguments: [title, artistID, albumID, credits, trackID])
        // Своя обложка трека, принесённая загрузкой, не перебивает обложку альбома (правило `applyMetadata`).
        if let albumID, try String.fetchOne(db, sql: "SELECT cover_id FROM album WHERE id = ?", arguments: [albumID]) != nil {
            try db.execute(sql: "UPDATE track SET cover_id = NULL WHERE id = ?", arguments: [trackID])
        }
        if let now = try Row.fetchOne(db, sql: """
            SELECT t.artists, a.name AS artist, al.title AS album FROM track t
            LEFT JOIN artist a ON a.id = t.artist_id LEFT JOIN album al ON al.id = t.album_id WHERE t.id = ?
            """, arguments: [trackID]) {
            let artist: String? = now["artist"]
            let album: String? = now["album"]
            let json: String? = now["artists"]
            try db.execute(sql: "UPDATE track_fts SET title = ?, artist = ?, album = ? WHERE track_id = ?",
                           arguments: [searchText(title), ftsArtist(artist, credits: artists(fromJSON: json)),
                                       searchText(album), trackID])
        }
        return SettledRefs(artistIDs: [old["artist_id"]], albumIDs: [old["album_id"]], coverIDs: [old["cover_id"]])
    }
}
