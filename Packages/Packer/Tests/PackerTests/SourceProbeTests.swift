import Foundation
import Testing
import Core
@testable import Packer

/// План 06, импорт: что за звук в файле пользователя.
@Suite(.cleansTemp)
struct SourceProbeTests {
    /// Файл с этими байтами во временной папке.
    func file(_ bytes: [UInt8], ext: String) throws -> URL {
        let url = try makeTempDir().appendingPathComponent("probe.\(ext)")
        try Data(bytes).write(to: url)
        return url
    }

    @Test func mp3() throws {
        let info = try SourceProbe.inspect(Fixture.url("mp3-128-10s.mp3"))
        #expect(info.codec == .mp3)
        #expect(info.container == .mp3)
        #expect(!info.lossless)
        #expect(abs(info.kbps - 128) <= 8)
        #expect(info.sampleRate == 44_100)
    }

    @Test func flacIsLossless() throws {
        let info = try SourceProbe.inspect(Fixture.url("flac-96k24-5s.flac"))
        #expect(info.codec == .flac)
        #expect(info.container == .flac)
        #expect(info.lossless)
        #expect(info.sampleRate == 96_000)
        #expect(info.kbps > 0)
    }

    @Test func aacInMP4() throws {
        let info = try SourceProbe.inspect(Fixture.url("aac-10s.m4a"))
        #expect(info.codec == .aac)
        #expect(info.container == .mp4)
        #expect(!info.lossless)
    }

    @Test func oggOpus() throws {
        let info = try SourceProbe.inspect(Fixture.url("opus-10s.opus"))
        #expect(info.codec == .opus)
        #expect(info.container == .ogg)
        #expect(info.sampleRate == 48_000)
        #expect(info.kbps > 0)
    }

    @Test func refusedFormatsSayWhy() throws {
        let vorbis = Ogg.page(sequence: 0, granule: 0, headerType: 0x02, lacing: [30],
                              body: [1] + Array("vorbis".utf8) + [UInt8](repeating: 0, count: 23))
        #expect(throws: PackError.unsupportedCodec("vorbis")) { try SourceProbe.inspect(file(vorbis, ext: "ogg")) }
        let aiff = Array("FORM".utf8) + [0, 0, 0, 4] + Array("AIFF".utf8)
        #expect(throws: PackError.unsupportedCodec("AIFF")) { try SourceProbe.inspect(file(aiff, ext: "aiff")) }
        // ADTS: AAC без контейнера — Packer не умеет ни отдать его как есть, ни назвать файл правильно.
        let adts: [UInt8] = [0xFF, 0xF1, 0x50, 0x80, 0x02, 0x1F, 0xFC] + [UInt8](repeating: 0, count: 64)
        #expect(throws: PackError.unsupportedCodec("AAC без контейнера")) { try SourceProbe.inspect(file(adts, ext: "aac")) }
        #expect(throws: PackError.unsupportedCodec("неизвестный контейнер")) {
            try SourceProbe.inspect(Fixture.url("garbage.webm"))
        }
    }

    @Test func probedFilesPackAsUsual() throws {
        let dir = try makeTempDir()
        let mp3 = try Fixture.url("mp3-128-10s.mp3")
        let passed = try Packer().pack(raw: mp3, source: SourceProbe.inspect(mp3), step: .transparent,
                                       outputBase: dir.appendingPathComponent("m"))
        #expect(passed.plan == .passthrough)
        let flac = try Fixture.url("flac-96k24-5s.flac")
        let encoded = try Packer().pack(raw: flac, source: SourceProbe.inspect(flac), step: .transparent,
                                        outputBase: dir.appendingPathComponent("f"))
        #expect(encoded.plan == .encode(nominalKbps: 128))
        #expect(encoded.codec == .opus)
    }
}
