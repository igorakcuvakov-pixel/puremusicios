import Foundation
import GRDB
import Core

/// Поиск по своей библиотеке (план 03, G7): FTS5 `track_fts` — название, исполнитель (с исполнителями по отдельности)
/// и альбом в нормализованном виде (нижний регистр, ё → е), каждое слово запроса — префикс: «звез сол» найдёт
/// «Звезда по имени Солнце». Только треки с текущим файлом.
extension LibraryStore {
    public func search(_ text: String, limit: Int = 100) throws -> LibraryMatches {
        guard let any = Self.ftsPattern(text, column: nil),
              let album = Self.ftsPattern(text, column: "album"),
              let artist = Self.ftsPattern(text, column: "artist") else { return .empty }
        return try db.read { db in
            LibraryMatches(tracks: try Self.matchTrackIDs(db, pattern: any, limit: limit),
                           albumTracks: try Self.matchTrackIDs(db, pattern: album, limit: limit),
                           artistTracks: try Self.matchTrackIDs(db, pattern: artist, limit: limit))
        }
    }

    /// Запрос FTS5: слова запроса (как их режет unicode61 — по не-буквам и не-цифрам), каждое — префикс в кавычках,
    /// все обязательны; column — только в этом столбце. Пусто (одни знаки) — nil.
    static func ftsPattern(_ text: String, column: String?) -> String? {
        let words = searchText(text).split { !$0.isLetter && !$0.isNumber }
        guard !words.isEmpty else { return nil }
        let prefix = column.map { "\($0) : " } ?? ""
        return words.map { "\(prefix)\"\($0)\"*" }.joined(separator: " AND ")
    }

    static func matchTrackIDs(_ db: Database, pattern: String, limit: Int) throws -> [String] {
        try String.fetchAll(db, sql: """
            SELECT track_fts.track_id FROM track_fts
            JOIN file_version fv ON fv.track_id = track_fts.track_id AND fv.is_current = 1
            WHERE track_fts MATCH ?
            ORDER BY rank
            LIMIT ?
            """, arguments: [pattern, limit])
    }

    /// Столбец исполнителя в FTS: строка исполнителя и имена из списка, которых в ней нет («Кино» и «Виктор Цой»).
    static func ftsArtist(_ name: String?, credits: [ArtistCredit]) -> String {
        let base = searchText(name)
        let extra = credits.map { searchText($0.name) }.filter { !$0.isEmpty && !base.contains($0) }
        return ([base] + extra).filter { !$0.isEmpty }.joined(separator: " ")
    }
}
