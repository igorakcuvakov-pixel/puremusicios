import Foundation
import GRDB
import Testing
import Core
@testable import Library

/// Библиотека во временной папке, которая удаляется после теста (`.cleansTemp`).
func makeTempStore() throws -> LibraryStore {
    try LibraryStore(paths: StoragePaths(root: TempFiles.url("lib-journal")))
}

/// Журнал прослушиваний (план 03, G9): строка на прослушивание, «Недавнее», удаление трека.
@Suite(.serialized, .cleansTemp)
struct JournalTests {
    static let t0 = Date(timeIntervalSince1970: 1_796_493_700)

    func saveKino(_ store: LibraryStore, video: String, title: String = "Звезда по имени Солнце") throws -> String {
        var track = NewTrack.kino(videoID: video)
        track.title = title
        return try store.commitVersion(.sample(id: "f-\(video)", temporaryURL: makeTemporaryFile(store, name: "f-\(video)")),
                                       newTrack: track)
    }

    func trackPlay(_ id: String, track: String, at seconds: Double, source: PlaySource = .library) -> PlayStart {
        PlayStart(id: id, trackID: track, streamID: nil, title: "—", artist: nil, album: nil, artworkURL: nil,
                  durationSeconds: 225, startedAt: Self.t0.addingTimeInterval(seconds), source: source)
    }

    func streamPlay(_ id: String, stream: String, title: String, at seconds: Double,
                    source: PlaySource = .stream) -> PlayStart {
        PlayStart(id: id, trackID: nil, streamID: stream, title: title, artist: "Radiohead", album: "OK Computer",
                  artworkURL: URL(string: "https://i.ytimg.com/vi/x/hq.jpg"), durationSeconds: 284,
                  startedAt: Self.t0.addingTimeInterval(seconds), source: source)
    }

    func row(_ store: LibraryStore, _ id: String) throws -> Row? {
        try store.db.read { try Row.fetchOne($0, sql: "SELECT * FROM plays WHERE id = ?", arguments: [id]) }
    }

    @Test func playIsWrittenAtStartAndUpdatedAtEnd() throws {
        let store = try makeTempStore()
        let track = try saveKino(store, video: "aaaaaaaaaaa")

        try store.beginPlay(trackPlay("p1", track: track, at: 0))
        let started = try #require(try row(store, "p1"))
        #expect(started["end_reason"] as String == "stopped")         // убитое приложение — честное «остановлено»
        #expect(started["played_seconds"] as Double == 0)
        #expect(started["source"] as String == "library")
        #expect(started["started_at"] as String == "2026-12-05T18:01:40.000Z")

        try store.updatePlay(id: "p1", playedSeconds: 209.4, endReason: .finished)
        let ended = try #require(try row(store, "p1"))
        #expect(ended["end_reason"] as String == "finished")
        #expect(ended["played_seconds"] as Double == 209.4)
    }

    @Test func checksRejectUnknownReasonAndRowWithoutItem() throws {
        let store = try makeTempStore()
        #expect(throws: (any Error).self) {
            try store.db.write { db in
                try db.execute(sql: """
                    INSERT INTO plays (id, title, started_at, end_reason, source) VALUES ('x', 't', 's', 'stopped', 'stream')
                    """)
            }
        }
        #expect(throws: (any Error).self) {
            try store.db.write { db in
                try db.execute(sql: """
                    INSERT INTO plays (id, stream_id, title, started_at, end_reason, source)
                    VALUES ('x', 'youtube:a', 't', 's', 'complete', 'stream')
                    """)
            }
        }
    }

    @Test func playOfMissingTrackIsRefused() throws {
        let store = try makeTempStore()
        #expect(throws: LibraryError.trackNotFound("nope")) {
            try store.beginPlay(trackPlay("p1", track: "nope", at: 0))
        }
    }

    @Test func recentIsDistinctNewestFirstWithLiveTrackData() throws {
        let store = try makeTempStore()
        let a = try saveKino(store, video: "aaaaaaaaaaa", title: "Кукушка")
        let b = try saveKino(store, video: "bbbbbbbbbbb", title: "Группа крови")
        try store.beginPlay(trackPlay("p1", track: a, at: 0))
        try store.beginPlay(trackPlay("p2", track: b, at: 10))
        try store.beginPlay(streamPlay("p3", stream: "youtube:ok1", title: "Airbag", at: 20))
        try store.beginPlay(trackPlay("p4", track: a, at: 30))                // снова «Кукушка» — одна плитка, наверх

        let recent = try store.recentPlays(limit: 10)
        #expect(recent.map(\.title) == ["Кукушка", "Airbag", "Группа крови"])
        #expect(recent.first?.lastPlayedAt == "2026-12-05T18:02:10.000Z")
        guard case .stream(let stream) = recent[1].item else { Issue.record("поток"); return }
        #expect(stream == PlayedStream(id: "youtube:ok1", title: "Airbag", artist: "Radiohead", album: "OK Computer",
                                       artworkURL: URL(string: "https://i.ytimg.com/vi/x/hq.jpg"), durationSeconds: 284))
        #expect(try store.recentPlays(limit: 2).count == 2)
    }

    @Test func streamThatWasSavedLaterIsShownAsTheTrack() throws {
        let store = try makeTempStore()
        try store.beginPlay(streamPlay("p1", stream: "youtube:aaaaaaaaaaa", title: "Звезда", at: 0))
        let id = try saveKino(store, video: "aaaaaaaaaaa")
        try store.beginPlay(trackPlay("p2", track: id, at: 10))

        let recent = try store.recentPlays()
        #expect(recent.count == 1)                                           // поток и трек — одна плитка
        guard case .track(let track) = recent.first?.item else { Issue.record("трек"); return }
        #expect(track.id == id)
    }

    @Test func deletingTrackKeepsItsPlaysAsStreamOfTheSameSource() throws {
        let store = try makeTempStore()
        let id = try saveKino(store, video: "aaaaaaaaaaa")
        try store.beginPlay(trackPlay("p1", track: id, at: 0))
        try store.updatePlay(id: "p1", playedSeconds: 220, endReason: .finished)

        try store.deleteTrack(id: id)                                        // FK не мешает: строки отвязаны

        let left = try #require(try row(store, "p1"))
        #expect(left["track_id"] as String? == nil)
        #expect(left["stream_id"] as String? == "youtube:aaaaaaaaaaa")
        #expect(left["end_reason"] as String == "finished")
        let recent = try store.recentPlays()
        #expect(recent.map(\.id) == ["youtube:aaaaaaaaaaa"])                // включится потоком
        #expect(try store.journalHistory().keys == ["youtube:aaaaaaaaaaa"])
    }

    @Test func deletedImportIsNotOfferedAsStream() throws {
        let store = try makeTempStore()
        var track = NewTrack.kino()
        track.passport.provider = .fileImport
        let id = try store.commitVersion(.sample(id: "f1", temporaryURL: makeTemporaryFile(store, name: "f1")), newTrack: track)
        try store.beginPlay(trackPlay("p1", track: id, at: 0))
        try store.deleteTrack(id: id)

        #expect(try store.recentPlays().isEmpty)
        #expect(try store.journalHistory().keys == ["import:xK3pQ9mZ2aB"])  // история для «Нового» остаётся
    }

    @Test func historyHasKeysOfTracksAndStreamsAndSongs() throws {
        let store = try makeTempStore()
        let id = try saveKino(store, video: "aaaaaaaaaaa")
        var play = trackPlay("p1", track: id, at: 0)
        play.title = "Звезда по имени Солнце"
        play.artist = "Кино"
        try store.beginPlay(play)
        try store.beginPlay(streamPlay("p2", stream: "youtube:ok1", title: "Airbag", at: 5, source: .radio))

        let history = try store.journalHistory()
        #expect(history.keys == ["youtube:aaaaaaaaaaa", "youtube:ok1"])
        #expect(Set(history.songs.map(\.title)) == ["Звезда по имени Солнце", "Airbag"])
    }

    @Test func observedRecentFollowsNewPlays() async throws {
        let store = try makeTempStore()
        var iterator = store.observeRecentPlays(limit: 5).makeAsyncIterator()
        #expect(try await iterator.next() == [])
        try store.beginPlay(streamPlay("p1", stream: "youtube:ok1", title: "Airbag", at: 0))
        #expect(try await iterator.next()?.map(\.id) == ["youtube:ok1"])
    }
}
