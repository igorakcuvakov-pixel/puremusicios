import Foundation
import GRDB
import Testing
import Core
@testable import Library

/// «Плейлист дня» (план 22, схема v13): строки дня, вчерашний день, ведомость журнала.
@Suite(.serialized, .cleansTemp)
struct DailyStoreTests {
    static let t0 = Date(timeIntervalSince1970: 1_796_493_700)          // 2026-12-05T18:01:40Z

    func store() throws -> LibraryStore { try LibraryStore(paths: StoragePaths(root: TempFiles.url("lib-daily"))) }

    func save(_ store: LibraryStore, video: String, provider: Provider = .youtube, title: String = "Звезда") throws -> String {
        var track = NewTrack.kino(videoID: video)
        track.title = title
        track.passport.provider = provider
        return try store.commitVersion(.sample(id: "f-\(video)", temporaryURL: makeTemporaryFile(store, name: "f-\(video)")),
                                       newTrack: track)
    }

    func record(_ kind: String, track: String? = nil, key: String, title: String = "T") -> DailyRecord {
        DailyRecord(kind: kind, trackID: track, sourceKey: key, title: title, artist: "Кино", album: nil,
                    artworkURL: URL(string: "https://i.ytimg.com/vi/\(key)/hq.jpg"), durationSeconds: 200,
                    albumBrowseID: "MPREb_1", artists: [ArtistCredit(name: "Кино", browseID: "UC1")])
    }

    func play(_ store: LibraryStore, _ id: String, track: String? = nil, stream: String? = nil, at seconds: Double,
              reason: PlayEndReason, title: String = "T", artist: String? = "Кино") throws {
        try store.beginPlay(PlayStart(id: id, trackID: track, streamID: stream, title: title, artist: artist, album: nil,
                                      artworkURL: nil, durationSeconds: 200, startedAt: Self.t0.addingTimeInterval(seconds),
                                      source: track == nil ? .stream : .library))
        try store.updatePlay(id: id, playedSeconds: 100, endReason: reason)
    }

    @Test func v13FollowsV12AndApplies() throws {
        let store = try store()
        let migrations = Schema.migrator().migrations
        let v13 = try #require(migrations.firstIndex(of: "v13"))
        #expect(migrations.firstIndex(of: "v12").map { $0 < v13 } == true)
        #expect(try store.db.read { try Schema.migrator().appliedMigrations($0) } == Schema.migrator().migrations)
        #expect(throws: (any Error).self) {
            try store.db.write { db in
                try db.execute(sql: """
                    INSERT INTO daily_mix (day, position, kind, source_key, title, created_at)
                    VALUES ('2026-12-06', 0, 'radio', 'youtube:a', 't', 0)
                    """)
            }
        }
    }

    @Test func dayIsSavedInOrderAndReadBackWithLiveTracks() throws {
        let store = try store()
        let a = try save(store, video: "aaaaaaaaaaa", title: "Группа крови")
        let b = try save(store, video: "bbbbbbbbbbb", title: "Кукушка")
        try store.saveDailyMix(day: "2026-12-06", records: [
            record("familiar", track: a, key: "youtube:aaaaaaaaaaa"),
            record("fresh", key: "youtube:zzzzzzzzzzz", title: "Новое"),
            record("gem", track: b, key: "youtube:bbbbbbbbbbb"),
        ], at: Self.t0)

        let mix = try #require(try store.dailyMix(day: "2026-12-06"))
        #expect(mix.day == "2026-12-06")
        #expect(mix.createdAt == Self.t0)
        #expect(mix.entries.map(\.record.kind) == ["familiar", "fresh", "gem"])
        #expect(mix.entries.map { $0.track?.title } == ["Группа крови", nil, "Кукушка"])
        let fresh = mix.entries[1].record
        #expect(fresh == record("fresh", key: "youtube:zzzzzzzzzzz", title: "Новое"))
        #expect(try store.dailyMix(day: "2026-12-07") == nil)
    }

    @Test func savingADayReplacesItAndKeepsOnlyTheLatestDayBefore() throws {
        let store = try store()
        try store.saveDailyMix(day: "2026-12-03", records: [record("fresh", key: "youtube:d3")], at: Self.t0)
        try store.saveDailyMix(day: "2026-12-04", records: [record("fresh", key: "youtube:d4")], at: Self.t0)
        // Пропущен день: «вчера» для 6-го — 4-е.
        try store.saveDailyMix(day: "2026-12-06", records: [record("fresh", key: "youtube:d6")], at: Self.t0)
        #expect(try store.dailyMix(day: "2026-12-03") == nil)
        #expect(try store.dailyMix(before: "2026-12-06")?.day == "2026-12-04")
        #expect(try store.dailyMix(before: "2026-12-04") == nil)

        // «Обновить»: тот же день целиком заменяется, вчерашний остаётся.
        try store.saveDailyMix(day: "2026-12-06", records: [record("fresh", key: "youtube:x"),
                                                            record("fresh", key: "youtube:y")], at: Self.t0 + 60)
        let today = try #require(try store.dailyMix(day: "2026-12-06"))
        #expect(today.entries.map(\.record.sourceKey) == ["youtube:x", "youtube:y"])
        #expect(today.createdAt == Self.t0 + 60)
        #expect(try store.dailyMix(before: "2026-12-06")?.entries.map(\.record.sourceKey) == ["youtube:d4"])
    }

    @Test func deletedTrackPlaysAsStreamAndOwnFileDrops() throws {
        let store = try store()
        let video = try save(store, video: "ccccccccccc")
        let own = try save(store, video: "own-file-1", provider: .fileImport)
        try store.saveDailyMix(day: "2026-12-06", records: [
            record("familiar", track: video, key: "youtube:ccccccccccc"),
            record("familiar", track: own, key: "import:own-file-1"),
        ], at: Self.t0)
        try store.deleteTrack(id: video)
        try store.deleteTrack(id: own)

        let mix = try #require(try store.dailyMix(day: "2026-12-06"))
        #expect(mix.entries.count == 1)
        #expect(mix.entries[0].track == nil)
        #expect(mix.entries[0].record.sourceKey == "youtube:ccccccccccc")
    }

    @Test func freshItemSavedLaterReadsAsTheTrack() throws {
        let store = try store()
        try store.saveDailyMix(day: "2026-12-06", records: [record("fresh", key: "youtube:ddddddddddd")], at: Self.t0)
        let saved = try save(store, video: "ddddddddddd", title: "Сохранили")
        let entry = try #require(try store.dailyMix(day: "2026-12-06")?.entries.first)
        #expect(entry.track?.id == saved)
        #expect(entry.record.kind == "fresh")
    }

    @Test func talliesCountFinishedSkippedAndMergeAStreamThatWasSaved() throws {
        let store = try store()
        let track = try save(store, video: "eeeeeeeeeee", title: "Трек")
        try play(store, "p1", track: track, at: 0, reason: .finished)
        try play(store, "p2", track: track, at: 100, reason: .skipped)
        try play(store, "p3", track: track, at: 200, reason: .finished)
        // Поток того же видео до сохранения — та же строка.
        try play(store, "p4", stream: "youtube:eeeeeeeeeee", at: -500, reason: .skipped)
        try play(store, "p5", stream: "youtube:fffffffffff", at: 300, reason: .stopped, title: "Поток", artist: "Сплин")

        let tallies = try store.journalTallies()
        #expect(tallies.count == 2)
        let stream = try #require(tallies.first { $0.key == "youtube:fffffffffff" })
        #expect(stream == JournalTally(trackID: nil, key: "youtube:fffffffffff", title: "Поток", artist: "Сплин",
                                       plays: 1, finished: 0, skipped: 0, lastPlayedAt: Self.t0 + 300))
        let saved = try #require(tallies.first { $0.key == "youtube:eeeeeeeeeee" })
        #expect(saved.trackID == track)
        #expect((saved.plays, saved.finished, saved.skipped) == (4, 2, 2))
        #expect(saved.lastPlayedAt == Self.t0 + 200)
        #expect(tallies.first?.key == "youtube:fffffffffff")               // свежее первым
    }

    /// Контекст журнала «Плейлист дня» пишется и читается (столбец v12 без ограничения значений).
    @Test func dailyContextIsRecorded() throws {
        let store = try store()
        try store.beginPlay(PlayStart(id: "d1", trackID: nil, streamID: "youtube:jjjjjjjjjjj", title: "T", artist: nil,
                                      album: nil, artworkURL: nil, durationSeconds: 200, startedAt: Self.t0,
                                      source: .stream, context: .daily))
        let context = try store.db.read { try String.fetchOne($0, sql: "SELECT context FROM plays WHERE id = 'd1'") }
        #expect(context == "daily")
        #expect(PlayContext(rawValue: "daily") == .daily)
    }
}
