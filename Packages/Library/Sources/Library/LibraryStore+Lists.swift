import Foundation
import GRDB
import Core

/// «Мне нравится», плейлисты и ожидающие треки (план 16). «Мне нравится» — `track.liked_at`, плейлисты — `playlist`
/// и `playlist_item` (§4.4, §7.1), ожидающие — `track` со статусом 'pending' + `track_pending`.
extension LibraryStore {
    // MARK: - Положить

    /// Дата лайка и списков: ISO-8601 UTC с миллисекундами — два лайка в одну секунду не теряют порядок.
    /// 1_796_493_731.25 → "2026-12-05T18:02:11.250Z". План 09 передаёт сюда даты из Яндекса.
    public static func likeStamp(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }

    /// Положить трек библиотеки (скачанный или ожидающий) в «Мне нравится» или в конец плейлиста.
    /// Уже там — `added == false`, дата и позиция прежние. Нет трека — trackNotFound, нет плейлиста — playlistNotFound.
    @discardableResult
    public func place(trackID: String, in placement: Placement, at date: Date = .now) throws -> Placed {
        let stamp = Self.likeStamp(date)
        return try db.write { db in
            guard let status = try String.fetchOne(db, sql: "SELECT status FROM track WHERE id = ?",
                                                   arguments: [trackID]) else {
                throw LibraryError.trackNotFound(trackID)
            }
            let added = try Self.put(db, trackID: trackID, in: placement, stamp: stamp)
            return Placed(trackID: trackID, isPending: status == "pending", added: added)
        }
    }

    /// Положить строку, которой может не быть в библиотеке: скачана (есть паспорт) — кладётся скачанный трек;
    /// уже ожидает — та же строка, причина прошлого сбоя снимается (вызывающий снова ставит на скачивание);
    /// иначе — новая ожидающая строка. Скачивание запускает вызывающий, если `Placed.isPending`.
    @discardableResult
    public func place(_ pending: PendingTrack, in placement: Placement, at date: Date = .now) throws -> Placed {
        let stamp = Self.likeStamp(date)
        return try db.write { db in
            let trackID: String
            let isPending: Bool
            if let saved = try Self.savedTrackID(db, provider: pending.provider, providerID: pending.providerID) {
                (trackID, isPending) = (saved, false)
            } else if let waiting = try Self.pendingID(db, provider: pending.provider, providerID: pending.providerID) {
                try db.execute(sql: "UPDATE track_pending SET fail_reason = NULL WHERE track_id = ?", arguments: [waiting])
                (trackID, isPending) = (waiting, true)
            } else {
                (trackID, isPending) = (try Self.insertPending(db, pending, stamp: stamp), true)
            }
            let added = try Self.put(db, trackID: trackID, in: placement, stamp: stamp)
            return Placed(trackID: trackID, isPending: isPending, added: added)
        }
    }

    /// Снять лайк: трек уходит только из «Мне нравится», файл остаётся (решение 4). Ожидающий, которого больше нет
    /// ни в одном списке, удаляется и возвращается — вызывающий останавливает его загрузку. Не лайкнут — ничего.
    @discardableResult
    public func unlike(trackID: String, at date: Date = .now) throws -> PendingTrack? {
        let stamp = Self.likeStamp(date)
        return try db.write { db in
            try db.execute(sql: "UPDATE track SET liked_at = NULL WHERE id = ? AND liked_at IS NOT NULL",
                           arguments: [trackID])
            guard db.changesCount > 0 else { return nil }
            try db.execute(sql: "INSERT INTO journal_mark (track_id, at, kind) VALUES (?, ?, 'unlike')",
                           arguments: [trackID, stamp])
            return try Self.dropIfUnplaced(db, trackID: trackID)
        }
    }

    // MARK: - Ожидающие

    /// Ожидающий скачался (`DownloadState.done(trackID:)`): его лайк, плейлисты и отметки журнала переходят
    /// на скачанный трек, ожидающие строки удаляются. Лайк у скачанного уже был — остаётся прежний; в плейлисте он
    /// уже был — не дублируется. Исполнители — ожидающего, если у скачанного своих нет (Archive за строку YouTube).
    /// Ожидающего с таким источником нет — false.
    /// План 23: ожидающий из резервной копии отдаёт и восстановленное (`settleRestored`), клипы миксапов на нём
    /// переходят на скачанный трек.
    @discardableResult
    public func settlePending(provider: Provider, providerID: String, into trackID: String) throws -> Bool {
        let (settled, orphanCovers) = try db.write { db -> (Bool, [String]) in
            guard let pendingID = try Self.pendingID(db, provider: provider, providerID: providerID),
                  pendingID != trackID else { return (false, []) }
            guard try String.fetchOne(db, sql: "SELECT status FROM track WHERE id = ?", arguments: [trackID])
                    .map({ $0 != "pending" }) == true else {
                throw LibraryError.trackNotFound(trackID)
            }
            try db.execute(sql: """
                UPDATE track SET
                  liked_at = COALESCE(liked_at, (SELECT liked_at FROM track WHERE id = ?)),
                  artists = COALESCE(artists, (SELECT artists FROM track WHERE id = ?))
                WHERE id = ?
                """, arguments: [pendingID, pendingID, trackID])
            try db.execute(sql: """
                INSERT OR IGNORE INTO playlist_item (playlist_id, track_id, position)
                SELECT playlist_id, ?, position FROM playlist_item WHERE track_id = ?
                """, arguments: [trackID, pendingID])
            try db.execute(sql: "UPDATE journal_mark SET track_id = ? WHERE track_id = ?", arguments: [trackID, pendingID])
            // Скачанный трек правлен руками (ожидающий лёг на готовый трек): перекачка пишет в слой источника.
            var (refs, layered) = try Self.underEdit(db, trackID: trackID) {
                try Self.settleRestored(db, pendingID: pendingID, into: trackID)
            }
            refs.merge(layered)
            refs.merge(try Self.adoptEdit(db, from: pendingID, into: trackID))
            try Self.deletePending(db, trackID: pendingID)
            let orphans = try Self.dropOrphans(db, refs)
            return (true, orphans)
        }
        removeCoverFiles(orphanCovers, context: "settle \(providerID)")
        return settled
    }

    /// Ожидающий не скачался: причина видна и после перезапуска; nil — снова в пути. Нет такого — ничего.
    public func markPending(provider: Provider, providerID: String, failReason: String?) throws {
        try db.write { db in
            try db.execute(sql: "UPDATE track_pending SET fail_reason = ? WHERE provider = ? AND provider_id = ?",
                           arguments: [failReason, provider.rawValue, providerID])
        }
    }

    /// Все ожидающие, старые первыми (`resumePending` при запуске).
    public func pendingTracks() throws -> [PendingTrack] {
        try db.read { db in
            try Row.fetchAll(db, sql: Self.pendingSelect + " ORDER BY tp.requested_at, t.rowid").map(Self.decodePending)
        }
    }

    // MARK: - Плейлисты

    /// Новый плейлист; имя без пробелов по краям, пустое — emptyPlaylistName. Одинаковые имена можно (решение 5).
    @discardableResult
    public func createPlaylist(name: String, at date: Date = .now) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw LibraryError.emptyPlaylistName }
        let id = Self.newID()
        try db.write { db in
            try db.execute(sql: "INSERT INTO playlist (id, name, created_at) VALUES (?, ?, ?)",
                           arguments: [id, trimmed, Self.likeStamp(date)])
        }
        return id
    }

    /// Переименовать; имя без пробелов по краям. Пустое — emptyPlaylistName, нет плейлиста — playlistNotFound.
    public func renamePlaylist(id: String, to name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw LibraryError.emptyPlaylistName }
        try db.write { db in
            try db.execute(sql: "UPDATE playlist SET name = ? WHERE id = ?", arguments: [trimmed, id])
            guard db.changesCount > 0 else { throw LibraryError.playlistNotFound(id) }
        }
    }

    /// Удалить плейлист со строками; треки остаются в библиотеке. Ожидающие, лежавшие только в нём (и без лайка),
    /// удаляются и возвращаются — вызывающий останавливает их загрузку (решение 4).
    @discardableResult
    public func deletePlaylist(id: String) throws -> [PendingTrack] {
        try db.write { db in
            let trackIDs = try String.fetchAll(db, sql: "SELECT track_id FROM playlist_item WHERE playlist_id = ?",
                                               arguments: [id])
            try db.execute(sql: "DELETE FROM playlist_item WHERE playlist_id = ?", arguments: [id])
            try db.execute(sql: "DELETE FROM playlist WHERE id = ?", arguments: [id])
            guard db.changesCount > 0 else { throw LibraryError.playlistNotFound(id) }
            return try trackIDs.compactMap { try Self.dropIfUnplaced(db, trackID: $0) }
        }
    }

    /// Убрать трек из плейлиста. Ожидающий, который больше нигде не лежит, удаляется и возвращается.
    /// Его там нет — nil, ничего не меняется.
    @discardableResult
    public func removeFromPlaylist(id: String, trackID: String) throws -> PendingTrack? {
        try db.write { db in
            try db.execute(sql: "DELETE FROM playlist_item WHERE playlist_id = ? AND track_id = ?",
                           arguments: [id, trackID])
            guard db.changesCount > 0 else { return nil }
            return try Self.dropIfUnplaced(db, trackID: trackID)
        }
    }

    /// Перетаскивание: трек встаёт между after и before (соседи в новом порядке; nil — край). Позиция — середина (§7.1);
    /// зазор исчерпан (середина двух соседних Double совпадает с одним из них) — плейлист перенумеровывается 1…n
    /// по прежнему порядку, и середина берётся заново.
    public func movePlaylistItem(playlistID: String, trackID: String, after: String?, before: String?) throws {
        try db.write { db in
            guard try Self.position(db, playlistID: playlistID, trackID: trackID) != nil else {
                throw LibraryError.trackNotFound(trackID)
            }
            var target = try Self.slot(db, playlistID: playlistID, after: after, before: before)
            if target == nil {
                try Self.renumber(db, playlistID: playlistID)
                target = try Self.slot(db, playlistID: playlistID, after: after, before: before)
            }
            guard let target else { throw LibraryError.corruptRow("playlist_item \(playlistID)") }
            try db.execute(sql: "UPDATE playlist_item SET position = ? WHERE playlist_id = ? AND track_id = ?",
                           arguments: [target, playlistID, trackID])
        }
    }

    // MARK: - Чтение

    /// Снимок списков.
    public func shelf() throws -> Shelf {
        try db.read { db in try Self.fetchShelf(db) }
    }

    /// Поток снимков: сразу текущий, потом после каждой транзакции, которая его меняет (лайк, плейлист, скачанный
    /// трек, удаление).
    public func observeShelf() -> AsyncThrowingStream<Shelf, Error> {
        let db = self.db
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let observation = ValueObservation.tracking { db in try LibraryStore.fetchShelf(db) }
                        .removeDuplicates()
                    for try await shelf in observation.values(in: db) {
                        continuation.yield(shelf)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: - SQL списков

    /// true — положен, false — уже был там. Лайк пишет отметку журнала `like` (G9).
    static func put(_ db: Database, trackID: String, in placement: Placement, stamp: String) throws -> Bool {
        switch placement {
        case .liked:
            try db.execute(sql: "UPDATE track SET liked_at = ? WHERE id = ? AND liked_at IS NULL",
                           arguments: [stamp, trackID])
            guard db.changesCount > 0 else { return false }
            try db.execute(sql: "INSERT INTO journal_mark (track_id, at, kind) VALUES (?, ?, 'like')",
                           arguments: [trackID, stamp])
            return true
        case .playlist(let id):
            guard try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM playlist WHERE id = ?)",
                                    arguments: [id]) == true else {
                throw LibraryError.playlistNotFound(id)
            }
            let last = try Double.fetchOne(db, sql: "SELECT MAX(position) FROM playlist_item WHERE playlist_id = ?",
                                           arguments: [id])
            try db.execute(sql: "INSERT OR IGNORE INTO playlist_item (playlist_id, track_id, position) VALUES (?, ?, ?)",
                           arguments: [id, trackID, between(last, nil)])
            return db.changesCount > 0
        }
    }

    /// Позиция между соседями (§7.1): середина; с краю — сосед ± 1; пустой плейлист — 1.
    static func between(_ before: Double?, _ after: Double?) -> Double {
        switch (before, after) {
        case let (b?, a?): (b + a) / 2
        case let (b?, nil): b + 1
        case let (nil, a?): a - 1
        case (nil, nil): 1
        }
    }

    static let pendingSelect = """
        SELECT t.id, t.title, t.duration_ms, t.artists,
               tp.provider, tp.provider_id, tp.artist_name, tp.album_title, tp.album_browse_id, tp.thumbnail_url,
               tp.fail_reason
        FROM track t JOIN track_pending tp ON tp.track_id = t.id
        """

    static func decodePending(_ row: Row) throws -> PendingTrack {
        let provider: Provider = try decode(row["provider"])
        let thumbnail: String? = row["thumbnail_url"]
        return PendingTrack(provider: provider, providerID: row["provider_id"], title: row["title"],
                            artistName: row["artist_name"], albumTitle: row["album_title"],
                            albumBrowseID: row["album_browse_id"], durationMs: row["duration_ms"],
                            thumbnailURL: thumbnail.flatMap { URL(string: $0) },
                            artists: artists(fromJSON: row["artists"]), failReason: row["fail_reason"])
    }

    static func pendingTrack(_ db: Database, trackID: String) throws -> PendingTrack? {
        try Row.fetchOne(db, sql: pendingSelect + " WHERE t.id = ?", arguments: [trackID]).map(decodePending)
    }

    static func savedTrackID(_ db: Database, provider: Provider, providerID: String) throws -> String? {
        try String.fetchOne(db, sql: "SELECT track_id FROM passport WHERE provider = ? AND provider_id = ? LIMIT 1",
                            arguments: [provider.rawValue, providerID])
    }

    static func pendingID(_ db: Database, provider: Provider, providerID: String) throws -> String? {
        try String.fetchOne(db, sql: "SELECT track_id FROM track_pending WHERE provider = ? AND provider_id = ?",
                            arguments: [provider.rawValue, providerID])
    }

    /// Ожидающая строка: `track` без исполнителя, альбома, обложки и файла (их напишет `commitVersion` скачанного),
    /// плюс то, что известно из поиска, — в `track_pending`.
    static func insertPending(_ db: Database, _ pending: PendingTrack, stamp: String) throws -> String {
        let id = newID()
        try db.execute(sql: """
            INSERT INTO track (id, title, artist_id, album_id, track_no, year, duration_ms, cover_id, liked_at,
                               status, loudness_lufs, peak_db, gain_db, created_at, artists)
            VALUES (?, ?, NULL, NULL, NULL, NULL, ?, NULL, NULL, 'pending', NULL, NULL, 0, ?, ?)
            """, arguments: [id, pending.title, pending.durationMs, stamp, artistsJSON(pending.artists)])
        try db.execute(sql: """
            INSERT INTO track_pending (track_id, provider, provider_id, artist_name, album_title, album_browse_id,
                                       thumbnail_url, fail_reason, requested_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, NULL, ?)
            """, arguments: [id, pending.provider.rawValue, pending.providerID, pending.artistName, pending.albumTitle,
                             pending.albumBrowseID, pending.thumbnailURL?.absoluteString, stamp])
        return id
    }

    /// Ожидающий вне «Мне нравится» и плейлистов удаляется и возвращается; скачанный или ещё где-то лежащий — nil.
    static func dropIfUnplaced(_ db: Database, trackID: String) throws -> PendingTrack? {
        guard let pending = try pendingTrack(db, trackID: trackID) else { return nil }
        let placed = try Bool.fetchOne(db, sql: """
            SELECT (SELECT liked_at FROM track WHERE id = ?) IS NOT NULL
                OR EXISTS (SELECT 1 FROM playlist_item WHERE track_id = ?)
            """, arguments: [trackID, trackID]) ?? true
        guard !placed else { return nil }
        try deletePending(db, trackID: trackID)
        return pending
    }

    static func position(_ db: Database, playlistID: String, trackID: String) throws -> Double? {
        try Double.fetchOne(db, sql: "SELECT position FROM playlist_item WHERE playlist_id = ? AND track_id = ?",
                            arguments: [playlistID, trackID])
    }

    /// Позиция между соседями; nil — между ними больше ничего не помещается. Соседа нет в плейлисте — trackNotFound.
    static func slot(_ db: Database, playlistID: String, after: String?, before: String?) throws -> Double? {
        func neighbour(_ id: String) throws -> Double {
            guard let found = try position(db, playlistID: playlistID, trackID: id) else {
                throw LibraryError.trackNotFound(id)
            }
            return found
        }
        let low = try after.map(neighbour)
        let high = try before.map(neighbour)
        let middle = between(low, high)
        if let low, middle <= low { return nil }
        if let high, middle >= high { return nil }
        return middle
    }

    /// Позиции 1…n в нынешнем порядке.
    static func renumber(_ db: Database, playlistID: String) throws {
        let ids = try String.fetchAll(db, sql: """
            SELECT track_id FROM playlist_item WHERE playlist_id = ? ORDER BY position, rowid
            """, arguments: [playlistID])
        for (index, id) in ids.enumerated() {
            try db.execute(sql: "UPDATE playlist_item SET position = ? WHERE playlist_id = ? AND track_id = ?",
                           arguments: [Double(index + 1), playlistID, id])
        }
    }

    /// Снимок: «Мне нравится» (новые лайки сверху), плейлисты (новые сверху) со строками по позициям.
    /// Скачанные строки — тем же запросом, что «Треки» (обложка, файл, исполнители); ожидающие — своим.
    /// Строка без файла и без ожидания (сбой прошлых версий) не показывается.
    static func fetchShelf(_ db: Database) throws -> Shelf {
        let savedSQL = trackSelect + """
             WHERE t.liked_at IS NOT NULL
                OR EXISTS (SELECT 1 FROM playlist_item pi WHERE pi.track_id = t.id)
            """
        var saved: [String: LibraryTrack] = [:]
        for row in try Row.fetchAll(db, sql: savedSQL) {
            let track = try libraryTrack(row)
            saved[track.id] = track
        }
        var pending: [String: PendingTrack] = [:]
        for row in try Row.fetchAll(db, sql: pendingSelect) {
            let id: String = row["id"]
            pending[id] = try decodePending(row)
        }
        let likedRows = try Row.fetchAll(db, sql: """
            SELECT id, liked_at FROM track WHERE liked_at IS NOT NULL ORDER BY liked_at DESC, rowid DESC
            """)
        var likedAt: [String: String] = [:]
        for row in likedRows {
            let id: String = row["id"]
            likedAt[id] = row["liked_at"]
        }
        func listed(_ id: String) -> ListedTrack? {
            if let track = saved[id] { return ListedTrack(id: id, content: .saved(track), likedAt: likedAt[id]) }
            if let waiting = pending[id] { return ListedTrack(id: id, content: .pending(waiting), likedAt: likedAt[id]) }
            return nil
        }
        let liked = likedRows.compactMap { row -> ListedTrack? in
            let id: String = row["id"]
            return listed(id)
        }
        var items: [String: [ListedTrack]] = [:]
        for row in try Row.fetchAll(db, sql: "SELECT playlist_id, track_id FROM playlist_item ORDER BY position, rowid") {
            let playlistID: String = row["playlist_id"]
            let trackID: String = row["track_id"]
            if let item = listed(trackID) { items[playlistID, default: []].append(item) }
        }
        let playlists = try Row.fetchAll(db, sql: """
            SELECT id, name, created_at FROM playlist ORDER BY created_at DESC, rowid DESC
            """).map { row in
            let id: String = row["id"]
            return PlaylistSummary(id: id, name: row["name"], createdAt: row["created_at"], items: items[id] ?? [])
        }
        return Shelf(liked: liked, playlists: playlists)
    }

    /// Строки ожидающего: его плейлисты и отметки (у закреплённого они уже перенесены), сам он.
    static func deletePending(_ db: Database, trackID: String) throws {
        for table in ["track_pending", "playlist_item", "journal_mark", "track_edit"] {
            try db.execute(sql: "DELETE FROM \(table) WHERE track_id = ?", arguments: [trackID])
        }
        try db.execute(sql: "DELETE FROM track WHERE id = ? AND status = 'pending'", arguments: [trackID])
    }
}
