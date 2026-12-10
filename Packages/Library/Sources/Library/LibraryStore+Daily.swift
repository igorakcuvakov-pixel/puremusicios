import Foundation
import GRDB
import Core

/// «Плейлист дня» (план 22): строки дня в `daily_mix` (v13) и ведомость журнала для подбора. Хранятся два дня —
/// последний сохранённый и последний перед ним («вчера», чтобы не повторяться назавтра).
extension LibraryStore {
    /// Строки дня по порядку; nil — в этот день не собирался. Трек — живой из библиотеки (по id, а у нового — по ключу
    /// источника, если его с тех пор сохранили); удалённый трек — поток того же источника; свой файл или миксап без
    /// трека выпадают — их не сыграть.
    public func dailyMix(day: String) throws -> StoredDailyMix? {
        try db.read { db in try Self.fetchDailyMix(db, day: day) }
    }

    /// Последний собранный день раньше day («вчера»); nil — такого нет.
    public func dailyMix(before day: String) throws -> StoredDailyMix? {
        try db.read { db in
            guard let previous = try String.fetchOne(db, sql: "SELECT MAX(day) FROM daily_mix WHERE day < ?",
                                                     arguments: [day]) else { return nil }
            return try Self.fetchDailyMix(db, day: previous)
        }
    }

    /// Строки дня целиком заменяются этими; дни раньше последнего перед ним удаляются.
    public func saveDailyMix(day: String, records: [DailyRecord], at date: Date = .now) throws {
        try db.write { db in
            try db.execute(sql: "DELETE FROM daily_mix WHERE day = ?", arguments: [day])
            for (position, record) in records.enumerated() {
                try db.execute(sql: """
                    INSERT INTO daily_mix (day, position, kind, track_id, source_key, title, artist, album, artwork_url,
                                           duration_seconds, album_browse_id, artists, created_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """, arguments: [day, position, record.kind, record.trackID, record.sourceKey, record.title,
                                     record.artist, record.album, record.artworkURL?.absoluteString,
                                     record.durationSeconds, record.albumBrowseID, Self.artistsJSON(record.artists),
                                     date.timeIntervalSince1970])
            }
            let keep = try String.fetchOne(db, sql: "SELECT MAX(day) FROM daily_mix WHERE day < ?", arguments: [day])
            try db.execute(sql: "DELETE FROM daily_mix WHERE day < ?", arguments: [keep ?? day])
        }
    }

    /// Журнал по трекам и потокам: прослушивания, дослушанные, пропущенные, последнее. Поток, который потом сохранили,
    /// и его трек — одна строка (ключ источника по паспорту).
    public func journalTallies() throws -> [JournalTally] {
        try db.read { db in
            // Голые столбцы при MAX() берутся из строки с этим максимумом (SQLite): снимок — последний.
            let rows = try Row.fetchAll(db, sql: """
                SELECT COALESCE(p.provider || ':' || p.provider_id, pl.stream_id) AS item_key,
                       pl.title, pl.artist, COUNT(*) AS plays,
                       SUM(pl.end_reason = 'finished') AS finished, SUM(pl.end_reason = 'skipped') AS skipped,
                       MAX(pl.started_at) AS last_played
                FROM plays pl LEFT JOIN passport p ON p.track_id = pl.track_id
                GROUP BY item_key
                ORDER BY last_played DESC
                """)
            var saved: [String: String] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT track_id, provider || ':' || provider_id AS item_key FROM passport") {
                let key: String = row["item_key"]
                saved[key] = row["track_id"]
            }
            return rows.compactMap { row -> JournalTally? in
                guard let key: String = row["item_key"], let last = Self.playDate(row["last_played"]) else { return nil }
                return JournalTally(trackID: saved[key], key: key, title: row["title"], artist: row["artist"],
                                    plays: row["plays"], finished: row["finished"], skipped: row["skipped"],
                                    lastPlayedAt: last)
            }
        }
    }

    // MARK: - SQL дня

    static func fetchDailyMix(_ db: Database, day: String) throws -> StoredDailyMix? {
        let rows = try Row.fetchAll(db, sql: "SELECT * FROM daily_mix WHERE day = ? ORDER BY position", arguments: [day])
        guard let first = rows.first else { return nil }
        let records = rows.map { row -> DailyRecord in
            let artwork: String? = row["artwork_url"]
            return DailyRecord(kind: row["kind"], trackID: row["track_id"], sourceKey: row["source_key"],
                               title: row["title"], artist: row["artist"], album: row["album"],
                               artworkURL: artwork.flatMap(URL.init(string:)), durationSeconds: row["duration_seconds"],
                               albumBrowseID: row["album_browse_id"], artists: artists(fromJSON: row["artists"]))
        }
        var saved: [String: String] = [:]
        for row in try Row.fetchAll(db, sql: "SELECT track_id, provider || ':' || provider_id AS item_key FROM passport") {
            let key: String = row["item_key"]
            saved[key] = row["track_id"]
        }
        let ids = records.flatMap { [$0.trackID, saved[$0.sourceKey]].compactMap { $0 } }
        let tracks = try fetchTracks(db, ids: ids)
        let entries = records.compactMap { record -> DailyEntry? in
            let track = record.trackID.flatMap { tracks[$0] } ?? saved[record.sourceKey].flatMap { tracks[$0] }
            if track == nil {
                let provider = record.sourceKey.split(separator: ":", maxSplits: 1).first.map(String.init)
                guard let provider, let known = Provider(rawValue: provider), known != .fileImport, known != .mashup
                else { return nil }
            }
            return DailyEntry(record: record, track: track)
        }
        let created: Double = first["created_at"]
        return StoredDailyMix(day: day, createdAt: Date(timeIntervalSince1970: created), entries: entries)
    }

    /// `plays.started_at` (ISO-8601 UTC с миллисекундами) → дата.
    static func playDate(_ stamp: String?) -> Date? {
        guard let stamp else { return nil }
        return try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(stamp)
    }
}
