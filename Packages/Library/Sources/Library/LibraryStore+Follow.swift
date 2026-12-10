import Foundation
import GRDB

/// «Следить за артистами» (план 20, схема v11): отслеживаемые исполнители и увиденные у них релизы.
extension LibraryStore {
    // MARK: - Подписки

    /// Следить. Идемпотентно: тот же канал — та же строка; имя без канала (из Яндекса) получает канал; по имени, когда
    /// исполнитель с таким именем уже отслеживается, — без новой строки.
    @discardableResult
    public func follow(browseID: String?, name: String, at date: Date = .now) throws -> FollowedArtist {
        let key = Self.followKey(name)
        return try db.write { db in
            if let browseID {
                if let row = try Row.fetchOne(db, sql: "SELECT * FROM followed_artist WHERE browse_id = ?",
                                              arguments: [browseID]) {
                    return Self.decodeFollowed(row)
                }
                if let id = try Int64.fetchOne(db, sql: """
                    SELECT id FROM followed_artist WHERE browse_id IS NULL AND name_key = ? ORDER BY id LIMIT 1
                    """, arguments: [key]) {
                    try db.execute(sql: "UPDATE followed_artist SET browse_id = ?, name = ? WHERE id = ?",
                                   arguments: [browseID, name, id])
                    return try Self.followed(db, id: id)
                }
            } else if let row = try Row.fetchOne(db, sql: "SELECT * FROM followed_artist WHERE name_key = ? ORDER BY id",
                                                 arguments: [key]) {
                return Self.decodeFollowed(row)
            }
            try db.execute(sql: """
                INSERT INTO followed_artist (browse_id, name, name_key, followed_at) VALUES (?, ?, ?, ?)
                """, arguments: [browseID, name, key, date.timeIntervalSince1970])
            return try Self.followed(db, id: db.lastInsertedRowID)
        }
    }

    /// «Следить за всеми» (исполнители из Яндекса): по именам, уже отслеживаемые не дублируются. Сколько добавлено.
    @discardableResult
    public func followAll(names: [String], at date: Date = .now) throws -> Int {
        try db.write { db in
            var added = 0
            for name in names {
                let key = Self.followKey(name)
                guard !key.isEmpty else { continue }
                let exists = try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM followed_artist WHERE name_key = ?)",
                                               arguments: [key]) ?? false
                if exists { continue }
                try db.execute(sql: """
                    INSERT INTO followed_artist (browse_id, name, name_key, followed_at) VALUES (NULL, ?, ?, ?)
                    """, arguments: [name, key, date.timeIntervalSince1970])
                added += 1
            }
            return added
        }
    }

    /// «Не следить»: релизы исполнителя уходят с полки вместе с ним (каскад).
    public func unfollow(id: Int64) throws {
        try db.write { db in
            try db.execute(sql: "DELETE FROM followed_artist WHERE id = ?", arguments: [id])
        }
    }

    /// Отслеживаемые по имени (алфавит без регистра).
    public func followedArtists() throws -> [FollowedArtist] {
        try db.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM followed_artist ORDER BY name_key, id").map(Self.decodeFollowed)
        }
    }

    /// Канал найден поиском по имени. Этот канал уже отслеживается другой строкой — строка по имени сливается с ней
    /// (её релизов ещё нет: канал не был известен). Возвращает строку, которая осталась.
    @discardableResult
    public func resolveFollowed(id: Int64, browseID: String, name: String) throws -> FollowedArtist {
        try db.write { db in
            if let other = try Int64.fetchOne(db, sql: "SELECT id FROM followed_artist WHERE browse_id = ? AND id != ?",
                                              arguments: [browseID, id]) {
                try db.execute(sql: "DELETE FROM followed_artist WHERE id = ?", arguments: [id])
                return try Self.followed(db, id: other)
            }
            try db.execute(sql: "UPDATE followed_artist SET browse_id = ?, name = ? WHERE id = ?",
                           arguments: [browseID, name, id])
            return try Self.followed(db, id: id)
        }
    }

    // MARK: - Релизы

    /// Уже виденные релизы исполнителя (MPREb_…).
    public func seenReleaseIDs(artistID: Int64) throws -> Set<String> {
        try db.read { db in
            Set(try String.fetchAll(db, sql: "SELECT browse_id FROM artist_release WHERE artist_id = ?",
                                    arguments: [artistID]))
        }
    }

    /// Удачная проверка: невиданные релизы записаны (виденные не трогаются), время проверки — `date`, ошибка снята.
    /// Исполнителя уже не отслеживают (сняли посреди проверки) — ничего не пишется.
    public func recordCheck(artistID: Int64, releases: [ReleaseRecord], at date: Date = .now) throws {
        try db.write { db in
            guard try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM followed_artist WHERE id = ?)",
                                    arguments: [artistID]) == true else { return }
            for release in releases {
                try db.execute(sql: """
                    INSERT OR IGNORE INTO artist_release (artist_id, browse_id, title, artist, kind, year,
                      thumbnail_url, release_date, first_seen_at, is_new, notified)
                      VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """, arguments: [artistID, release.browseID, release.title, release.artist, release.kind,
                                     release.year, release.thumbnailURL?.absoluteString, release.releaseDate,
                                     date.timeIntervalSince1970, release.isNew, release.quiet || !release.isNew])
            }
            try db.execute(sql: "UPDATE followed_artist SET checked_at = ?, check_error = NULL WHERE id = ?",
                           arguments: [date.timeIntervalSince1970, artistID])
        }
    }

    /// Проверка не вышла: причина записана, время проверки НЕ сдвигается — следующий запуск попробует снова.
    public func recordCheckFailure(artistID: Int64, message: String) throws {
        try db.write { db in
            try db.execute(sql: "UPDATE followed_artist SET check_error = ? WHERE id = ?", arguments: [message, artistID])
        }
    }

    /// Полка «Новые релизы»: новые релизы отслеживаемых, замеченные не раньше `now − maxAge`, свежие первыми.
    /// Один релиз у двух отслеживаемых (совместный) — одной строкой.
    public func shelfReleases(now: Date = .now, limit: Int = 30,
                              maxAge: TimeInterval = 90 * 24 * 3600) throws -> [ShelfRelease] {
        try db.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT r.*, a.name AS followed_name FROM artist_release r JOIN followed_artist a ON a.id = r.artist_id
                WHERE r.is_new = 1 AND r.first_seen_at >= ?
                ORDER BY r.first_seen_at DESC, COALESCE(r.release_date, '') DESC, r.year DESC, r.rowid
                """, arguments: [now.timeIntervalSince1970 - maxAge])
            var seen: Set<String> = []
            var result: [ShelfRelease] = []
            for row in rows {
                let release = Self.decodeShelf(row)
                guard seen.insert(release.browseID).inserted else { continue }
                result.append(release)
                if result.count == limit { break }
            }
            return result
        }
    }

    /// Релиз открыт (тап по полке или уведомлению): метка «новое» снимается.
    public func markReleaseOpened(browseID: String) throws {
        try db.write { db in
            try db.execute(sql: "UPDATE artist_release SET opened = 1 WHERE browse_id = ?", arguments: [browseID])
        }
    }

    /// Уведомление о релизах показано: второй раз о них не сообщаем.
    public func markReleasesNotified(browseIDs: [String]) throws {
        guard !browseIDs.isEmpty else { return }
        try db.write { db in
            for id in browseIDs {
                try db.execute(sql: "UPDATE artist_release SET notified = 1 WHERE browse_id = ?", arguments: [id])
            }
        }
    }

    // MARK: - Разбор

    /// Ключ имени: регистр, ё/е, пунктуация и лишние пробелы не важны.
    public static func followKey(_ name: String) -> String {
        let lowered = name.lowercased().replacingOccurrences(of: "ё", with: "е")
        let kept = lowered.map { $0.isLetter || $0.isNumber ? $0 : " " }
        return String(kept).split(separator: " ").joined(separator: " ")
    }

    static func followed(_ db: Database, id: Int64) throws -> FollowedArtist {
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM followed_artist WHERE id = ?", arguments: [id]) else {
            throw DatabaseError(message: "followed_artist \(id) пропал")
        }
        return decodeFollowed(row)
    }

    static func decodeFollowed(_ row: Row) -> FollowedArtist {
        let checked: Double? = row["checked_at"]
        return FollowedArtist(id: row["id"], browseID: row["browse_id"], name: row["name"],
                              followedAt: Date(timeIntervalSince1970: row["followed_at"]),
                              checkedAt: checked.map(Date.init(timeIntervalSince1970:)), checkError: row["check_error"])
    }

    static func decodeShelf(_ row: Row) -> ShelfRelease {
        let artist: String? = row["artist"]
        let thumbnail: String? = row["thumbnail_url"]
        return ShelfRelease(browseID: row["browse_id"], title: row["title"], artist: artist ?? row["followed_name"],
                            kind: row["kind"], year: row["year"], thumbnailURL: thumbnail.flatMap(URL.init(string:)),
                            releaseDate: row["release_date"],
                            firstSeenAt: Date(timeIntervalSince1970: row["first_seen_at"]),
                            opened: row["opened"], notified: row["notified"])
    }
}
