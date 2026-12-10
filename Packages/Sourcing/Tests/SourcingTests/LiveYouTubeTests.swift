import Foundation
import Testing
@testable import Sourcing

/// Живая сеть: `PLASTINKA_LIVE=1 swift test --filter Live`. Эти два — страж фолбэка: только YouTubeKit.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["PLASTINKA_LIVE"] == "1", "нужна сеть: PLASTINKA_LIVE=1"))
struct LiveYouTubeTests {
    static let youTubeKitOnly = YouTubeResolver(streamURLs: YouTubeResolver.youTubeKitStreamURLs)

    @Test func resolvesRickAstley() async throws {
        let s = try await Self.youTubeKitOnly.resolve(videoID: "dQw4w9WgXcQ")
        print("LIVE resolve: itag \(s.formatID), \(s.source.kbps) kbps, \(s.contentLength ?? -1) Б, \(s.durationSeconds ?? -1) с")
        #expect(["251", "140"].contains(s.formatID))
        #expect(s.url.host()?.hasSuffix("googlevideo.com") == true)
        #expect((s.contentLength ?? 0) > 1_000_000)
        #expect((200.0...215.0).contains(s.durationSeconds ?? 0))   // 3:32
    }
}

@Suite(.enabled(if: ProcessInfo.processInfo.environment["PLASTINKA_LIVE"] == "1", "нужна сеть: PLASTINKA_LIVE=1"))
struct LivePlayableStreamTests {
    @Test func playableRickAstleyIsAAC140() async throws {
        let s = try await LiveYouTubeTests.youTubeKitOnly.playableStream(videoID: "dQw4w9WgXcQ")
        print("LIVE playable: \(s.url.host() ?? "?"), \(s.durationSeconds ?? -1) с")
        #expect(YouTubeStreamPicker.query(s.url)["itag"] == "140")
        #expect(s.url.host()?.hasSuffix("googlevideo.com") == true)
        #expect((200.0...215.0).contains(s.durationSeconds ?? 0))
    }
}

/// Быстрый путь VISIONOS вживую: visitorData из поиска, player на music.youtube.com, ссылки без n, куски
/// начала/середины/конца отдаются (206), прослушка быстрее 2 с. Рядом — время YouTubeKit на том же треке.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["PLASTINKA_LIVE"] == "1", "нужна сеть: PLASTINKA_LIVE=1"))
struct LiveVisionOSTests {
    static func status(_ url: URL, range: String) async throws -> Int {
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpShouldHandleCookies = false
        request.setValue("bytes=\(range)", forHTTPHeaderField: "Range")
        return (try await URLSession.shared.data(for: request).1 as? HTTPURLResponse)?.statusCode ?? 0
    }

    @Test func fastPathGivesDirectWorkingLinks() async throws {
        let searcher = InnerTubeSearch()
        var songs: [Candidate] = []
        for query in ["radiohead airbag", "кино звезда по имени солнце", "daft punk"] {
            songs += try await searcher.songs(query, limit: 1)
        }
        #expect(searcher.visitor.current != nil)
        let source = YouTubeSource(searcher: searcher)
        let player = InnerTubePlayer(visitor: searcher.visitor)
        for song in songs {
            let urls = try await player.streamURLs(videoID: song.providerID)
            let aac = try YouTubeStreamPicker.playable(from: urls).url
            let q = YouTubeStreamPicker.query(aac)
            #expect(q["c"] == "VISIONOS")
            #expect(q["n"] == nil)
            let clen = try #require(q["clen"].flatMap { Int64($0) })
            let head = try await Self.status(aac, range: "0-1023")
            let mid = try await Self.status(aac, range: "\(clen / 2)-\(clen / 2 + 65_535)")
            let tail = try await Self.status(aac, range: "\(clen - 65_536)-\(clen - 1)")
            #expect(head == 206 && mid == 206 && tail == 206)
            let started = ContinuousClock.now
            let resolution = try await source.resolver.playable(videoID: song.providerID)
            let fast = ContinuousClock.now - started
            #expect(resolution.path == .visionos)
            #expect(fast < .seconds(2))
            print("LIVE visionos «\(song.title)» head/mid/tail \(head)/\(mid)/\(tail), playable \(ResolveLog.seconds(fast)) с "
                  + "path=\(resolution.path.rawValue), save itag \(YouTubeStreamPicker.pick(from: urls)?.formatID ?? "-")")
        }
        let started = ContinuousClock.now
        _ = try await LiveYouTubeTests.youTubeKitOnly.playableStream(videoID: try #require(songs.first).providerID)
        print("LIVE youtubekit тот же трек: \(ResolveLog.seconds(ContinuousClock.now - started)) с")
    }
}
