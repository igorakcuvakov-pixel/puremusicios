import Foundation
import Testing
import Core
@testable import Sourcing

/// Выбор варианта звука SoundCloud и разбор HLS (план 30, решение 2): незашифрованный полный поток, AAC 160 первым;
/// зашифрованное и отрывки — никогда.
struct SoundCloudStreamsTests {
    static func track(_ name: String) throws -> SoundCloudTrack {
        let object = try #require(try JSONSerialization.jsonObject(with: SourceFixture.data(name)) as? [String: Any])
        return try #require(SoundCloudTrack.parse(object))
    }

    static func t(_ preset: String, _ proto: String, _ mime: String, snipped: Bool = false,
                  path: String = "stream/hls") -> SoundCloudTranscoding {
        SoundCloudTranscoding(url: URL(string: "https://api-v2.soundcloud.com/media/soundcloud:tracks:1/u/\(path)")!,
                              preset: preset, protocolName: proto, mimeType: mime, snipped: snipped)
    }

    static let aac160 = t("aac_160k", "hls", #"audio/mp4; codecs="mp4a.40.2""#)
    static let aac96 = t("aac_96k", "hls", #"audio/mp4; codecs="mp4a.40.2""#)
    static let mp3Progressive = t("mp3_1_0", "progressive", "audio/mpeg", path: "stream/progressive")
    static let mp3HLS = t("mp3_1_0", "hls", "audio/mpeg")
    static let opus = t("opus_0_0", "hls", #"audio/ogg; codecs="opus""#)
    static let abr = t("abr_sq", "hls", "audio/mpegurl")

    @Test func prefersAAC160HLS() throws {
        let live = try Self.track("soundcloud-track-hls.json")
        let best = try #require(SoundCloudStreams.forSaving(live.transcodings))
        #expect(best.transcoding.preset == "aac_160k")
        #expect(best.isHLS)
        #expect(best.quality == SourceQuality(codec: .aac, kbps: 160))
        #expect(best.sourceInfo == SourceInfo(codec: .aac, container: .mp4, kbps: 160, lossless: false, sampleRate: 0))
        #expect(best.fileExtension == "m4a")
        #expect(SoundCloudStreams.forSaving([Self.aac96, Self.opus, Self.mp3HLS, Self.mp3Progressive, Self.aac160])?
            .transcoding == Self.aac160)
    }

    @Test func progressiveMP3BeatsHLSMP3AndOpus() throws {
        let old = try Self.track("soundcloud-track-progressive.json")
        let best = try #require(SoundCloudStreams.forSaving(old.transcodings))
        #expect(best.transcoding.protocolName == "progressive")
        #expect(best.codec == .mp3 && best.kbps == 128 && !best.isHLS)
        #expect(SoundCloudStreams.forSaving([Self.opus, Self.mp3HLS])?.transcoding == Self.mp3HLS)
        #expect(SoundCloudStreams.forSaving([Self.aac96, Self.opus])?.transcoding == Self.opus)
        #expect(SoundCloudStreams.forSaving([Self.aac96])?.kbps == 96)
        let opus = try #require(SoundCloudStreams.forSaving([Self.opus]))
        #expect(opus.sourceInfo.container == .ogg && opus.kbps == 64 && opus.fileExtension == "ogg")
    }

    @Test func encryptedAndSnippedAreNeverChosen() throws {
        let encrypted = try Self.track("soundcloud-track-encrypted.json")
        #expect(SoundCloudStreams.forSaving(encrypted.transcodings) == nil)
        #expect(SoundCloudStreams.forStreaming(encrypted.transcodings) == nil)
        let snip = try Self.track("soundcloud-track-snip.json")
        #expect(SoundCloudStreams.forSaving(snip.transcodings) == nil)
        #expect(snip.isPreviewOnly)
        #expect(SoundCloudStreams.variant(Self.t("aac_160k", "hls", "audio/mp4", snipped: true)) == nil)
        #expect(SoundCloudStreams.variant(Self.t("mp3_1_0", "progressive", "audio/mpeg", path: "preview/progressive")) == nil)
        #expect(SoundCloudStreams.variant(Self.t("aac_160k", "encrypted-hls", "audio/mp4")) == nil)
    }

    @Test func abrMasterIsSkipped() {
        #expect(SoundCloudStreams.variant(Self.abr) == nil)
        #expect(SoundCloudStreams.forSaving([Self.abr, Self.aac96])?.transcoding == Self.aac96)
    }

    @Test func streamingNeverPicksOpus() {
        #expect(SoundCloudStreams.forStreaming([Self.opus]) == nil)
        #expect(SoundCloudStreams.forStreaming([Self.aac160, Self.mp3Progressive])?.transcoding == Self.mp3Progressive)
        #expect(SoundCloudStreams.forStreaming([Self.mp3HLS, Self.aac160, Self.opus])?.transcoding == Self.aac160)
        #expect(SoundCloudStreams.forStreaming([Self.aac96, Self.mp3HLS])?.transcoding == Self.mp3HLS)
    }

    @Test func hlsParsesInitSegmentsAndDuration() throws {
        let base = URL(string: "https://playback.media-streaming.soundcloud.cloud/FIXTURE/aac_160k/x/playlist.m3u8")!
        let text = String(decoding: try SourceFixture.data("soundcloud-aac160.m3u8"), as: UTF8.self)
        let hls = try SoundCloudHLS.parse(text, base: base)
        #expect(hls.initURL?.lastPathComponent == "init.mp4")
        #expect(hls.segments.count == 33)
        #expect(hls.segments.first?.lastPathComponent == "data000.m4s")
        #expect(hls.segments.last?.lastPathComponent == "data032.m4s")
        #expect(hls.parts.count == 34)
        #expect(hls.parts.first == hls.initURL)
        #expect(abs(hls.seconds - 322.606) < 0.01)
        #expect(!hls.isMaster)
        // Подпись CDN — в ссылке части, байт в байт.
        #expect(hls.segments[0].query()?.contains("Signature=FIXTURE") == true)
    }

    @Test func relativeSegmentURLsResolve() throws {
        let base = URL(string: "https://cdn.example/a/b/playlist.m3u8?sig=1")!
        let text = "#EXTM3U\n#EXT-X-MAP:URI=\"init.mp4\"\n#EXTINF:4.0,\nseg0.m4s\n#EXTINF:2.5,\n../c/seg1.m4s\n#EXT-X-ENDLIST\n"
        let hls = try SoundCloudHLS.parse(text, base: base)
        #expect(hls.parts.map(\.absoluteString) == ["https://cdn.example/a/b/init.mp4", "https://cdn.example/a/b/seg0.m4s",
                                                    "https://cdn.example/a/c/seg1.m4s"])
        #expect(hls.seconds == 6.5)
    }

    @Test func encryptedPlaylistIsRefused() throws {
        let base = URL(string: "https://playback.media-streaming.soundcloud.cloud/p.m3u8")!
        let text = String(decoding: try SourceFixture.data("soundcloud-encrypted.m3u8"), as: UTF8.self)
        #expect(throws: SourceAccessError.noUsableAudio(.soundcloud)) { try SoundCloudHLS.parse(text, base: base) }
        let aes = "#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI=\"https://k/key\"\n#EXTINF:4,\ns.ts\n"
        #expect(throws: SourceAccessError.noUsableAudio(.soundcloud)) { try SoundCloudHLS.parse(aes, base: base) }
        let none = "#EXTM3U\n#EXT-X-KEY:METHOD=NONE\n#EXTINF:4,\ns.ts\n"
        #expect(try SoundCloudHLS.parse(none, base: base).segments.count == 1)
        #expect(throws: SourceAccessError.badResponse(.soundcloud, "плейлист не разобрался")) {
            try SoundCloudHLS.parse("<html>", base: base)
        }
    }

    @Test func masterPicksHighestBandwidth() throws {
        let base = URL(string: "https://playback.media-streaming.soundcloud.cloud/master.m3u8")!
        let text = String(decoding: try SourceFixture.data("soundcloud-master.m3u8"), as: UTF8.self)
        let hls = try SoundCloudHLS.parse(text, base: base)
        #expect(hls.isMaster)
        #expect(hls.bestVariant?.path().contains("aac_160k") == true)
    }

    @Test func artworkSizes() {
        let large = URL(string: "https://i1.sndcdn.com/artworks-abc-0-large.png")!
        #expect(SoundCloudTrack.sized(large, "t500x500").absoluteString == "https://i1.sndcdn.com/artworks-abc-0-t500x500.png")
        #expect(SoundCloudTrack.sized(large, "original").absoluteString == "https://i1.sndcdn.com/artworks-abc-0-original.png")
        let odd = URL(string: "https://example.com/cover.jpg")!
        #expect(SoundCloudTrack.sized(odd, "t500x500") == odd)
    }
}
