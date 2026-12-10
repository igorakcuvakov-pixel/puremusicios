import Foundation
import GRDB
import Core

/// Сбор и чтение статистики (план 21): события без текста и журнал целиком для «Итогов». Всё локально.
extension LibraryStore {
    /// Событие (поиск начат, сохранение готово). Пишет очередь журнала вне главного потока.
    public func recordStatEvent(_ event: StatEvent) throws {
        try db.write { db in
            try db.execute(sql: "INSERT INTO stat_event (at, kind, origin, subject) VALUES (?, ?, ?, ?)",
                           arguments: [event.at.timeIntervalSince1970, event.kind.rawValue, event.origin?.rawValue,
                                       event.subject])
        }
    }

    /// Журнал для «Итогов»: все прослушивания по времени (с живыми данными трека того же источника), лайки и снятия,
    /// события. Два прохода по `plays` и один по трекам — без строковых соединений по ключу в SQL.
    public func statsJournal() throws -> StatsJournal {
        try db.read { db in
            let library = try Self.statsLibraryItems(db)
            var plays: [StatsPlay] = []
            let rows = try Row.fetchCursor(db, sql: """
                SELECT pl.*, p.provider || ':' || p.provider_id AS passport_key
                FROM plays pl
                LEFT JOIN passport p ON p.track_id = pl.track_id
                ORDER BY pl.started_at, pl.rowid
                """)
            while let row = try rows.next() {
                guard let play = Self.statsPlay(row, library: library) else { continue }
                plays.append(play)
            }
            let marks = try Row.fetchAll(db, sql: """
                SELECT at, kind FROM journal_mark WHERE kind IN ('like', 'unlike') ORDER BY at, id
                """).compactMap { row -> StatsMark? in
                guard let at = Self.statsDate(row["at"]) else { return nil }
                return StatsMark(at: at, liked: (row["kind"] as String) == "like")
            }
            let events = try Row.fetchAll(db, sql: "SELECT at, kind, origin, subject FROM stat_event ORDER BY at, id")
                .compactMap { row -> StatEvent? in
                    guard let kind = StatEventKind(rawValue: row["kind"]) else { return nil }
                    let origin: String? = row["origin"]
                    return StatEvent(kind: kind, at: Date(timeIntervalSince1970: row["at"]),
                                     origin: origin.flatMap(PlayContext.init(rawValue:)), subject: row["subject"])
                }
            return StatsJournal(plays: plays, marks: marks, events: events)
        }
    }

    // MARK: - SQL «Итогов»

    /// Живые данные трека библиотеки по ключу источника.
    struct StatsLibraryItem {
        var title: String
        var artist: String?
        var album: String?
        var coverSHA256: String?
        var tempoBPM: Double?
        var keyPitchClass: Int?
        var keyMinor: Bool?
        /// План 26: подкаст — в «Итогах» своя строка, в топы музыки не идёт.
        var isPodcast = false
    }

    static func statsLibraryItems(_ db: Database) throws -> [String: StatsLibraryItem] {
        let rows = try Row.fetchAll(db, sql: """
            SELECT p.provider || ':' || p.provider_id AS item_key, t.title, a.name AS artist_name, al.title AS album_title,
                   c.sha256 AS cover_sha256, ta.tempo_bpm, ta.user_tempo_fix, ta.key_pc, ta.key_mode, t.kind
            FROM track t
            JOIN passport p ON p.track_id = t.id
            LEFT JOIN artist a ON a.id = t.artist_id
            LEFT JOIN album al ON al.id = t.album_id
            LEFT JOIN cover c ON c.id = COALESCE(t.cover_id, al.cover_id)
            LEFT JOIN file_version fv ON fv.track_id = t.id AND fv.is_current = 1
            LEFT JOIN track_analysis ta ON ta.file_version_id = fv.id
            """)
        var items: [String: StatsLibraryItem] = [:]
        for row in rows {
            let tempo: Double? = row["tempo_bpm"]
            let fix: String? = row["user_tempo_fix"]
            let mode: String? = row["key_mode"]
            items[row["item_key"]] = StatsLibraryItem(
                title: row["title"], artist: row["artist_name"], album: row["album_title"],
                coverSHA256: row["cover_sha256"], tempoBPM: tempo.map { effectiveTempo($0, fix: fix) },
                keyPitchClass: row["key_pc"], keyMinor: mode.map { $0 == "minor" },
                isPodcast: (row["kind"] as String?) == TrackKind.podcast.rawValue)
        }
        return items
    }

    /// Темп с поправкой пользователя: 'x2' — вдвое, 'half' — вполовину.
    static func effectiveTempo(_ bpm: Double, fix: String?) -> Double {
        switch fix {
        case "x2": bpm * 2
        case "half": bpm / 2
        default: bpm
        }
    }

    static func statsPlay(_ row: Row, library: [String: StatsLibraryItem]) -> StatsPlay? {
        let streamID: String? = row["stream_id"]
        let passportKey: String? = row["passport_key"]
        guard let itemKey = passportKey ?? streamID, let startedAt = statsDate(row["started_at"]) else { return nil }
        let live = library[itemKey]
        let artwork: String? = row["artwork_url"]
        let context: String? = row["context"]
        let route: String? = row["route"]
        let playedFile: Int? = row["played_file"]
        let transition: Int? = row["beat_transition"]
        return StatsPlay(
            id: row["id"], itemKey: itemKey, title: live?.title ?? row["title"], artist: live?.artist ?? row["artist"],
            album: live?.album ?? row["album"], coverSHA256: live?.coverSHA256,
            artworkURL: artwork.flatMap(URL.init(string:)), durationSeconds: row["duration_seconds"],
            startedAt: startedAt, playedSeconds: row["played_seconds"],
            endReason: PlayEndReason(rawValue: row["end_reason"]) ?? .stopped,
            source: PlaySource(rawValue: row["source"]) ?? .stream,
            context: context.flatMap(PlayContext.init(rawValue:)), route: route.flatMap(ListeningRoute.init(rawValue:)),
            playedFile: playedFile.map { $0 != 0 }, utcOffset: row["utc_offset"], endPosition: row["end_position"],
            seekCount: row["seek_count"], beatTransition: transition.map { $0 != 0 },
            tempoBPM: live?.tempoBPM, keyPitchClass: live?.keyPitchClass, keyMinor: live?.keyMinor,
            isPodcast: live?.isPodcast ?? false)
    }

    private static let isoWithFraction = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let isoPlain = Date.ISO8601FormatStyle()

    /// ISO-8601 UTC с миллисекундами (как пишет журнал) или без них. Быстрый ASCII-разбор без аллокаций и исключений.
    static func statsDate(_ text: String?) -> Date? {
        guard let text else { return nil }
        if let fast = parseFastUTCISO8601(text) { return fast }
        return (try? isoWithFraction.parse(text)) ?? (try? isoPlain.parse(text))
    }

    /// Быстрый разбор `YYYY-MM-DDTHH:MM:SS[.fff...]Z` (100% совпадение с ISO-8601 UTC, без `FormatStyle`).
    private static func parseFastUTCISO8601(_ text: String) -> Date? {
        let bytes = Array(text.utf8)
        let n = bytes.count
        guard n >= 20, bytes[n - 1] == 0x5A, // 'Z'
              bytes[4] == 0x2D, bytes[7] == 0x2D, // '-'
              bytes[10] == 0x54, // 'T'
              bytes[13] == 0x3A, bytes[16] == 0x3A else { return nil } // ':'
        func digits(_ start: Int, _ count: Int) -> Int? {
            var v = 0
            for i in start..<(start + count) {
                let d = Int(bytes[i]) - 48
                guard d >= 0 && d <= 9 else { return nil }
                v = v * 10 + d
            }
            return v
        }
        guard let year = digits(0, 4), let month = digits(5, 2), let day = digits(8, 2),
              let hour = digits(11, 2), let minute = digits(14, 2), let second = digits(17, 2),
              (1...12).contains(month), (1...31).contains(day),
              (0...23).contains(hour), (0...59).contains(minute), (0...60).contains(second) else { return nil }
        var frac = 0.0
        if n > 20 {
            guard bytes[19] == 0x2E, n > 21 else { return nil } // '.'
            var scale = 0.1
            for i in 20..<(n - 1) {
                let d = Int(bytes[i]) - 48
                guard d >= 0 && d <= 9 else { return nil }
                frac += Double(d) * scale
                scale *= 0.1
            }
        }
        // Civil date -> days since 1970-01-01 (Howard Hinnant algorithm).
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let mAdj = month + (month > 2 ? -3 : 9)
        let doy = (153 * mAdj + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        let days = era * 146_097 + doe - 719_468
        let seconds = Double(days) * 86_400.0 + Double(hour * 3_600 + minute * 60 + second) + frac
        return Date(timeIntervalSince1970: seconds)
    }
}
