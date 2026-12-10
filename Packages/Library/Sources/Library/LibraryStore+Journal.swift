import Foundation
import GRDB
import Core

/// Журнал прослушиваний (план 03, G9): строка `plays` на каждое прослушивание — трек библиотеки или поток.
/// Строка пишется в начале (played 0, `stopped`) и уточняется по ходу и в конце: убитое приложение оставляет честное
/// «остановлено» с последним записанным временем. Удаление трека строки не теряет: они становятся строками потока
/// того же источника (`delete`).
extension LibraryStore {
    /// Начало прослушивания. Трек, которого уже нет (удалили между событиями), — `LibraryError.trackNotFound`.
    public func beginPlay(_ play: PlayStart) throws {
        try db.write { db in
            if let trackID = play.trackID,
               try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM track WHERE id = ?)", arguments: [trackID]) != true {
                throw LibraryError.trackNotFound(trackID)
            }
            // План 21: контекст, выход, файл или поток, пояс; перемоток пока 0, перехода нет.
            try db.execute(sql: """
                INSERT INTO plays (id, track_id, stream_id, title, artist, album, artwork_url, duration_seconds,
                                   started_at, played_seconds, end_reason, source,
                                   context, route, played_file, utc_offset, seek_count, beat_transition)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 0, ?, ?, ?, ?, ?, ?, 0, 0)
                """, arguments: [play.id, play.trackID, play.streamID, play.title, play.artist, play.album,
                                 play.artworkURL?.absoluteString, play.durationSeconds, Self.playStamp(play.startedAt),
                                 PlayEndReason.stopped.rawValue, play.source.rawValue,
                                 play.context?.rawValue, play.route?.rawValue, play.trackID != nil ? 1 : 0,
                                 play.utcOffset])
        }
    }

    /// План 21: ход прослушивания целиком — прослушано, причина, позиция конца, перемотки, переход по битам.
    /// Нет строки — ничего.
    public func updatePlay(_ progress: PlayProgress) throws {
        try db.write { db in
            try db.execute(sql: """
                UPDATE plays SET played_seconds = ?, end_reason = ?, end_position = ?, seek_count = ?, beat_transition = ?
                WHERE id = ?
                """, arguments: [max(0, progress.playedSeconds), progress.endReason.rawValue,
                                 progress.endPosition.map { max(0, $0) }, progress.seekCount,
                                 progress.beatTransition ? 1 : 0, progress.id])
        }
    }

    /// Сколько прослушано и чем кончилось (или «остановлено», пока идёт). Нет строки — ничего (трек удалили и с ним
    /// не связанное не трогаем).
    public func updatePlay(id: String, playedSeconds: Double, endReason: PlayEndReason) throws {
        try db.write { db in
            try db.execute(sql: "UPDATE plays SET played_seconds = ?, end_reason = ? WHERE id = ?",
                           arguments: [max(0, playedSeconds), endReason.rawValue, id])
        }
    }

    /// «Недавнее»: последнее звучавшее без повторов, свежее первым. Поток, который потом сохранили (тот же источник),
    /// — уже трек библиотеки. Поток своего файла (`import:` после удаления) не включить — его нет.
    public func recentPlays(limit: Int = 20) throws -> [RecentPlay] {
        try db.read { db in try Self.fetchRecentPlays(db, limit: limit) }
    }

    /// Поток «Недавнего»: сразу текущее, потом после каждой транзакции, которая его меняет.
    public func observeRecentPlays(limit: Int = 20) -> AsyncThrowingStream<[RecentPlay], Error> {
        let db = self.db
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let observation = ValueObservation.tracking { db in try LibraryStore.fetchRecentPlays(db, limit: limit) }
                        .removeDuplicates()
                    for try await recent in observation.values(in: db) {
                        continuation.yield(recent)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Всё, что звучало: ключи источников и снимки «название — исполнитель» (режим «Новое» «Моей волны»).
    public func journalHistory() throws -> JournalHistory {
        try db.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT DISTINCT COALESCE(pl.stream_id, p.provider || ':' || p.provider_id) AS item_key,
                       pl.title, pl.artist
                FROM plays pl
                LEFT JOIN passport p ON p.track_id = pl.track_id
                """)
            var keys = Set<String>()
            var songs: [(title: String, artist: String?)] = []
            for row in rows {
                if let key: String = row["item_key"] { keys.insert(key) }
                songs.append((row["title"], row["artist"]))
            }
            return JournalHistory(keys: keys, songs: songs)
        }
    }

    // MARK: - SQL журнала

    /// Время начала с миллисекундами: два прослушивания за одну секунду (быстрый «далее») различимы по порядку.
    static func playStamp(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }

    static func fetchRecentPlays(_ db: Database, limit: Int) throws -> [RecentPlay] {
        // Голые столбцы при единственном MAX() берутся из строки с этим максимумом (SQLite): снимок — последний.
        // Запас по числу групп: поток, ставший треком, и трек — одна плитка.
        let groups = try Row.fetchAll(db, sql: """
            SELECT COALESCE(track_id, stream_id) AS item_key, track_id, stream_id, title, artist, album, artwork_url,
                   duration_seconds, MAX(started_at) AS last_played
            FROM plays
            GROUP BY item_key
            ORDER BY last_played DESC
            LIMIT ?
            """, arguments: [limit * 2])
        var trackIDs: [String] = []
        for row in groups {
            if let id: String = row["track_id"] { trackIDs.append(id) }
        }
        // Поток, который потом сохранили: тот же источник по паспорту.
        var savedByKey: [String: String] = [:]
        for row in try Row.fetchAll(db, sql: "SELECT track_id, provider || ':' || provider_id AS item_key FROM passport") {
            let key: String = row["item_key"]
            savedByKey[key] = row["track_id"]
        }
        let streamKeys = groups.compactMap { row -> String? in row["stream_id"] }
        trackIDs += streamKeys.compactMap { savedByKey[$0] }
        let tracks = try fetchTracks(db, ids: trackIDs)

        var seen = Set<String>()
        var result: [RecentPlay] = []
        for row in groups where result.count < limit {
            let last: String = row["last_played"]
            let item: RecentPlay.Item
            if let id: String = row["track_id"] {
                guard let track = tracks[id] else { continue }
                item = .track(track)
            } else if let streamID: String = row["stream_id"] {
                if let id = savedByKey[streamID], let track = tracks[id] {
                    item = .track(track)
                } else {
                    guard !streamID.hasPrefix("\(Provider.fileImport.rawValue):") else { continue }
                    let artwork: String? = row["artwork_url"]
                    item = .stream(PlayedStream(id: streamID, title: row["title"], artist: row["artist"],
                                                album: row["album"], artworkURL: artwork.flatMap(URL.init(string:)),
                                                durationSeconds: row["duration_seconds"]))
                }
            } else {
                continue
            }
            let recent = RecentPlay(item: item, lastPlayedAt: last)
            guard seen.insert(recent.id).inserted else { continue }
            result.append(recent)
        }
        return result
    }

    /// Треки библиотеки (с текущим файлом) по id.
    static func fetchTracks(_ db: Database, ids: [String]) throws -> [String: LibraryTrack] {
        guard !ids.isEmpty else { return [:] }
        let unique = Array(Set(ids))
        let marks = unique.map { _ in "?" }.joined(separator: ", ")
        let rows = try Row.fetchAll(db, sql: """
            SELECT t.id, t.title, t.duration_ms, t.gain_db, t.peak_db, t.created_at, t.album_id, t.artists,
                   \(podcastColumns),
                   a.name AS artist_name, al.title AS album_title,
                   p.provider, p.provider_id,
                   fv.rel_path, fv.codec, fv.kbps, fv.size_bytes,
                   c.sha256 AS cover_sha256, c.tint_hex AS cover_tint
            FROM track t
            JOIN file_version fv ON fv.track_id = t.id AND fv.is_current = 1
            JOIN passport p ON p.track_id = t.id
            LEFT JOIN artist a ON a.id = t.artist_id
            LEFT JOIN album al ON al.id = t.album_id
            LEFT JOIN cover c ON c.id = COALESCE(t.cover_id, al.cover_id)
            WHERE t.id IN (\(marks))
            """, arguments: StatementArguments(unique))
        var result: [String: LibraryTrack] = [:]
        for row in rows {
            let track = try libraryTrack(row)
            result[track.id] = track
        }
        return result
    }

    /// Строки журнала удаляемого трека становятся строками потока того же источника: история остаётся, «Недавнее»
    /// включит его потоком (или снова файлом, если его сохранят). Без паспорта (ожидающий) строк журнала не бывает.
    static func detachPlays(_ db: Database, trackID: String, sourceKey: String?) throws {
        if let sourceKey {
            try db.execute(sql: "UPDATE plays SET stream_id = COALESCE(stream_id, ?), track_id = NULL WHERE track_id = ?",
                           arguments: [sourceKey, trackID])
        } else {
            try db.execute(sql: "DELETE FROM plays WHERE track_id = ?", arguments: [trackID])
        }
    }
}
