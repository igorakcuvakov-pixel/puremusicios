import Foundation
import Testing
import Core
@testable import Sourcing

struct YouTubeStreamPickerTests {
    static func url(_ query: String) -> URL {
        URL(string: "https://rr1---sn-test.googlevideo.com/videoplayback?expire=1&\(query)&sig=AB%3DCD")!
    }

    static let opus = url("itag=251&mime=audio%2Fwebm&clen=3853125&dur=225.001")
    static let aac = url("itag=140&mime=audio%2Fmp4&clen=3640000&dur=225.054")
    static let video = url("itag=137&mime=video%2Fmp4&clen=99000000&dur=225.000")

    @Test func prefersOpus251() throws {
        let s = try #require(YouTubeStreamPicker.pick(from: [Self.video, Self.aac, Self.opus]))
        #expect(s.formatID == "251")
        #expect(s.url == Self.opus)
        #expect(s.source == SourceInfo(codec: .opus, container: .webm, kbps: 137, lossless: false, sampleRate: 48_000))
        #expect(s.contentLength == 3_853_125)
        #expect(s.durationSeconds == 225.001)
        #expect(s.fileExtension == "webm")
    }

    @Test func fallsBackToAAC140() throws {
        let s = try #require(YouTubeStreamPicker.pick(from: [Self.video, Self.aac]))
        #expect(s.formatID == "140")
        #expect(s.source == SourceInfo(codec: .aac, container: .mp4, kbps: 129, lossless: false, sampleRate: 44_100))
        #expect(s.fileExtension == "m4a")
    }

    @Test func videoOnlyGivesNothing() {
        #expect(YouTubeStreamPicker.pick(from: [Self.video]) == nil)
        #expect(YouTubeStreamPicker.pick(from: []) == nil)
    }

    @Test func missingLengthUsesTypicalBitrate() throws {
        let s = try #require(YouTubeStreamPicker.pick(from: [Self.url("itag=251&mime=audio%2Fwebm")]))
        #expect(s.source.kbps == 130)   // §1 спеки: 251 — около 130–160 kbps
        #expect(s.contentLength == nil)
        #expect(s.durationSeconds == nil)
    }

    @Test func candidateIDIsProviderAndProviderID() {
        let c = Candidate(provider: .youtube, providerID: "xK3pQ9mZ2aB", title: "Звезда по имени Солнце",
                          artist: "Кино", album: nil, durationSeconds: 225, thumbnailURL: nil)
        #expect(c.id == "youtube:xK3pQ9mZ2aB")
    }

    static let opus250 = url("itag=250&mime=audio%2Fwebm&clen=1950000&dur=225.001")

    /// План 19: 250 (Opus ≈ 70 kbps) лучше AAC; у Opus — ключ хранилища, общий для плеера и сохранения.
    @Test func opus250BeatsAAC() throws {
        let s = try #require(YouTubeStreamPicker.pick(from: [Self.aac, Self.opus250], videoID: "vid"))
        #expect(s.formatID == "250" && s.source.codec == .opus && s.fileExtension == "webm")
        #expect(s.bytes?.key == ByteKey(videoID: "vid", itag: "250"))
        #expect(YouTubeStreamPicker.pick(from: [Self.aac, Self.opus250])?.bytes == nil)
    }

    /// Ссылка → запись хранилища: clen, dur, срок; зеркало — соседний узел из mn, путь и подпись те же.
    @Test func byteSourceCarriesMirrorAndExpiry() throws {
        let u = URL(string: "https://rr3---sn-aaa.googlevideo.com/videoplayback?expire=1765000000&itag=251&mn=sn-aaa%2Csn-bbb&fvip=5&clen=3853125&dur=225.001&sig=AB%3DCD")!
        let s = try #require(YouTubeStreamPicker.byteSource(from: [Self.aac, u], videoID: "vid"))
        #expect(s.key == ByteKey(videoID: "vid", itag: "251"))
        #expect(s.link.contentLength == 3_853_125 && s.durationSeconds == 225.001)
        #expect(s.link.expires == Date(timeIntervalSince1970: 1_765_000_000))
        #expect(s.link.mirrors.first?.host() == "rr5---sn-bbb.googlevideo.com")
        #expect(s.link.mirrors.first?.query() == u.query())
        #expect(YouTubeStreamPicker.mirror(of: Self.opus) == nil)            // без mn — без зеркала
    }

    /// Прослушка — по-прежнему 140, но с записью Opus рядом (свой движок); без videoID и без Opus — nil.
    @Test func playableCarriesBytes() throws {
        let p = try YouTubeStreamPicker.playable(from: [Self.aac, Self.opus], videoID: "vid")
        #expect(p.url == Self.aac && p.bytes?.key.itag == "251")
        #expect(try YouTubeStreamPicker.playable(from: [Self.aac, Self.opus]).bytes == nil)
        #expect(YouTubeStreamPicker.byteSource(from: [Self.aac], videoID: "vid") == nil)
    }

    /// Сохранение по записи хранилища: битрейт по clen и dur записи, Opus, ключ тот же.
    @Test func resolvedFromBytes() {
        let source = ByteSource(key: ByteKey(videoID: "vid", itag: "251"),
                                link: ByteLink(url: Self.opus, contentLength: 3_853_125), durationSeconds: 225.001)
        let s = YouTubeStreamPicker.resolved(from: source)
        #expect(s.formatID == "251" && s.source.kbps == 137 && s.bytes == source)
    }
}
