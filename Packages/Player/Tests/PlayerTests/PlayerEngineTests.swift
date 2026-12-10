import Foundation
import MediaPlayer
import Testing
import Core
import Library
@testable import Player

@MainActor
@Suite(.cleansTemp)
struct PlayerEngineTests {
    /// Две копии фикстуры AAC 10 с из пакета Packer в Music временной библиотеки.
    func makeLibrary() throws -> (StoragePaths, [LibraryTrack]) {
        let root = TempFiles.url("player")
        let paths = StoragePaths(root: root)
        try paths.createDirectories()
        let fixture = URL(filePath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Packer/Tests/PackerTests/Fixtures/aac-10s.m4a")
        var tracks: [LibraryTrack] = []
        for id in ["a", "b"] {
            try FileManager.default.copyItem(at: fixture, to: paths.musicDir.appending(path: "\(id).m4a"))
            tracks.append(LibraryTrack(id: id, title: "Трек \(id)", artistName: "Артист", albumTitle: nil,
                                       durationMs: 10_000, gainDB: -5.1, createdAt: "2026-12-05T18:02:11Z",
                                       provider: .youtube, providerID: id, fileRelativePath: "Music/\(id).m4a",
                                       codec: .aac, kbps: 129, sizeBytes: 160_000, coverSHA256: nil, coverTintHex: nil))
        }
        return (paths, tracks)
    }

    @Test func volumeOnlyAttenuates() {
        #expect(abs(PlayerEngine.volume(forGainDB: -5.1) - 0.556) <= 0.001)   // Example A
        #expect(PlayerEngine.volume(forGainDB: 0) == 1)
        #expect(PlayerEngine.volume(forGainDB: 5) == 1)                       // тихие не поднимаем
    }

    @Test func queueGoesForwardAndBack() async throws {
        let (paths, tracks) = try makeLibrary()
        let engine = PlayerEngine(paths: paths)
        await engine.play(tracks, startAt: 0)
        #expect(engine.current?.id == "a")
        #expect(engine.isPlaying)
        engine.next()
        #expect(engine.current?.id == "b")
        await engine.previous()
        #expect(engine.current?.id == "a")
        engine.pause()
        #expect(!engine.isPlaying)
    }

    @Test func startsFromTappedTrack() async throws {
        let (paths, tracks) = try makeLibrary()
        let engine = PlayerEngine(paths: paths)
        await engine.play(tracks, startAt: 1)
        #expect(engine.current?.id == "b")
        engine.pause()
    }

    @Test func nowPlayingInfo() {
        let info = NowPlaying.info(title: "Звезда по имени Солнце", artist: "Кино", album: nil,
                                   durationSeconds: 225, elapsedSeconds: 12, rate: 1)
        #expect(info[MPMediaItemPropertyTitle] as? String == "Звезда по имени Солнце")
        #expect(info[MPMediaItemPropertyArtist] as? String == "Кино")
        #expect(info[MPMediaItemPropertyAlbumTitle] == nil)
        #expect(info[MPMediaItemPropertyPlaybackDuration] as? Double == 225)
        #expect(info[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double == 12)
        #expect(info[MPNowPlayingInfoPropertyPlaybackRate] as? Double == 1)
    }

    func removeFile(of track: LibraryTrack, in paths: StoragePaths) throws {
        try FileManager.default.removeItem(at: paths.url(forRelativePath: track.fileRelativePath))
    }

    @Test func gainSetsAudioMix() async throws {
        let (paths, tracks) = try makeLibrary()
        let engine = PlayerEngine(paths: paths)
        let item = try await engine.makeItem(tracks[0])          // gainDB -5.1
        #expect(item.audioMix != nil)
        var loud = tracks[1]
        loud.gainDB = 0
        let plain = try await engine.makeItem(loud)
        #expect(plain.audioMix == nil)
    }

    @Test func missingFileSkipsToNextTrack() async throws {
        let (paths, tracks) = try makeLibrary()
        try removeFile(of: tracks[0], in: paths)
        let engine = PlayerEngine(paths: paths)
        await engine.play(tracks, startAt: 0)
        #expect(engine.failure == .missingFile(trackID: "a"))
        #expect(engine.current?.id == "b")
        #expect(engine.isPlaying)
        engine.pause()
        await engine.play(tracks, startAt: 1)
        #expect(engine.failure == nil)                            // новый play стирает ошибку
        engine.pause()
    }

    @Test func missingLastTrackStopsWithFailure() async throws {
        let (paths, tracks) = try makeLibrary()
        try removeFile(of: tracks[1], in: paths)
        let engine = PlayerEngine(paths: paths)
        await engine.play(tracks, startAt: 1)
        #expect(engine.failure == .missingFile(trackID: "b"))
        #expect(!engine.isPlaying)
        #expect(PlayerError.missingFile(trackID: "b").message == "Файл трека не найден")
        #expect(PlayerError.unplayable(trackID: "b").message == "Трек не воспроизводится")
    }

    @Test func corruptFileIsUnplayable() async throws {
        let (paths, tracks) = try makeLibrary()
        try Data("не аудио".utf8).write(to: paths.url(forRelativePath: tracks[1].fileRelativePath))
        let engine = PlayerEngine(paths: paths)
        await engine.play(tracks, startAt: 1)
        #expect(engine.failure == .unplayable(trackID: "b"))
        #expect(!engine.isPlaying)
    }

    @Test func seekRepublishesNowPlaying() async throws {
        let (paths, tracks) = try makeLibrary()
        let engine = PlayerEngine(paths: paths)
        var published: [Double] = []
        engine.nowPlayingSink = { _, elapsed, _ in published.append(elapsed) }
        await engine.play(tracks, startAt: 0)
        await engine.seek(to: 5)
        #expect(abs((published.last ?? -1) - 5) < 0.5)
        await engine.previous()                                   // больше 3 с: в начало трека
        #expect((published.last ?? -1) < 1)
        engine.pause()
    }

    @Test func pauseDuringStartIsRespected() async throws {
        let (paths, tracks) = try makeLibrary()
        let engine = PlayerEngine(paths: paths)
        let starting = Task { await engine.play(tracks, startAt: 0) }
        await Task.yield()
        engine.pause()
        await starting.value
        #expect(!engine.isPlaying)
    }
}
