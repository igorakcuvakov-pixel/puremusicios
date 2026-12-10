import Foundation
import GRDB
import Testing
import Core
@testable import Library

/// Текст у трека (план 13, решение 3): записать и заменить; «нет текста» тоже хранится; только у трека с файлом;
/// удаляется вместе с треком. Строки придуманы.
@Suite(.serialized)
struct LyricsStoreTests {
    static let t0 = Date(timeIntervalSince1970: 1_796_493_700)
    static let record = LyricsRecord(lrclibID: 42, synced: "[00:01.00]Первая строка\n[00:05.00]Ёлки зелёные",
                                     plain: "Первая строка\nЁлки зелёные", instrumental: false)

    /// Библиотека во временной папке; папка удаляется после теста.
    func withStore(_ body: (LibraryStore) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "lyrics-\(UUID().uuidString)",
                                                                    directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(try LibraryStore(paths: StoragePaths(root: root)))
    }

    func saved(_ store: LibraryStore, video: String = "v1") throws -> String {
        let file = try makeTemporaryFile(store, name: "f-\(video)")
        return try store.commitVersion(.sample(id: "f-\(video)", temporaryURL: file), newTrack: .kino(videoID: video))
    }

    func count(_ store: LibraryStore, _ table: String) throws -> Int {
        try store.db.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM \(table)") ?? -1 }
    }

    @Test func savesReadsAndReplaces() throws {
        try withStore { store in
            let id = try saved(store)
            #expect(try store.lyrics(trackID: id) == nil)
            try store.saveLyrics(Self.record, trackID: id, at: Self.t0)
            #expect(try store.lyrics(trackID: id) == Self.record)
            #expect(try store.db.read { try String.fetchOne($0, sql: "SELECT fetched_at FROM track_lyrics") }
                    == "2026-12-05T18:01:40Z")
            #expect(try store.db.read {
                try String.fetchOne($0, sql: "SELECT text FROM lyrics_fts WHERE track_id = ?", arguments: [id])
            } == "первая строка\nелки зеленые")
            try store.saveLyrics(.notFound, trackID: id, at: Self.t0 + 60)       // «Поискать ещё раз» — ничего
            #expect(try store.lyrics(trackID: id) == .notFound)
            #expect(try count(store, "track_lyrics") == 1)
            #expect(try count(store, "lyrics_fts") == 0)                          // искать нечего
        }
    }

    @Test func onlyATrackWithAFileKeepsLyrics() throws {
        try withStore { store in
            let pending = try store.place(PendingTrack(provider: .youtube, providerID: "p1", title: "Ожидает",
                                                       artistName: "Кино", albumTitle: nil, durationMs: 200_000,
                                                       thumbnailURL: nil), in: .liked, at: Self.t0).trackID
            #expect(throws: LibraryError.trackNotFound(pending)) { try store.saveLyrics(Self.record, trackID: pending) }
            #expect(throws: LibraryError.trackNotFound("нет-такого")) {
                try store.saveLyrics(Self.record, trackID: "нет-такого")
            }
            #expect(try count(store, "track_lyrics") == 0)
            #expect(try count(store, "lyrics_fts") == 0)
        }
    }

    @Test func deletingTheTrackDeletesItsLyrics() throws {
        try withStore { store in
            let id = try saved(store)
            let other = try saved(store, video: "v2")
            try store.saveLyrics(Self.record, trackID: id, at: Self.t0)
            try store.saveLyrics(Self.record, trackID: other, at: Self.t0)
            try store.deleteTrack(id: id)
            #expect(try store.lyrics(trackID: id) == nil)
            #expect(try count(store, "track_lyrics") == 1)
            #expect(try count(store, "lyrics_fts") == 1)
            #expect(try store.lyrics(trackID: other) == Self.record)
        }
    }
}
