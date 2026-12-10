import Foundation
import GRDB
import Core
@testable import Library

/// Синтетическая библиотека для тестов сортировки (план 27): строки пишутся прямо в SQL — даты, обложки, анализ
/// и журнал задаются точно, без файлов.
struct SortFixture {
    let store: LibraryStore

    init() throws {
        store = try LibraryStore(paths: StoragePaths(root: TempFiles.url("lib-sort")))
    }

    var db: DatabasePool { store.db }

    /// Скачанный трек: исполнитель и альбом — по имени (одно имя — одна строка), обложка — у альбома, а без альбома —
    /// у трека. created — ISO-8601 UTC.
    func track(_ id: String, _ title: String, artist: String? = nil, album: String? = nil, durationMs: Int = 200_000,
               created: String, cover: Bool = true, liked: Bool = false) throws {
        try db.write { db in try Self.insert(db, id, title, artist: artist, album: album, durationMs: durationMs,
                                              created: created, cover: cover, liked: liked) }
    }

    static func insert(_ db: Database, _ id: String, _ title: String, artist: String?, album: String?, durationMs: Int,
                       created: String, cover: Bool, liked: Bool) throws {
        let artistID = artist.map { "ar-" + LibraryStore.searchText($0) }
        if let artist, let artistID {
            try db.execute(sql: "INSERT OR IGNORE INTO artist (id, name, sort_name) VALUES (?, ?, ?)",
                           arguments: [artistID, artist, LibraryStore.searchText(artist)])
        }
        let coverID: String? = cover ? "cv-\(album ?? id)" : nil
        if let coverID {
            try db.execute(sql: """
                INSERT OR IGNORE INTO cover (id, sha256, source, width, height, tint_hex)
                VALUES (?, ?, 'youtubeFrame', 544, 544, '#000000')
                """, arguments: [coverID, "sha-\(coverID)"])
        }
        let albumID = album.map { "al-\($0)" }
        if let album, let albumID {
            try db.execute(sql: "INSERT OR IGNORE INTO album (id, title, artist_id, cover_id) VALUES (?, ?, ?, ?)",
                           arguments: [albumID, album, artistID, coverID])
        }
        try db.execute(sql: """
            INSERT INTO track (id, title, artist_id, album_id, duration_ms, cover_id, liked_at, status, gain_db, created_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, 'ok', 0, ?)
            """, arguments: [id, title, artistID, albumID, durationMs, albumID == nil ? coverID : nil,
                             liked ? created : nil, created])
        try db.execute(sql: """
            INSERT INTO passport (track_id, provider, provider_id, source_codec, source_container, source_kbps,
                                  source_lossless, source_sample_rate, fetched_at)
            VALUES (?, 'youtube', ?, 'opus', 'webm', 137, 0, 48000, ?)
            """, arguments: [id, id, created])
        try db.execute(sql: """
            INSERT INTO file_version (id, track_id, rel_path, codec, kbps, mode, step, size_bytes, is_current, created_at)
            VALUES (?, ?, ?, 'opus', 137, 'remux', 'transparent', 1000, 1, ?)
            """, arguments: ["fv-\(id)", id, "Music/\(id).webm", created])
        try db.execute(sql: "INSERT INTO track_fts (track_id, title, artist, album) VALUES (?, ?, ?, ?)",
                       arguments: [id, LibraryStore.searchText(title), LibraryStore.searchText(artist),
                                   LibraryStore.searchText(album)])
    }

    /// Прослушивание: трек по id или поток по ключу источника («youtube:<id>»).
    func play(track: String? = nil, stream: String? = nil, at started: String, seconds: Double,
              reason: String = "stopped") throws {
        try db.write { db in
            try db.execute(sql: """
                INSERT INTO plays (id, track_id, stream_id, title, started_at, played_seconds, end_reason, source)
                VALUES (?, ?, ?, '—', ?, ?, ?, ?)
                """, arguments: [UUID().uuidString, track, stream, started, seconds, reason,
                                 track == nil ? "stream" : "library"])
        }
    }

    /// Анализ текущей версии трека: темп (с поправкой) и тональность (высота 0…11, 'major' | 'minor').
    func analysis(_ id: String, tempo: Double?, fix: String? = nil, key: Int? = nil, mode: String? = nil) throws {
        try db.write { db in
            try db.execute(sql: """
                INSERT INTO track_analysis (file_version_id, track_id, analyzer, analyzer_version, tempo_bpm, key_pc,
                                            key_mode, user_tempo_fix, features, created_at)
                VALUES (?, ?, 'dsp-1', 1, ?, ?, ?, ?, x'00', '2026-12-06T00:00:00Z')
                """, arguments: ["fv-\(id)", id, tempo, key, mode, fix])
        }
    }

    /// Пять треков на все ключи (таблица — в SortTracksTests).
    static func five() throws -> SortFixture {
        let fixture = try SortFixture()
        try fixture.track("t1", "Звезда по имени Солнце", artist: "Кино", album: "Звезда по имени Солнце",
                          durationMs: 225_000, created: "2026-12-01T10:00:00Z", liked: true)
        try fixture.track("t2", "Ёлка", artist: "Аквариум", durationMs: 180_000, created: "2026-12-02T10:00:00Z",
                          cover: false)
        try fixture.track("t3", "Airbag", artist: "Radiohead", album: "OK Computer", durationMs: 284_000,
                          created: "2026-12-03T10:00:00Z", liked: true)
        // Та же секунда, что у t3, вставлен позже.
        try fixture.track("t4", "Track 10", durationMs: 200_000, created: "2026-12-03T10:00:00Z", cover: false)
        try fixture.track("t5", "Track 2", artist: "radiohead", album: "OK Computer", durationMs: 200_000,
                          created: "2026-12-04T10:00:00Z")

        try fixture.play(track: "t1", at: "2026-12-05T08:00:00.000Z", seconds: 225, reason: "finished")
        try fixture.play(track: "t1", at: "2026-12-05T09:00:00.000Z", seconds: 40, reason: "skipped")
        try fixture.play(track: "t1", at: "2026-12-05T10:00:00.000Z", seconds: 31)
        try fixture.play(track: "t3", at: "2026-12-05T09:30:00.000Z", seconds: 10, reason: "finished")
        try fixture.play(track: "t3", at: "2026-12-05T11:00:00.000Z", seconds: 12, reason: "skipped")
        try fixture.play(stream: "youtube:t4", at: "2026-12-05T07:00:00.000Z", seconds: 200, reason: "finished")
        try fixture.play(stream: "youtube:t4", at: "2026-12-05T08:30:00.000Z", seconds: 60, reason: "interrupted")
        try fixture.play(stream: "youtube:other", at: "2026-12-05T12:00:00.000Z", seconds: 300, reason: "finished")
        try fixture.play(track: "t2", at: "2026-12-05T06:00:00.000Z", seconds: 5, reason: "skipped")

        try fixture.analysis("t1", tempo: 120, key: 0, mode: "major")                 // C — 8B
        try fixture.analysis("t3", tempo: 90, fix: "x2", key: 9, mode: "minor")       // 180 BPM, Am — 8A
        try fixture.analysis("t5", tempo: 100)                                        // тональность не найдена
        try fixture.analysis("t2", tempo: nil, key: 1, mode: "minor")                 // C#m — 12A, темп не найден
        return fixture
    }

    func ids(_ query: TrackQuery) throws -> [String] {
        try store.sortedTracks(query).map(\.id)
    }

    func ids(_ key: TrackSortKey, _ direction: SortDirection, filters: Set<TrackFilter> = [],
             search: String = "") throws -> [String] {
        try ids(TrackQuery(sort: SortChoice(key, direction), filters: filters, search: search))
    }
}
