import Foundation
import GRDB
import Synchronization
import Testing
import Core
@testable import Library

/// «Скачать из другого источника…» в базе: новый звук у того же трека — лайк, плейлисты, журнал, текст, обложка
/// и дата добавления остаются; отказ ничего не трогает.
@Suite(.serialized, .cleansTemp)
struct ReplaceAudioTests {
    func store() throws -> LibraryStore {
        try LibraryStore(paths: StoragePaths(root: TempFiles.url("replace-audio")))
    }

    func add(_ store: LibraryStore, _ version: String, videoID: String = "xK3pQ9mZ2aB",
             cover: CoverRecord? = .sample()) throws -> String {
        try store.commitVersion(.sample(id: version, temporaryURL: makeTemporaryFile(store, name: version, bytes: 4_000)),
                                newTrack: .kino(videoID: videoID, cover: cover))
    }

    /// Звук того же трека с Яндекса: MP3 320 → Opus, громче, на 3 с длиннее.
    func yandexAudio(_ store: LibraryStore, id: String, providerID: String = "38633712",
                     cover: CoverRecord? = nil) throws -> ReplacementAudio {
        let version = PackedVersion(id: id, temporaryURL: try makeTemporaryFile(store, name: id, bytes: 3_000),
                                    codec: .opus, kbps: 160, mode: .encode, step: .transparent, sizeBytes: 3_000,
                                    loudnessLUFS: -7.2, peakDB: -0.1, gainDB: -6.8)
        let passport = Passport(provider: .yandex, providerID: providerID,
                                source: SourceInfo(codec: .mp3, container: .mp3, kbps: 320, lossless: false, sampleRate: 0),
                                fetchedAt: Date(timeIntervalSince1970: 1_796_600_000))
        return ReplacementAudio(version: version, passport: passport, durationMs: 228_000, cover: cover)
    }

    func exists(_ store: LibraryStore, _ relative: String) -> Bool {
        FileManager.default.fileExists(atPath: store.paths.url(forRelativePath: relative).path(percentEncoded: false))
    }

    func musicFiles(_ store: LibraryStore) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: store.paths.musicDir.path(percentEncoded: false)).sorted()
    }

    @Test func targetDescribesTheCurrentVersion() throws {
        let store = try store()
        let id = try add(store, "v1")
        #expect(try store.audioReplaceTarget(trackID: id)
                == AudioReplaceTarget(trackID: id, versionID: "v1", sourceKey: "youtube:xK3pQ9mZ2aB", kind: .music,
                                      hasCover: true))
        #expect(try store.audioReplaceTarget(trackID: "нет такого") == nil)
        let bare = try add(store, "v2", videoID: "bbbbbbbbbbb", cover: nil)
        #expect(try store.audioReplaceTarget(trackID: bare)?.hasCover == true)      // обложка альбома первого трека
    }

    @Test func replaceKeepsIdentityAndSwapsSource() throws {
        let store = try store()
        let id = try add(store, "v1")
        try store.place(trackID: id, in: .liked, at: Date(timeIntervalSince1970: 1_796_500_000))
        let playlist = try store.createPlaylist(name: "Дорога")
        try store.place(trackID: id, in: .playlist(playlist))
        try store.saveLyrics(LyricsRecord(lrclibID: 7, synced: nil, plain: "строка один", instrumental: false), trackID: id)
        try store.db.write { db in
            try db.execute(sql: """
                INSERT INTO plays (id, track_id, title, started_at, played_seconds, end_reason, source)
                VALUES ('p1', ?, 'Звезда', '2026-12-01T10:00:00.000Z', 120, 'finished', 'library')
                """, arguments: [id])
            try db.execute(sql: """
                INSERT INTO track_analysis (file_version_id, track_id, analyzer, analyzer_version, features, created_at)
                VALUES ('v1', ?, 'dsp-1', 1, x'00', '2026-12-01T10:00:00Z')
                """, arguments: [id])
            try db.execute(sql: """
                INSERT INTO mashup_project (id, title, bpm, created_at, updated_at) VALUES ('m1', 'М', 120, 'x', 'x');
                INSERT INTO mashup_lane (id, project_id, position, kind, name) VALUES ('l1', 'm1', 0, 'audio', 'Л');
                """)
            try db.execute(sql: """
                INSERT INTO mashup_clip (id, lane_id, position, source_track_id, source_file_version_id, source_title,
                                         in_s, out_s, at_beat)
                VALUES ('c1', 'l1', 0, ?, 'v1', 'Звезда', 0, 10, 0)
                """, arguments: [id])
        }
        let before = try #require(try store.allTracks().first)

        try store.replaceAudio(trackID: id, oldVersionID: "v1", with: yandexAudio(store, id: "v2", cover: .sample(sha256: "ff")))

        let after = try #require(try store.allTracks().first)
        #expect(try store.allTracks().count == 1)
        #expect(after.id == id && after.title == before.title && after.artistName == before.artistName)
        #expect(after.albumTitle == before.albumTitle && after.createdAt == before.createdAt)
        #expect(after.coverSHA256 == before.coverSHA256)                  // своя обложка осталась
        #expect(after.provider == .yandex && after.providerID == "38633712")
        #expect(after.fileRelativePath == "Music/v2.caf" && after.kbps == 160 && after.durationMs == 228_000)
        #expect(after.gainDB == -6.8 && after.peakDB == -0.1)                // громкость — нового файла
        let details = try #require(try store.trackDetails(id: id))
        #expect(details.source == SourceInfo(codec: .mp3, container: .mp3, kbps: 320, lossless: false, sampleRate: 0))
        #expect(details.loudnessLUFS == -7.2)
        #expect(try store.shelf().liked.map(\.id) == [id])
        #expect(try store.shelf().playlist(playlist)?.items.map(\.id) == [id])
        #expect(try store.lyrics(trackID: id)?.plain == "строка один")
        #expect(try store.listeningStats()[id]?.listenedMs == 120_000)
        #expect(try store.trackID(provider: .yandex, providerID: "38633712") == id)
        #expect(try store.trackID(provider: .youtube, providerID: "xK3pQ9mZ2aB") == nil)
        let rows = try store.db.read { db in
            (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM track_analysis") ?? -1,
             try String.fetchOne(db, sql: "SELECT source_file_version_id FROM mashup_clip WHERE id = 'c1'"),
             try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM file_version") ?? -1)
        }
        #expect(rows.0 == 0)                    // анализ старого звука убран: новый посчитает упаковка или догон
        #expect(rows.1 == "v2")                 // клип миксапа — на новой версии
        #expect(rows.2 == 1)
        #expect(try musicFiles(store) == ["v2.caf"])
    }

    /// Замена отдаёт трек, каким он стал, и прежние файл, длительность и источник; keepingOldFile — старый файл
    /// остаётся на диске (его может держать плеер), пока его не уберёт `removeReplacedFile`.
    @Test func replaceCanKeepTheOldFileForThePlayer() throws {
        let store = try store()
        let id = try add(store, "v1")
        let replaced = try store.replaceAudio(trackID: id, oldVersionID: "v1", with: yandexAudio(store, id: "v2"),
                                              keepingOldFile: true)
        #expect(replaced.track == (try store.allTracks().first))
        #expect(replaced.track.id == id && replaced.track.fileRelativePath == "Music/v2.caf")
        #expect(replaced.track.durationMs == 228_000 && replaced.track.provider == .yandex)
        #expect(replaced.oldRelativePath == "Music/v1.caf")
        #expect(replaced.oldDurationMs == 225_000)
        #expect(replaced.oldSourceKey == "youtube:xK3pQ9mZ2aB")
        #expect(try musicFiles(store) == ["v1.caf", "v2.caf"])         // старый ещё на месте
        #expect(try store.referencedRelativePaths().contains("Music/v1.caf") == false)  // сирота для StartupSweep
        store.removeReplacedFile(replaced)
        #expect(try musicFiles(store) == ["v2.caf"])
        store.removeReplacedFile(replaced)                              // уже нет — молча
    }

    /// Ретранслятор замены: обработчик получает замену и его ждут; без обработчика — сразу.
    @Test func relayWaitsForItsHandler() async throws {
        let relay = AudioSwapRelay()
        let store = try store()
        let id = try add(store, "v1")
        let replaced = try store.replaceAudio(trackID: id, oldVersionID: "v1", with: yandexAudio(store, id: "v2"),
                                              keepingOldFile: true)
        #expect(await relay.release(replaced))                          // без обработчика — сразу
        let seen = Mutex<[String]>([])
        relay.connect { swap in
            try? await Task.sleep(for: .milliseconds(30))
            seen.withLock { $0.append(swap.oldRelativePath) }
        }
        #expect(await relay.release(replaced))
        #expect(seen.withLock { $0 } == ["Music/v1.caf"])
        // Обработчик завис — ждут не дольше предела и честно говорят «не отпустил».
        relay.connect(within: .milliseconds(50)) { _ in try? await Task.sleep(for: .seconds(5)) }
        let started = ContinuousClock.now
        #expect(await relay.release(replaced) == false)
        #expect(ContinuousClock.now - started < .seconds(2))
    }

    /// Ожидающий записался сам за миг до «стопа»: запись выбранного видит его в той же транзакции — ничего не пишет,
    /// файл снова во временном (им заменят звук того трека). Нет такого — обычная запись.
    @Test func commitUnlessSavedSeesAPendingThatSavedItself() throws {
        let store = try store()
        let id = try add(store, "v1")
        let temporary = try makeTemporaryFile(store, name: "v2", bytes: 2_000)
        let outcome = try store.commitVersion(.sample(id: "v2", temporaryURL: temporary),
                                              newTrack: .kino(videoID: "zzzzzzzzzzz", cover: nil),
                                              unlessSaved: (.youtube, "xK3pQ9mZ2aB"))
        #expect(outcome == .alreadySaved(trackID: id))
        #expect(FileManager.default.fileExists(atPath: temporary.path(percentEncoded: false)))
        #expect(try musicFiles(store) == ["v1.caf", temporary.lastPathComponent].sorted())   // v2.caf не появился
        #expect(try store.allTracks().map(\.id) == [id])
        let saved = try store.commitVersion(.sample(id: "v2", temporaryURL: temporary),
                                            newTrack: .kino(videoID: "zzzzzzzzzzz", cover: nil),
                                            unlessSaved: (.yandex, "555"))
        guard case .saved(let other) = saved else {
            Issue.record("не записался: \(saved)")
            return
        }
        #expect(Set(try store.allTracks().map(\.id)) == [id, other])
    }

    /// Обложки не было ни у трека, ни у альбома — берётся новая (на альбом).
    @Test func coverIsTakenOnlyWhenThereWasNone() throws {
        let store = try store()
        let id = try add(store, "v1", cover: nil)
        try store.replaceAudio(trackID: id, oldVersionID: "v1", with: yandexAudio(store, id: "v2", cover: .sample(sha256: "ff")))
        #expect(try store.allTracks().first?.coverSHA256 == "ff")
        #expect(try store.albums().first?.coverSHA256 == "ff")
    }

    /// Версия уже другая (перепаковка успела раньше): отказ, новый файл убран, старый трек и файл целы.
    @Test func staleVersionRollsBack() throws {
        let store = try store()
        let id = try add(store, "v1")
        #expect(throws: LibraryError.versionChanged(id)) {
            try store.replaceAudio(trackID: id, oldVersionID: "old", with: try yandexAudio(store, id: "v2"))
        }
        #expect(try musicFiles(store) == ["v1.caf"])
        let track = try #require(try store.allTracks().first)
        #expect(track.provider == .youtube && track.fileRelativePath == "Music/v1.caf" && track.durationMs == 225_000)
    }

    /// Этот источник уже у другого трека: отказ, оба трека как были.
    @Test func sourceOfAnotherTrackIsRefused() throws {
        let store = try store()
        let id = try add(store, "v1")
        let other = try store.commitVersion(
            .sample(id: "o1", temporaryURL: makeTemporaryFile(store, name: "o1")),
            newTrack: NewTrack(title: "Другая", artistName: "Кино", albumTitle: nil, durationMs: 1_000,
                               passport: Passport(provider: .yandex, providerID: "38633712",
                                                  source: SourceInfo(codec: .mp3, container: .mp3, kbps: 320,
                                                                     lossless: false, sampleRate: 0),
                                                  fetchedAt: .now),
                               cover: nil))
        #expect(throws: LibraryError.sourceTaken("yandex:38633712")) {
            try store.replaceAudio(trackID: id, oldVersionID: "v1", with: try yandexAudio(store, id: "v2"))
        }
        #expect(try musicFiles(store) == ["o1.caf", "v1.caf"])
        #expect(try store.trackID(provider: .youtube, providerID: "xK3pQ9mZ2aB") == id)
        #expect(try store.trackID(provider: .yandex, providerID: "38633712") == other)
    }

    @Test func deletedTrackIsRefused() throws {
        let store = try store()
        let id = try add(store, "v1")
        try store.deleteTrack(id: id)
        #expect(throws: LibraryError.trackNotFound(id)) {
            try store.replaceAudio(trackID: id, oldVersionID: "v1", with: try yandexAudio(store, id: "v2"))
        }
        #expect(try musicFiles(store).isEmpty)
    }
}
