import Foundation
import GRDB
import Core

/// Текст песни у трека (план 13): ответ LRCLIB хранится вместе с треком — офлайн он есть, удаление трека его убирает
/// (`delete`). «Нет текста» тоже хранится; сбой сети не хранится — его повторяют.
extension LibraryStore {
    /// Сохранённый текст трека; nil — LRCLIB ещё не спрашивали.
    public func lyrics(trackID: String) throws -> LyricsRecord? {
        try db.read { db in
            guard let row = try Row.fetchOne(db, sql: """
                SELECT lrclib_id, synced, plain, instrumental FROM track_lyrics WHERE track_id = ?
                """, arguments: [trackID]) else { return nil }
            return LyricsRecord(lrclibID: row["lrclib_id"], synced: row["synced"], plain: row["plain"],
                                instrumental: row["instrumental"])
        }
    }

    /// Записать или заменить текст трека одной транзакцией вместе со строкой поиска.
    /// Только у трека с текущим файлом: ожидающий (план 16) и неизвестный id — `LibraryError.trackNotFound`.
    public func saveLyrics(_ record: LyricsRecord, trackID: String, at now: Date = .now) throws {
        try db.write { db in
            let hasFile = try Bool.fetchOne(db, sql: """
                SELECT EXISTS (SELECT 1 FROM file_version WHERE track_id = ? AND is_current = 1)
                """, arguments: [trackID]) ?? false
            guard hasFile else { throw LibraryError.trackNotFound(trackID) }
            try db.execute(sql: """
                INSERT INTO track_lyrics (track_id, lrclib_id, synced, plain, instrumental, fetched_at)
                VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT(track_id) DO UPDATE SET lrclib_id = excluded.lrclib_id, synced = excluded.synced,
                  plain = excluded.plain, instrumental = excluded.instrumental, fetched_at = excluded.fetched_at
                """, arguments: [trackID, record.lrclibID, record.synced, record.plain, record.instrumental,
                                 Self.iso(now)])
            try db.execute(sql: "DELETE FROM lyrics_fts WHERE track_id = ?", arguments: [trackID])
            let text = Self.searchText(record.searchText)
            if !text.isEmpty {
                try db.execute(sql: "INSERT INTO lyrics_fts (track_id, text) VALUES (?, ?)", arguments: [trackID, text])
            }
        }
    }
}
