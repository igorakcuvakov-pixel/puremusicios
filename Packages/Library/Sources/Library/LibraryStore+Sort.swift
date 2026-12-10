import Foundation
import GRDB
import Core

/// Сортировка и фильтры «Треков» и «Альбомов» в SQL (план 27): одним запросом — сортировка, фильтры и поиск FTS.
/// Строки сравниваются `COLLATE plastinka_ru` (`LibraryCollation`); ничьи — по названию (А → Я), потом по id;
/// нет значения (исполнителя, года, анализа, прослушиваний) — в конце при любом направлении.
/// Журнал и анализ читаются, только если они нужны запросу: наблюдение без них не перечитывается на каждое
/// прослушивание.
extension LibraryStore {
    /// Треки библиотеки по запросу.
    public func sortedTracks(_ query: TrackQuery) throws -> [SortedTrack] {
        try db.read { db in try Self.fetchSortedTracks(db, query) }
    }

    /// Поток: сразу текущий список, потом после каждой транзакции, которая его меняет.
    public func observeSortedTracks(_ query: TrackQuery) -> AsyncThrowingStream<[SortedTrack], Error> {
        observe { db in try LibraryStore.fetchSortedTracks(db, query) }
    }

    /// Альбомы со скачанной музыкой (план 26: без подкастов) в выбранном порядке.
    public func sortedAlbums(_ sort: SortChoice<AlbumSortKey>) throws -> [LibraryAlbum] {
        try db.read { db in try Self.fetchSortedAlbums(db, sort) }
    }

    public func observeSortedAlbums(_ sort: SortChoice<AlbumSortKey>) -> AsyncThrowingStream<[LibraryAlbum], Error> {
        observe { db in try LibraryStore.fetchSortedAlbums(db, sort) }
    }

    /// Сколько скачанной музыки (план 26: подкасты не анализируются) с темпом и с тональностью.
    public func analysisCoverage() throws -> AnalysisCoverage {
        try db.read { db in try Self.fetchAnalysisCoverage(db) }
    }

    public func observeAnalysisCoverage() -> AsyncThrowingStream<AnalysisCoverage, Error> {
        observe { db in try LibraryStore.fetchAnalysisCoverage(db) }
    }

    /// Прослушивания каждого трека библиотеки (скачанного — по id и по источнику, ожидающего — по источнику) —
    /// для «Исполнителей» и «Плейлистов». Треки без прослушиваний — тоже (0, nil).
    public func trackPlays() throws -> [String: TrackPlays] {
        try db.read { db in try Self.fetchTrackPlays(db) }
    }

    public func observeTrackPlays() -> AsyncThrowingStream<[String: TrackPlays], Error> {
        observe { db in try LibraryStore.fetchTrackPlays(db) }
    }

    /// «Сохранить этот порядок»: позиции плейлиста 1…n в порядке trackIDs. Строки плейлиста, которых в trackIDs нет
    /// (добавили, пока экран был открыт), встают следом в прежнем порядке; повтор id не считается.
    /// Нет плейлиста — playlistNotFound; id не из этого плейлиста — trackNotFound, порядок не меняется.
    public func setPlaylistOrder(playlistID: String, trackIDs: [String]) throws {
        try db.write { db in
            guard try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM playlist WHERE id = ?)",
                                    arguments: [playlistID]) == true else {
                throw LibraryError.playlistNotFound(playlistID)
            }
            let current = try String.fetchAll(db, sql: """
                SELECT track_id FROM playlist_item WHERE playlist_id = ? ORDER BY position, rowid
                """, arguments: [playlistID])
            let members = Set(current)
            var seen = Set<String>()
            var order: [String] = []
            for id in trackIDs where seen.insert(id).inserted {
                guard members.contains(id) else { throw LibraryError.trackNotFound(id) }
                order.append(id)
            }
            order += current.filter { !seen.contains($0) }
            for (index, id) in order.enumerated() {
                try db.execute(sql: "UPDATE playlist_item SET position = ? WHERE playlist_id = ? AND track_id = ?",
                               arguments: [Double(index + 1), playlistID, id])
            }
        }
    }

    /// Дата журнала (ISO-8601 UTC с миллисекундами или без них) — для подписи «слушал вчера».
    public static func journalDate(_ text: String) -> Date? {
        statsDate(text)
    }

    /// Наблюдение без повторов одинаковых значений.
    func observe<Value: Equatable & Sendable>(
        _ fetch: @escaping @Sendable (Database) throws -> Value
    ) -> AsyncThrowingStream<Value, Error> {
        let db = self.db
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let observation = ValueObservation.tracking(fetch).removeDuplicates()
                    for try await value in observation.values(in: db) {
                        continuation.yield(value)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: - SQL треков

    /// Засчитанное прослушивание (как в «Итогах»): дослушано или ≥ 30 с.
    static let listenCondition = "(end_reason = 'finished' OR played_seconds >= 30)"

    /// Прослушивания трека по id и строки потока того же источника (трек удаляли и скачали снова, слушал потоком
    /// до сохранения). Строки с track_id считаются только в первой части — без двойного счёта.
    static let playsJoin = """
        LEFT JOIN (SELECT track_id AS id, SUM\(listenCondition) AS listens, MAX(started_at) AS last_played
                   FROM plays WHERE track_id IS NOT NULL GROUP BY track_id) pt ON pt.id = t.id
        LEFT JOIN (SELECT stream_id AS id, SUM\(listenCondition) AS listens, MAX(started_at) AS last_played
                   FROM plays WHERE track_id IS NULL AND stream_id IS NOT NULL GROUP BY stream_id) ps
          ON ps.id = p.provider || ':' || p.provider_id
        """

    static let listensExpression = "(COALESCE(pt.listens, 0) + COALESCE(ps.listens, 0))"
    static let lastPlayedExpression = "NULLIF(MAX(COALESCE(pt.last_played, ''), COALESCE(ps.last_played, '')), '')"

    /// Темп с поправкой пользователя (`effectiveTempo`).
    static let tempoExpression = """
        (CASE ta.user_tempo_fix WHEN 'x2' THEN ta.tempo_bpm * 2 WHEN 'half' THEN ta.tempo_bpm / 2 \
        ELSE ta.tempo_bpm END)
        """

    /// Место по Камелоту: 1A → 0, 1B → 1, 2A → 2 … 12B → 23 (номер — как `MusicalKey.camelot`); нет — NULL.
    static let camelotExpression = """
        (CASE WHEN ta.key_pc IS NULL OR ta.key_mode NOT IN ('major', 'minor') THEN NULL ELSE \
        ((((((ta.key_pc % 12) + 12 + CASE ta.key_mode WHEN 'minor' THEN 3 ELSE 0 END) % 12) * 7 + 7) % 12) * 2 \
        + CASE ta.key_mode WHEN 'major' THEN 1 ELSE 0 END) END)
        """

    /// Запрос «Треков»: SQL, аргументы и что он читает. nil — в поиске одни знаки: слов нет, найти нечего.
    struct SortedTracksSQL {
        var sql: String
        var arguments: StatementArguments
        var readsPlays: Bool
        var readsAnalysis: Bool
    }

    static func sortedTracksSQL(_ query: TrackQuery) -> SortedTracksSQL? {
        let key = query.sort.key
        let readsPlays = key == .mostPlayed || key == .recentlyPlayed || query.filters.contains(.unplayed)
        let readsAnalysis = key.needsAnalysis
        var values: [String] = []
        var conditions: [String] = []
        if let kind = query.kind {
            conditions.append("t.kind = ?")
            values.append(kind.rawValue)
        }
        if query.filters.contains(.liked) { conditions.append("t.liked_at IS NOT NULL") }
        if query.filters.contains(.noCover) { conditions.append("COALESCE(t.cover_id, al.cover_id) IS NULL") }
        if query.filters.contains(.unplayed) { conditions.append("\(listensExpression) = 0") }
        if query.isSearching {
            guard let pattern = ftsPattern(query.search, column: nil) else { return nil }
            conditions.append("t.id IN (SELECT track_id FROM track_fts WHERE track_fts MATCH ?)")
            values.append(pattern)
        }
        var extra = ""
        if readsPlays { extra += ", \(listensExpression) AS sort_listens, \(lastPlayedExpression) AS sort_last_played" }
        if readsAnalysis {
            extra += ", \(tempoExpression) AS sort_tempo, ta.key_pc AS sort_key_pc, ta.key_mode AS sort_key_mode"
        }
        let sql = """
            SELECT t.id, t.title, t.duration_ms, t.gain_db, t.peak_db, t.created_at, t.album_id, t.artists,
                   \(podcastColumns),
                   a.name AS artist_name, al.title AS album_title,
                   p.provider, p.provider_id,
                   fv.rel_path, fv.codec, fv.kbps, fv.size_bytes,
                   c.sha256 AS cover_sha256, c.tint_hex AS cover_tint\(extra)
            FROM track t
            JOIN file_version fv ON fv.track_id = t.id AND fv.is_current = 1
            JOIN passport p ON p.track_id = t.id
            LEFT JOIN artist a ON a.id = t.artist_id
            LEFT JOIN album al ON al.id = t.album_id
            LEFT JOIN cover c ON c.id = COALESCE(t.cover_id, al.cover_id)
            \(readsAnalysis ? "LEFT JOIN track_analysis ta ON ta.file_version_id = fv.id" : "")
            \(readsPlays ? playsJoin : "")
            \(conditions.isEmpty ? "" : "WHERE " + conditions.joined(separator: " AND "))
            ORDER BY \(trackOrder(query.sort))
            """
        return SortedTracksSQL(sql: sql, arguments: StatementArguments(values), readsPlays: readsPlays,
                               readsAnalysis: readsAnalysis)
    }

    static func fetchSortedTracks(_ db: Database, _ query: TrackQuery) throws -> [SortedTrack] {
        guard let request = sortedTracksSQL(query) else { return [] }
        return try Row.fetchAll(db, sql: request.sql, arguments: request.arguments).map { row in
            var sorted = SortedTrack(track: try libraryTrack(row))
            if request.readsPlays {
                sorted.listens = row["sort_listens"]
                sorted.lastPlayedAt = row["sort_last_played"]
            }
            if request.readsAnalysis {
                sorted.tempoBPM = row["sort_tempo"]
                let mode: String? = row["sort_key_mode"]
                if let pitch: Int = row["sort_key_pc"], let mode, mode == "major" || mode == "minor" {
                    sorted.keyPitchClass = ((pitch % 12) + 12) % 12
                    sorted.keyMinor = mode == "minor"
                }
            }
            return sorted
        }
    }

    /// ORDER BY треков. Ничьи — название А → Я, потом id; «Дата добавления» — дата, потом порядок вставки.
    static func trackOrder(_ sort: SortChoice<TrackSortKey>) -> String {
        let direction = sort.ascending ? "ASC" : "DESC"
        let title = "t.title COLLATE \(LibraryCollation.name)"
        let ties = "\(title) ASC, t.id ASC"
        switch sort.key {
        case .dateAdded: return "t.created_at \(direction), t.rowid \(direction)"
        case .title: return "\(title) \(direction), t.id ASC"
        case .artist: return lastWhenMissing("a.sort_name COLLATE \(LibraryCollation.name)", direction, ties)
        case .album: return lastWhenMissing("al.title COLLATE \(LibraryCollation.name)", direction, ties)
        case .duration: return "t.duration_ms \(direction), \(ties)"
        case .mostPlayed: return "sort_listens \(direction), \(ties)"
        case .recentlyPlayed: return lastWhenMissing("sort_last_played", direction, ties)
        case .tempo: return lastWhenMissing("sort_tempo", direction, ties)
        case .key: return lastWhenMissing(camelotExpression, direction, ties)
        }
    }

    /// «Нет значения — в конце» при любом направлении.
    static func lastWhenMissing(_ expression: String, _ direction: String, _ ties: String) -> String {
        "(\(expression)) IS NULL ASC, \(expression) \(direction), \(ties)"
    }

    static func fetchAnalysisCoverage(_ db: Database) throws -> AnalysisCoverage {
        let row = try Row.fetchOne(db, sql: """
            SELECT COUNT(*) AS total, COUNT(ta.tempo_bpm) AS tempo,
                   SUM(ta.key_pc IS NOT NULL AND ta.key_mode IN ('major', 'minor')) AS keyed
            FROM track t
            JOIN file_version fv ON fv.track_id = t.id AND fv.is_current = 1
            JOIN passport p ON p.track_id = t.id
            LEFT JOIN track_analysis ta ON ta.file_version_id = fv.id
            WHERE t.kind = 'music'
            """)
        return AnalysisCoverage(total: row?["total"] ?? 0, withTempo: row?["tempo"] ?? 0, withKey: row?["keyed"] ?? 0)
    }

    /// Скачанные — прослушивания по id и потоком того же источника (паспорт); ожидающие — потоком их источника.
    static func fetchTrackPlays(_ db: Database) throws -> [String: TrackPlays] {
        var plays: [String: TrackPlays] = [:]
        let rows = try Row.fetchAll(db, sql: """
            SELECT t.id, \(listensExpression) AS listens, \(lastPlayedExpression) AS last_played
            FROM track t
            JOIN passport p ON p.track_id = t.id
            \(playsJoin)
            UNION ALL
            SELECT t.id, COALESCE(ps.listens, 0), ps.last_played
            FROM track t
            JOIN track_pending tp ON tp.track_id = t.id
            LEFT JOIN (SELECT stream_id AS id, SUM\(listenCondition) AS listens, MAX(started_at) AS last_played
                       FROM plays WHERE track_id IS NULL AND stream_id IS NOT NULL GROUP BY stream_id) ps
              ON ps.id = tp.provider || ':' || tp.provider_id
            """)
        for row in rows {
            plays[row["id"]] = TrackPlays(listens: row["listens"], lastPlayedAt: row["last_played"])
        }
        return plays
    }

    // MARK: - SQL альбомов

    static func fetchSortedAlbums(_ db: Database, _ sort: SortChoice<AlbumSortKey>) throws -> [LibraryAlbum] {
        try Row.fetchAll(db, sql: """
            SELECT al.id, al.title, al.year, al.browse_id, a.name AS artist_name, a.sort_name AS artist_sort,
                   c.sha256 AS cover_sha256, c.tint_hex AS cover_tint,
                   COUNT(t.id) AS track_count, SUM(t.duration_ms) AS total_ms, MAX(t.created_at) AS last_added,
                   MAX(t.rowid) AS last_rowid
            FROM album al
            JOIN track t ON t.album_id = al.id
            JOIN file_version fv ON fv.track_id = t.id AND fv.is_current = 1
            LEFT JOIN artist a ON a.id = al.artist_id
            LEFT JOIN cover c ON c.id = al.cover_id
            WHERE t.kind = 'music'
            GROUP BY al.id
            ORDER BY \(albumOrder(sort))
            """).map { row in
            LibraryAlbum(id: row["id"], title: row["title"], artistName: row["artist_name"], year: row["year"],
                         browseID: row["browse_id"], coverSHA256: row["cover_sha256"], coverTintHex: row["cover_tint"],
                         trackCount: row["track_count"], totalDurationMs: row["total_ms"], lastAddedAt: row["last_added"])
        }
    }

    /// ORDER BY альбомов. Ничьи — название А → Я, потом id.
    static func albumOrder(_ sort: SortChoice<AlbumSortKey>) -> String {
        let direction = sort.ascending ? "ASC" : "DESC"
        let title = "al.title COLLATE \(LibraryCollation.name)"
        let ties = "\(title) ASC, al.id ASC"
        switch sort.key {
        case .dateAdded: return "last_added \(direction), last_rowid \(direction)"
        case .title: return "\(title) \(direction), al.id ASC"
        case .artist: return lastWhenMissing("artist_sort COLLATE \(LibraryCollation.name)", direction, ties)
        case .year: return lastWhenMissing("al.year", direction, ties)
        case .trackCount: return "track_count \(direction), \(ties)"
        }
    }
}
