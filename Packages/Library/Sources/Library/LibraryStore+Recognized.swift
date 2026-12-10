import Foundation
import GRDB

/// «Распознанное» (поток shazam, схема v14): история песен, узнанных с микрофона. Свежие сверху; удаляется по строке.
extension LibraryStore {
    @discardableResult
    public func addRecognized(_ song: NewRecognizedSong, at date: Date = .now) throws -> RecognizedSong {
        try db.write { db in
            try db.execute(sql: """
                INSERT INTO recognized_song (recognized_at, title, artist, album, cover_url, isrc, apple_music_url,
                  shazam_key, item_id) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, arguments: [date.timeIntervalSince1970, song.title, song.artist, song.album,
                                 song.coverURL?.absoluteString, song.isrc, song.appleMusicURL?.absoluteString,
                                 song.shazamKey, song.itemID])
            return RecognizedSong(id: db.lastInsertedRowID, recognizedAt: date, title: song.title, artist: song.artist,
                                  album: song.album, coverURL: song.coverURL, isrc: song.isrc,
                                  appleMusicURL: song.appleMusicURL, shazamKey: song.shazamKey, itemID: song.itemID)
        }
    }

    /// Свежие сверху (при равном времени — позже добавленные).
    public func recognizedSongs(limit: Int = 500) throws -> [RecognizedSong] {
        try db.read { db in try Self.fetchRecognized(db, limit: limit) }
    }

    /// Поток «Распознанного»: сразу текущее, потом после каждой транзакции, которая его меняет.
    public func observeRecognized(limit: Int = 500) -> AsyncThrowingStream<[RecognizedSong], Error> {
        let db = self.db
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let observation = ValueObservation.tracking { db in try LibraryStore.fetchRecognized(db, limit: limit) }
                        .removeDuplicates()
                    for try await songs in observation.values(in: db) {
                        continuation.yield(songs)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Нашлась строка YouTube Music (или поиск сказал «нет» — nil).
    public func setRecognizedItem(id: Int64, itemID: String?) throws {
        try db.write { db in
            try db.execute(sql: "UPDATE recognized_song SET item_id = ? WHERE id = ?", arguments: [itemID, id])
        }
    }

    /// Обложка нашлась позже (у сервиса её не было — открытый каталог).
    public func setRecognizedCover(id: Int64, url: URL) throws {
        try db.write { db in
            try db.execute(sql: "UPDATE recognized_song SET cover_url = ? WHERE id = ?",
                           arguments: [url.absoluteString, id])
        }
    }

    public func deleteRecognized(id: Int64) throws {
        try db.write { db in
            try db.execute(sql: "DELETE FROM recognized_song WHERE id = ?", arguments: [id])
        }
    }

    static func fetchRecognized(_ db: Database, limit: Int) throws -> [RecognizedSong] {
        try Row.fetchAll(db, sql: "SELECT * FROM recognized_song ORDER BY recognized_at DESC, id DESC LIMIT ?",
                         arguments: [limit]).map { row in
            let cover: String? = row["cover_url"]
            let apple: String? = row["apple_music_url"]
            return RecognizedSong(id: row["id"], recognizedAt: Date(timeIntervalSince1970: row["recognized_at"]),
                                  title: row["title"], artist: row["artist"], album: row["album"],
                                  coverURL: cover.flatMap(URL.init(string:)), isrc: row["isrc"],
                                  appleMusicURL: apple.flatMap(URL.init(string:)), shazamKey: row["shazam_key"],
                                  itemID: row["item_id"])
        }
    }
}
