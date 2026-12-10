import Foundation
import GRDB
import Testing
import Core
@testable import Library

/// Сбор статистики (план 21): новые столбцы журнала, события, чтение журнала для «Итогов».
@Suite(.serialized, .cleansTemp)
struct StatsStoreTests {
    static let t0 = Date(timeIntervalSince1970: 1_796_493_700)          // 2026-12-05T18:01:40Z

    func store() throws -> LibraryStore {
        try LibraryStore(paths: StoragePaths(root: TempFiles.url("lib-stats")))
    }

    func save(_ store: LibraryStore, video: String, title: String = "Кукушка") throws -> String {
        var track = NewTrack.kino(videoID: video)
        track.title = title
        return try store.commitVersion(.sample(id: "f-\(video)", temporaryURL: makeTemporaryFile(store, name: "f-\(video)")),
                                       newTrack: track)
    }

    func row(_ store: LibraryStore, _ id: String) throws -> Row {
        try #require(try store.db.read { try Row.fetchOne($0, sql: "SELECT * FROM plays WHERE id = ?", arguments: [id]) })
    }

    /// «Плейлист дня»: контекст `daily` пишется в журнал и читается «Итогами» обратно как `.daily`.
    @Test func dailyContextRoundTripsToTheStatsJournal() throws {
        let store = try store()
        let track = try save(store, video: "ddddddddddd")
        try store.beginPlay(PlayStart(id: "pd", trackID: track, streamID: nil, title: "Кукушка", artist: "Кино",
                                      album: nil, artworkURL: nil, durationSeconds: 225, startedAt: Self.t0,
                                      source: .library, context: .daily))
        #expect(try row(store, "pd")["context"] as String? == "daily")
        #expect(try store.statsJournal().plays.first { $0.id == "pd" }?.context == .daily)
    }

    @Test func beginWritesContextRouteFileAndZoneAndProgressWritesTheRest() throws {
        let store = try store()
        let track = try save(store, video: "aaaaaaaaaaa")
        try store.beginPlay(PlayStart(id: "p1", trackID: track, streamID: nil, title: "Кукушка", artist: "Кино",
                                      album: nil, artworkURL: nil, durationSeconds: 225, startedAt: Self.t0,
                                      source: .library, context: .album, route: .car, utcOffset: 10_800))
        var started = try row(store, "p1")
        #expect(started["context"] as String? == "album")
        #expect(started["route"] as String? == "car")
        #expect(started["played_file"] as Int? == 1)
        #expect(started["utc_offset"] as Int? == 10_800)
        #expect(started["seek_count"] as Int? == 0)
        #expect(started["beat_transition"] as Int? == 0)
        #expect(started["end_position"] as Double? == nil)

        try store.updatePlay(PlayProgress(id: "p1", playedSeconds: 41.5, endReason: .skipped, endPosition: 63.25,
                                          seekCount: 2, beatTransition: false))
        started = try row(store, "p1")
        #expect(started["played_seconds"] as Double == 41.5)
        #expect(started["end_reason"] as String == "skipped")
        #expect(started["end_position"] as Double? == 63.25)
        #expect(started["seek_count"] as Int? == 2)

        try store.updatePlay(PlayProgress(id: "p1", playedSeconds: 220, endReason: .finished, endPosition: 214,
                                          seekCount: 2, beatTransition: true))
        #expect(try row(store, "p1")["beat_transition"] as Int? == 1)

        // Поток: файла нет, контекст неизвестен — NULL, а не выдумка.
        try store.beginPlay(PlayStart(id: "p2", trackID: nil, streamID: "youtube:ok1", title: "Airbag",
                                      artist: "Radiohead", album: nil, artworkURL: nil, durationSeconds: 284,
                                      startedAt: Self.t0, source: .stream))
        let stream = try row(store, "p2")
        #expect(stream["played_file"] as Int? == 0)
        #expect(stream["context"] as String? == nil && stream["route"] as String? == nil)
    }

    @Test func playedFileSurvivesDeletingTheTrack() throws {
        let store = try store()
        let track = try save(store, video: "aaaaaaaaaaa")
        try store.beginPlay(PlayStart(id: "p1", trackID: track, streamID: nil, title: "Кукушка", artist: "Кино",
                                      album: nil, artworkURL: nil, durationSeconds: 225, startedAt: Self.t0,
                                      source: .library))
        try store.deleteTrack(id: track)
        let left = try row(store, "p1")
        #expect(left["stream_id"] as String? == "youtube:aaaaaaaaaaa")
        #expect(left["played_file"] as Int? == 1)                            // играл файл — правда и после удаления
        #expect(try store.statsJournal().plays.first?.playedFile == true)
    }

    @Test func eventsAreRecordedWithoutText() throws {
        let store = try store()
        try store.recordStatEvent(StatEvent(kind: .search, at: Self.t0, origin: .search))
        try store.recordStatEvent(StatEvent(kind: .save, at: Self.t0.addingTimeInterval(5), origin: .album,
                                            subject: "youtube:aaaaaaaaaaa"))
        let rows = try store.db.read { try Row.fetchAll($0, sql: "SELECT * FROM stat_event ORDER BY id") }
        #expect(rows.map { $0["kind"] as String } == ["search", "save"])
        #expect(rows[0]["subject"] as String? == nil)
        #expect(rows[1]["at"] as Double == 1_796_493_705)
        let journal = try store.statsJournal()
        #expect(journal.events == [StatEvent(kind: .search, at: Self.t0, origin: .search),
                                   StatEvent(kind: .save, at: Self.t0.addingTimeInterval(5), origin: .album,
                                             subject: "youtube:aaaaaaaaaaa")])
    }

    @Test func journalJoinsSourceKeyCoverAnalysisAndLikes() throws {
        let store = try store()
        let track = try save(store, video: "aaaaaaaaaaa")
        // Анализ текущей версии: 59 BPM, пользователь сказал «вдвое» → 118; ля минор.
        try store.db.write { db in
            try db.execute(sql: """
                INSERT INTO track_analysis (file_version_id, track_id, analyzer, analyzer_version, tempo_bpm, key_pc,
                                            key_mode, user_tempo_fix, features, created_at)
                VALUES ('f-aaaaaaaaaaa', ?, 'dsp-1', 1, 59, 9, 'minor', 'x2', x'00', '2026-12-05T18:00:00Z')
                """, arguments: [track])
        }
        try store.place(trackID: track, in: .liked, at: Self.t0)
        try store.unlike(trackID: track, at: Self.t0.addingTimeInterval(60))
        // Сначала слушал потоком, потом сохранил и слушал файлом — один ключ источника.
        try store.beginPlay(PlayStart(id: "p0", trackID: nil, streamID: "youtube:aaaaaaaaaaa", title: "Кукушка (клип)",
                                      artist: "Кино", album: nil,
                                      artworkURL: URL(string: "https://i.ytimg.com/vi/a/hq.jpg"),
                                      durationSeconds: 230, startedAt: Self.t0.addingTimeInterval(-600),
                                      source: .stream))
        try store.beginPlay(PlayStart(id: "p1", trackID: track, streamID: nil, title: "Кукушка", artist: "Кино",
                                      album: "Звезда по имени Солнце", artworkURL: nil, durationSeconds: 225,
                                      startedAt: Self.t0, source: .library))
        try store.beginPlay(PlayStart(id: "p2", trackID: nil, streamID: "youtube:ok1", title: "Airbag",
                                      artist: "Radiohead", album: "OK Computer",
                                      artworkURL: URL(string: "https://i.ytimg.com/vi/x/hq.jpg"), durationSeconds: 284,
                                      startedAt: Self.t0.addingTimeInterval(300), source: .radio, context: .wave))

        let journal = try store.statsJournal()
        #expect(journal.plays.map(\.id) == ["p0", "p1", "p2"])                    // по времени
        #expect(journal.plays.map(\.itemKey) == ["youtube:aaaaaaaaaaa", "youtube:aaaaaaaaaaa", "youtube:ok1"])
        let saved = journal.plays[1]
        #expect(saved.coverSHA256 == CoverRecord.sample().sha256)
        #expect(saved.tempoBPM == 118 && saved.keyPitchClass == 9 && saved.keyMinor == true)
        #expect(saved.startedAt == Self.t0)
        // Поток, ставший треком, получает живые данные трека: обложку и анализ.
        #expect(journal.plays[0].coverSHA256 == CoverRecord.sample().sha256 && journal.plays[0].tempoBPM == 118)
        #expect(journal.plays[0].title == "Кукушка")                               // живое название трека
        let radio = journal.plays[2]
        #expect(radio.coverSHA256 == nil && radio.artworkURL == URL(string: "https://i.ytimg.com/vi/x/hq.jpg"))
        #expect(radio.source == .radio && radio.context == .wave && radio.tempoBPM == nil)
        #expect(journal.marks == [StatsMark(at: Self.t0, liked: true),
                                  StatsMark(at: Self.t0.addingTimeInterval(60), liked: false)])
    }
}
