import Foundation
import GRDB
import Testing
import Core
@testable import Library

/// Перепаковка в базе (план 07): кандидаты, слушаемость, замена версии — одна транзакция, ссылки переезжают.
@Suite(.serialized, .cleansTemp)
struct RepackStoreTests {
    func store() throws -> LibraryStore {
        try LibraryStore(paths: StoragePaths(root: TempFiles.url("repack")))
    }

    func add(_ store: LibraryStore, _ version: String, videoID: String) throws -> String {
        try store.commitVersion(.sample(id: version, temporaryURL: makeTemporaryFile(store, name: version, bytes: 4_000)),
                                newTrack: .kino(videoID: videoID))
    }

    func compact(_ store: LibraryStore, id: String) throws -> PackedVersion {
        PackedVersion(id: id, temporaryURL: try makeTemporaryFile(store, name: id, bytes: 2_000), codec: .opus, kbps: 96,
                      mode: .encode, step: .compact, sizeBytes: 2_000, loudnessLUFS: -9.4, peakDB: -0.8, gainDB: -4.6)
    }

    func exists(_ store: LibraryStore, _ relative: String) -> Bool {
        FileManager.default.fileExists(atPath: store.paths.url(forRelativePath: relative).path(percentEncoded: false))
    }

    @Test func candidatesCarryVersionAndPassport() throws {
        let store = try store()
        let id = try add(store, "v1", videoID: "aaaaaaaaaaa")
        let candidates = try store.repackCandidates()
        #expect(candidates == [RepackCandidate(trackID: id, versionID: "v1", relativePath: "Music/v1.caf", codec: .opus,
                                               kbps: 137, step: .transparent, sizeBytes: 3_876_625, durationMs: 225_000,
                                               createdAt: candidates[0].createdAt, sourceKbps: 137, sourceLossless: false)])
        #expect(try store.totalCurrentBytes() == 3_876_625)
    }

    @Test func pendingTracksAreNotCandidates() throws {
        let store = try store()
        _ = try add(store, "v1", videoID: "aaaaaaaaaaa")
        try store.db.write { db in
            try db.execute(sql: """
                INSERT INTO track (id, title, duration_ms, status, created_at) VALUES ('p1', 'Ждёт', 0, 'pending', '2026-12-06T10:00:00Z')
                """)
        }
        #expect(try store.repackCandidates().map(\.versionID) == ["v1"])
    }

    @Test func listeningStatsSumThePlays() throws {
        let store = try store()
        let id = try add(store, "v1", videoID: "aaaaaaaaaaa")
        #expect(try store.listeningStats().isEmpty)
        try store.db.write { db in
            for (n, (at, seconds)) in [("2026-12-01T10:00:00.000Z", 120.5), ("2026-12-03T10:00:00.000Z", 30.0)].enumerated() {
                try db.execute(sql: """
                    INSERT INTO plays (id, track_id, title, started_at, played_seconds, end_reason, source)
                    VALUES (?, ?, 'Звезда', ?, ?, 'finished', 'library')
                    """, arguments: ["p\(n)", id, at, seconds])
            }
            try db.execute(sql: """
                INSERT INTO plays (id, stream_id, title, started_at, played_seconds, end_reason, source)
                VALUES ('s1', 'youtube:x', 'Поток', '2026-12-04T10:00:00.000Z', 99, 'finished', 'stream')
                """)
        }
        #expect(try store.listeningStats() == [id: ListenStat(listenedMs: 150_500, lastPlayedAt: "2026-12-03T10:00:00.000Z")])
    }

    @Test func replaceSwapsVersionKeepsTrackAndRemovesOldFile() throws {
        let store = try store()
        let id = try add(store, "v1", videoID: "aaaaaaaaaaa")
        let before = try #require(try store.trackDetails(id: id))
        try store.replaceVersion(trackID: id, oldVersionID: "v1", with: compact(store, id: "v2"))

        let after = try #require(try store.trackDetails(id: id))
        #expect(after.kbps == 96 && after.codec == .opus && after.mode == .encode && after.sizeBytes == 2_000)
        #expect(after.fileRelativePath == "Music/v2.caf")
        #expect(after.gainDB == before.gainDB && after.loudnessLUFS == before.loudnessLUFS)   // уровень не сдвинулся
        let versions = try store.db.read { try Row.fetchAll($0, sql: "SELECT id, is_current, step FROM file_version") }
        #expect(versions.count == 1)
        #expect(versions.first?["id"] == "v2" && versions.first?["step"] == "compact")
        #expect(!exists(store, "Music/v1.caf"))
        #expect(exists(store, "Music/v2.caf"))
        #expect(try store.referencedRelativePaths() == ["Music/v2.caf"])
    }

    @Test func staleVersionIsRefusedAndNothingChanges() throws {
        let store = try store()
        let id = try add(store, "v1", videoID: "aaaaaaaaaaa")
        try store.replaceVersion(trackID: id, oldVersionID: "v1", with: compact(store, id: "v2"))
        // второй прогон с устаревшим планом: версии v1 уже нет
        let stale = try compact(store, id: "v3")
        #expect(throws: LibraryError.versionChanged(id)) {
            try store.replaceVersion(trackID: id, oldVersionID: "v1", with: stale)
        }
        #expect(!exists(store, "Music/v3.caf"))
        #expect(exists(store, "Music/v2.caf"))
        #expect(try store.trackDetails(id: id)?.fileRelativePath == "Music/v2.caf")
        #expect(try store.db.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM file_version") } == 1)
    }

    @Test func analysisAndMashupClipsFollowTheNewVersion() throws {
        let store = try store()
        let id = try add(store, "v1", videoID: "aaaaaaaaaaa")
        try store.saveAnalysis(AnalysisRecord(fileVersionID: "v1", trackID: id, analyzer: "dsp-1", analyzerVersion: 1,
                                              tempoBPM: 100, tempoConfidence: 0.7, firstDownbeatSeconds: 0.18, meter: 4,
                                              downbeatConfidence: 0.3, keyPitchClass: 0, keyMode: "major",
                                              keyConfidence: 0.2, userTempoFix: "x2", userDownbeatShift: 1,
                                              features: Data([1, 2, 3])))
        var project = MashupRecordTests.project()
        project.lanes[0].clips[0].sourceTrackID = id
        project.lanes[0].clips[0].sourceFileVersionID = "v1"
        try store.saveMashupProject(project)

        try store.replaceVersion(trackID: id, oldVersionID: "v1", with: compact(store, id: "v2"))

        let analysis = try #require(try store.currentAnalysis(trackID: id))
        #expect(analysis.fileVersionID == "v2" && analysis.tempoBPM == 100)
        #expect(analysis.userTempoFix == "x2" && analysis.userDownbeatShift == 1)
        #expect(try store.filesNeedingAnalysis(limit: 5).isEmpty)               // догонять нечего
        let clip = try #require(try store.mashupProject(id: project.id)?.lanes[0].clips[0])
        #expect(clip.sourceFileVersionID == "v2")
        #expect(try store.fileVersionPath(id: "v2") != nil)
    }

    @Test func oneCurrentVersionPerTrackHolds() throws {
        let store = try store()
        let a = try add(store, "v1", videoID: "aaaaaaaaaaa")
        let b = try add(store, "w1", videoID: "bbbbbbbbbbb")
        try store.replaceVersion(trackID: a, oldVersionID: "v1", with: compact(store, id: "v2"))
        try store.replaceVersion(trackID: b, oldVersionID: "w1", with: compact(store, id: "w2"))
        let rows = try store.db.read {
            try Row.fetchAll($0, sql: "SELECT track_id, COUNT(*) AS n FROM file_version WHERE is_current = 1 GROUP BY track_id")
        }
        #expect(rows.count == 2 && rows.allSatisfy { ($0["n"] as Int) == 1 })
        #expect(try store.totalCurrentBytes() == 4_000)
    }
}
