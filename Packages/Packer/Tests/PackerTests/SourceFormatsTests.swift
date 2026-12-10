import AVFoundation
import Foundation
import Testing
import Core
@testable import Packer

/// План 06: форматы новых источников (Bandcamp mp3-128, MP3 Archive, FLAC hi-res и 5.1) и склеенный Ogg.
@Suite(.cleansTemp)
struct SourceFormatsTests {
    let packer = Packer()

    static let bandcamp128 = SourceInfo(codec: .mp3, container: .mp3, kbps: 128, lossless: false, sampleRate: 0)
    static let archiveVBR = SourceInfo(codec: .mp3, container: .mp3, kbps: 185, lossless: false, sampleRate: 0)
    static let flacUnknownRate = SourceInfo(codec: .flac, container: .flac, kbps: 0, lossless: true, sampleRate: 0)

    @Test func mp3DurationIsReadable() throws {
        let seconds = try AudioDuration.seconds(of: Fixture.url("mp3-128-10s.mp3"))
        #expect(abs(seconds - 10) <= 0.1)
    }

    @Test func bandcampMP3IsPassedThroughAtTransparent() throws {
        let dir = try makeTempDir()
        let raw = try Fixture.url("mp3-128-10s.mp3")
        let r = try packer.pack(raw: raw, source: Self.bandcamp128, step: .transparent,
                                outputBase: dir.appendingPathComponent("b1"))
        #expect(r.plan == .passthrough)
        #expect(r.codec == .mp3)
        #expect(r.url.lastPathComponent == "b1.tmp.mp3")
        #expect(try Data(contentsOf: r.url) == Data(contentsOf: raw))
        #expect(r.plan.storedKbps(source: Self.bandcamp128) == 128)
        #expect(r.loudnessLUFS != nil)
    }

    @Test func bandcampMP3IsEncodedAtCompact() throws {
        let dir = try makeTempDir()
        let r = try packer.pack(raw: Fixture.url("mp3-128-10s.mp3"), source: Self.bandcamp128, step: .compact,
                                outputBase: dir.appendingPathComponent("b2"))
        #expect(r.plan == .encode(nominalKbps: 96))
        #expect(r.codec == .opus)
        #expect(abs(r.durationSeconds - 10) <= 0.1)
    }

    @Test func archiveVBRMP3IsEncodedAtTransparent() throws {
        let dir = try makeTempDir()
        let r = try packer.pack(raw: Fixture.url("mp3-vbr-10s.mp3"), source: Self.archiveVBR, step: .transparent,
                                outputBase: dir.appendingPathComponent("a1"))
        #expect(r.plan == .encode(nominalKbps: 128))
        #expect(r.url.lastPathComponent == "a1.tmp.caf")
    }

    @Test func hiResFlacIsEncodedAt48k() throws {
        let dir = try makeTempDir()
        let r = try packer.pack(raw: Fixture.url("flac-96k24-5s.flac"), source: Self.flacUnknownRate, step: .transparent,
                                outputBase: dir.appendingPathComponent("h1"))
        #expect(r.plan == .encode(nominalKbps: 128))
        #expect(abs(r.durationSeconds - 5) <= QualityLadder.verifyToleranceSeconds)
        #expect(r.plan.storedKbps(source: Self.flacUnknownRate) == 128)
    }

    @Test func surroundFlacIsDownmixedToStereo() throws {
        let dir = try makeTempDir()
        let r = try packer.pack(raw: Fixture.url("flac-6ch-5s.flac"), source: Self.flacUnknownRate, step: .transparent,
                                outputBase: dir.appendingPathComponent("s1"))
        #expect(r.plan == .encode(nominalKbps: 128))
        #expect(try AVAudioFile(forReading: r.url).fileFormat.channelCount == 2)
        #expect(abs(r.durationSeconds - 5) <= QualityLadder.verifyToleranceSeconds)
        #expect(r.loudnessLUFS != nil)
    }

    @Test func pcm48DownmixReportsTwoChannels() throws {
        var counts = Set<AVAudioChannelCount>()
        let result = try PCM48.forEachChunk(of: Fixture.url("flac-6ch-5s.flac")) { counts.insert($0.format.channelCount) }
        #expect(result.channels == 2)
        #expect(counts == [2])
        #expect(abs(result.frames - 240_000) <= 48)
    }

    /// План 30: части HLS SoundCloud (init.mp4 + сегменты .m4s, AAC 160), склеенные подряд, как их качает `StreamFetcher`.
    static let soundcloud160 = SourceInfo(codec: .aac, container: .mp4, kbps: 160, lossless: false, sampleRate: 0)

    static func concatenatedHLS(into dir: URL) throws -> URL {
        var data = Data()
        for name in ["init.mp4", "data000.m4s", "data001.m4s", "data002.m4s"] {
            data.append(try Data(contentsOf: Fixture.url("sc-hls/\(name)")))
        }
        let url = dir.appendingPathComponent("sc.raw.m4a")
        try data.write(to: url)
        return url
    }

    @Test func hlsFMP4AAC160PacksToOpusOrStaysAsIs() throws {
        let dir = try makeTempDir()
        let raw = try Self.concatenatedHLS(into: dir)
        #expect(abs(try AudioDuration.seconds(of: raw) - 10) <= 0.1)
        // «Прозрачно»: 128 × 5 ≤ 160 × 4 → Opus/CAF.
        let transparent = try packer.pack(raw: raw, source: Self.soundcloud160, step: .transparent,
                                          outputBase: dir.appendingPathComponent("t"))
        #expect(transparent.plan == .encode(nominalKbps: 128))
        #expect(transparent.codec == .opus)
        #expect(transparent.url.lastPathComponent == "t.tmp.caf")
        #expect(abs(transparent.durationSeconds - 10) <= QualityLadder.verifyToleranceSeconds)
        #expect(transparent.loudnessLUFS != nil)
        // «Максимум»: 160 × 5 > 640 — без раздувания, AAC 160 как есть.
        let maximum = try packer.pack(raw: raw, source: Self.soundcloud160, step: .max,
                                      outputBase: dir.appendingPathComponent("m"))
        #expect(maximum.plan == .passthrough)
        #expect(maximum.codec == .aac)
        #expect(maximum.url.lastPathComponent == "m.tmp.m4a")
        #expect(maximum.plan.storedKbps(source: Self.soundcloud160) == 160)
        #expect(abs(maximum.durationSeconds - 10) <= QualityLadder.verifyToleranceSeconds)
    }

    @Test func chainedOggIsRejected() {
        var bytes = [UInt8](Ogg.stream(packets: [opusHeadBytes(), Ogg.tags, [0xF8, 1]], granules: [0, 0, 960]))
        bytes += Ogg.page(serial: 2, sequence: 0, granule: 0, headerType: 0x02, lacing: [19], body: opusHeadBytes())
        bytes += Ogg.page(serial: 2, sequence: 1, granule: 0, lacing: [16], body: Ogg.tags)
        bytes += Ogg.page(serial: 2, sequence: 2, granule: 960, headerType: 0x04, lacing: [2], body: [0xF8, 2])
        #expect(throws: PackError.unsupportedCodec("chained Ogg")) { _ = try OggOpusDemuxer.demux(data: Data(bytes)) }
    }
}
