import AVFoundation
import Foundation
import Synchronization
import Testing
import Core
import Library
@testable import Player

/// Прослушка потоком: вместо googlevideo — локальная фикстура AAC 10 с (AVPlayer играет file:// так же, как https://).
@MainActor
@Suite(.cleansTemp)
struct StreamPlaybackTests {
    static let fixture = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Packer/Tests/PackerTests/Fixtures/aac-10s.m4a")
    static let cover = URL(string: "https://lh3.googleusercontent.com/abc=w544-h544-l90-rj")!

    static func item(url: URL = fixture, artworkURL: URL? = cover) -> StreamItem {
        StreamItem(id: "youtube:xK3pQ9mZ2aB", title: "Звезда по имени Солнце", artist: "Кино",
                   album: "Звезда по имени Солнце", durationSeconds: 225, url: url, artworkURL: artworkURL)
    }

    func makeLibrary() throws -> (StoragePaths, [LibraryTrack]) {
        let root = TempFiles.url("player")
        let paths = StoragePaths(root: root)
        try paths.createDirectories()
        try FileManager.default.copyItem(at: Self.fixture, to: paths.musicDir.appending(path: "a.m4a"))
        let track = LibraryTrack(id: "a", title: "Трек a", artistName: "Артист", albumTitle: "Альбом",
                                 durationMs: 10_000, gainDB: -5.1, createdAt: "2026-12-05T18:02:11Z",
                                 provider: .youtube, providerID: "a", fileRelativePath: "Music/a.m4a",
                                 codec: .aac, kbps: 129, sizeBytes: 160_000, coverSHA256: "c0ffee", coverTintHex: nil)
        return (paths, [track])
    }

    /// Фейковая загрузка обложки: пишет запросы, отвечает пустым PNG-заголовком.
    final class ArtworkServer: Sendable {
        let requests = Mutex<[URLRequest]>([])
        var transport: PlayerEngine.ArtworkTransport {
            { request in
                self.requests.withLock { $0.append(request) }
                return (Data([0x89, 0x50, 0x4E, 0x47]), HTTPURLResponse(url: request.url!, statusCode: 200,
                                                                         httpVersion: nil, headerFields: nil)!)
            }
        }
    }

    /// Сервер на 127.0.0.1: принимает соединения и молчит — так выглядит зависшее соединение с googlevideo.
    final class SilentServer {
        private let listener: Int32
        private var clients: [Int32] = []
        let url: URL

        init() throws {
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let bound = withUnsafeMutablePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(fd, $0, length) == 0 && getsockname(fd, $0, &length) == 0
                }
            }
            guard fd >= 0, bound, listen(fd, 8) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else {
                close(fd)
                throw POSIXError(.EADDRNOTAVAIL)
            }
            listener = fd
            url = URL(string: "http://127.0.0.1:\(UInt16(bigEndian: address.sin_port))/videoplayback.m4a")!
        }

        /// Принять ждущие соединения (ответа не будет) и сказать, сколько их было всего.
        func connections() -> Int {
            while true {
                let client = accept(listener, nil, nil)
                guard client >= 0 else { break }
                clients.append(client)
            }
            return clients.count
        }

        deinit { (clients + [listener]).forEach { close($0) } }
    }

    /// Отметка «вызов вернулся» для задачи, которую нельзя дождаться без риска зависнуть.
    final class Done: Sendable {
        private let flag = Mutex(false)
        func mark() { flag.withLock { $0 = true } }
        var isMarked: Bool { flag.withLock { $0 } }
    }

    func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition() {
            guard ContinuousClock.now < deadline else { Issue.record("не дождались"); return }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test func streamPlaysWithoutLibraryTrack() async throws {
        let (paths, _) = try makeLibrary()
        let engine = PlayerEngine(paths: paths)
        engine.artworkTransport = ArtworkServer().transport
        await engine.playStream(Self.item())
        #expect(engine.current == nil)
        #expect(engine.failure == nil)
        #expect(engine.isPlaying)
        #expect(engine.nowPlaying == NowPlayingInfo(id: "youtube:xK3pQ9mZ2aB", title: "Звезда по имени Солнце",
                                                    artist: "Кино", album: "Звезда по имени Солнце",
                                                    durationSeconds: 225, artwork: .remote(Self.cover), isStream: true))
        engine.togglePlayPause()
        #expect(!engine.isPlaying)
        engine.togglePlayPause()
        #expect(engine.isPlaying)
        engine.next()                                   // у потока нет следующего: ничего не происходит
        #expect(engine.nowPlaying?.isStream == true)
        engine.pause()
    }

    /// AVPlayer у itag 140 считает длительность ~2× настоящей (575.7 с при dur=287.879) и играл бы тишину дальше
    /// конца. Точная длительность YouTube (dur) — конец потока: элемент доигрывает по ней.
    @Test func streamEndsAtItsExactDuration() async throws {
        let (paths, _) = try makeLibrary()
        let engine = PlayerEngine(paths: paths)
        let item = StreamItem(id: "youtube:xK3pQ9mZ2aB", title: "Звезда по имени Солнце", artist: "Кино",
                              durationSeconds: 1.5, durationIsExact: true, url: Self.fixture, artworkURL: nil)
        let started = ContinuousClock.now
        await engine.playStream(item)
        let playing = try #require(engine.currentPlayerItem)
        #expect(playing.forwardPlaybackEndTime == CMTime(seconds: 1.5, preferredTimescale: 1_000))
        // Фикстура 10 с, а поток кончается по точной длительности: элемент уходит из плеера, игра стоит.
        let deadline = ContinuousClock.now + .seconds(6)
        while engine.currentPlayerItem != nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(engine.currentPlayerItem == nil)
        #expect(ContinuousClock.now - started < .seconds(5))
        try await waitUntil { !engine.isPlaying }
        #expect(engine.elapsedSeconds <= 1.6)
    }

    /// Длительность из поиска (целые секунды «4:48») — не точная: обрезать по ней нельзя.
    @Test func roughDurationDoesNotCutTheStream() async throws {
        let (paths, _) = try makeLibrary()
        let engine = PlayerEngine(paths: paths)
        await engine.playStream(Self.item(artworkURL: nil))   // durationSeconds 225, не точная
        let playing = try #require(engine.currentPlayerItem)
        #expect(!playing.forwardPlaybackEndTime.isValid)
        engine.pause()
    }

    @Test func streamElapsedAndSeekWork() async throws {
        let (paths, _) = try makeLibrary()
        let engine = PlayerEngine(paths: paths)
        await engine.playStream(Self.item(artworkURL: nil))
        #expect(engine.nowPlaying?.artwork == NowPlayingArtwork.none)
        await engine.seek(to: 4)
        #expect(abs(engine.elapsedSeconds - 4) < 0.5)
        await engine.previous()                         // для потока «назад» — в начало
        #expect(engine.elapsedSeconds < 1)
        engine.pause()
    }

    @Test func libraryTrackIsNowPlayingWithLibraryArtwork() async throws {
        let (paths, tracks) = try makeLibrary()
        let engine = PlayerEngine(paths: paths)
        #expect(engine.nowPlaying == nil)
        await engine.play(tracks, startAt: 0)
        #expect(engine.nowPlaying == NowPlayingInfo(id: "a", title: "Трек a", artist: "Артист", album: "Альбом",
                                                    durationSeconds: 10, artwork: .library(sha256: "c0ffee"),
                                                    isStream: false))
        engine.pause()
    }

    @Test func libraryPlayAfterStreamReplacesIt() async throws {
        let (paths, tracks) = try makeLibrary()
        let engine = PlayerEngine(paths: paths)
        await engine.playStream(Self.item(artworkURL: nil))
        await engine.play(tracks, startAt: 0)
        #expect(engine.current?.id == "a")
        #expect(engine.nowPlaying?.isStream == false)
        #expect(engine.nowPlaying?.id == "a")
        await engine.playStream(Self.item(artworkURL: nil))
        #expect(engine.current == nil && engine.queue.isEmpty)
        #expect(engine.nowPlaying?.isStream == true)
        engine.pause()
    }

    @Test func brokenStreamSetsFailure() async throws {
        let (paths, _) = try makeLibrary()
        let engine = PlayerEngine(paths: paths)
        let missing = Self.item(url: URL(filePath: "/nonexistent-\(UUID().uuidString)/stream.m4a"), artworkURL: nil)
        await engine.playStream(missing)
        #expect(engine.failure == .streamFailed(id: "youtube:xK3pQ9mZ2aB", network: false))
        #expect(engine.failure?.message == "Поток не воспроизводится")
        #expect(!engine.isPlaying)
        #expect(engine.nowPlaying?.id == "youtube:xK3pQ9mZ2aB")   // что не сыграло — видно
        await engine.playStream(Self.item(artworkURL: nil))
        #expect(engine.failure == nil)                             // новый поток стирает ошибку
        engine.pause()
    }

    // Ожидание готовности потока (ревью, Minor 2): дедлайн, брошенный ассет перестаёт грузиться, отмена — не ошибка.

    @Test func stalledStreamFailsAtTheDeadline() async throws {
        let (paths, _) = try makeLibrary()
        let engine = PlayerEngine(paths: paths)
        engine.streamReadyTimeout = .milliseconds(500)
        let server = try SilentServer()
        let done = Done()
        Task { await engine.playStream(Self.item(url: server.url, artworkURL: nil)); done.mark() }
        try await waitUntil { server.connections() > 0 }            // соединение есть, ответа нет
        try await waitUntil { done.isMarked }                        // дедлайн, а не таймаут самого AVFoundation
        #expect(engine.failure == .streamFailed(id: "youtube:xK3pQ9mZ2aB", network: true))
        #expect(engine.failure?.message == "YouTube не отвечает — проверь сеть или VPN")
        #expect(!engine.isPlaying)
        #expect(engine.nowPlaying?.isStream == true)                 // что не сыграло — видно
    }

    @Test func supersededStreamStopsLoadingAtOnce() async throws {
        let (paths, _) = try makeLibrary()
        let engine = PlayerEngine(paths: paths)                      // дедлайн по умолчанию: дольше любого ожидания здесь
        let server = try SilentServer()
        let done = Done()
        Task { await engine.playStream(Self.item(url: server.url, artworkURL: nil)); done.mark() }
        try await waitUntil { server.connections() > 0 }
        await engine.playStream(Self.item(artworkURL: nil))          // другой поток: прежний ассет бросает загрузку
        try await waitUntil { done.isMarked }
        #expect(engine.failure == nil)
        #expect(engine.isPlaying)
        #expect((engine.currentPlayerItem?.asset as? AVURLAsset)?.url == Self.fixture)
        engine.pause()
    }

    @Test func cancelledStreamWaitIsNotAFailure() async throws {
        let (paths, _) = try makeLibrary()
        let engine = PlayerEngine(paths: paths)
        let server = try SilentServer()
        let done = Done()
        let listening = Task { await engine.playStream(Self.item(url: server.url, artworkURL: nil)); done.mark() }
        try await waitUntil { server.connections() > 0 }
        listening.cancel()                                           // вызывающий передумал (тап по другой строке)
        try await waitUntil { done.isMarked }
        #expect(engine.failure == nil)                               // отмена — не «Поток не воспроизводится»
        #expect(!engine.isPlaying)
        #expect(engine.nowPlaying?.isStream == true)
    }

    @Test func networkStreamErrorsSayCheckNetworkOrVPN() {
        let direct = PlayerError.stream(id: "s", error: URLError(.notConnectedToInternet))
        #expect(direct == .streamFailed(id: "s", network: true))
        #expect(direct.message == "YouTube не отвечает — проверь сеть или VPN")
        // AVFoundation заворачивает сетевую ошибку в свою: ищем URLError в цепочке NSUnderlyingErrorKey.
        let wrapped = NSError(domain: "AVFoundationErrorDomain", code: -11_800,
                              userInfo: [NSUnderlyingErrorKey: NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)])
        #expect(PlayerError.stream(id: "s", error: wrapped) == .streamFailed(id: "s", network: true))
        let other = NSError(domain: "AVFoundationErrorDomain", code: -11_828)
        #expect(PlayerError.stream(id: "s", error: other) == .streamFailed(id: "s", network: false))
        #expect(PlayerError.stream(id: "s", error: nil) == .streamFailed(id: "s", network: false))
        #expect(direct.trackID == "s")
    }

    @Test func artworkIsFetchedOnceWithoutCookies() async throws {
        let (paths, _) = try makeLibrary()
        let engine = PlayerEngine(paths: paths)
        let server = ArtworkServer()
        engine.artworkTransport = server.transport
        await engine.playStream(Self.item())
        try await waitUntil { server.requests.withLock { $0.count } == 1 }
        await engine.playStream(Self.item())
        try await Task.sleep(for: .milliseconds(100))
        let requests = server.requests.withLock { $0 }
        #expect(requests.count == 1)
        #expect(requests.first?.url == Self.cover)
        #expect(requests.first?.httpShouldHandleCookies == false)
        engine.pause()
    }

    @Test func lockScreenGetsStreamInfoAndRepublishesWhenArtworkArrives() async throws {
        let (paths, _) = try makeLibrary()
        let engine = PlayerEngine(paths: paths)
        engine.artworkTransport = ArtworkServer().transport
        var published: [NowPlayingInfo?] = []
        engine.nowPlayingSink = { info, _, _ in published.append(info) }
        await engine.playStream(Self.item())
        try await waitUntil { engine.hasRemoteArtwork(for: Self.cover) }
        try await waitUntil { published.count >= 2 }
        #expect(published.allSatisfy { $0?.title == "Звезда по имени Солнце" && $0?.isStream == true })
        engine.pause()
    }
}
