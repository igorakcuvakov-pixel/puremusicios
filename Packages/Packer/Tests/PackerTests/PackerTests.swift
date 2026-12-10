import Foundation
import Testing
import Core
@testable import Packer

@Suite(.cleansTemp)
struct PackerTests {
    let packer = Packer()

    @Test func youtube251AtTransparentIsRemuxed() throws {
        let dir = try makeTempDir()
        let raw = try Fixture.url("opus251-10s.webm")
        let r = try packer.pack(raw: raw, source: .yt251, step: .transparent, outputBase: dir.appendingPathComponent("t1"))
        #expect(r.plan == .remux)
        #expect(r.url.lastPathComponent == "t1.tmp.caf")
        #expect(r.codec == .opus)
        #expect(abs(r.durationSeconds - 10) <= 0.020)
        #expect(r.loudnessLUFS != nil)
        #expect(r.gainDB <= 0)
        #expect(r.peakDBFS < 0)
        let webm = try FileSize.bytes(raw)
        #expect(abs(Double(r.sizeBytes - webm)) / Double(webm) <= 0.10)   // те же пакеты, другой контейнер
    }

    @Test func youtube251AtEconomyIsEncodedTo64() throws {
        let dir = try makeTempDir()
        let r = try packer.pack(raw: Fixture.url("opus251-10s.webm"), source: .yt251, step: .economy,
                                outputBase: dir.appendingPathComponent("t2"))
        #expect(r.plan == .encode(nominalKbps: 64))
        #expect(r.url.lastPathComponent == "t2.tmp.caf")
        #expect(r.kbps <= 71)
        #expect(abs(r.durationSeconds - 10) <= QualityLadder.verifyToleranceSeconds)
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path(percentEncoded: false))
        #expect(names == ["t2.tmp.caf"])   // промежуточный .src.tmp.caf удалён
    }

    @Test func aacAtTransparentIsCopiedAsIs() throws {
        let dir = try makeTempDir()
        let raw = try Fixture.url("aac-10s.m4a")
        let r = try packer.pack(raw: raw, source: .yt140, step: .transparent, outputBase: dir.appendingPathComponent("t3"))
        #expect(r.plan == .passthrough)
        #expect(r.codec == .aac)
        #expect(r.url.lastPathComponent == "t3.tmp.m4a")
        #expect(try Data(contentsOf: r.url) == Data(contentsOf: raw))
        #expect(r.loudnessLUFS != nil)
    }

    @Test func flacAtCompactIsEncodedTo96() throws {
        let dir = try makeTempDir()
        let raw = try Fixture.url("flac-10s.flac")
        let r = try packer.pack(raw: raw, source: .flacCD, step: .compact, outputBase: dir.appendingPathComponent("t4"))
        #expect(r.plan == .encode(nominalKbps: 96))
        #expect(r.codec == .opus)
        #expect(r.kbps <= 106)
        let flacBytes = try FileSize.bytes(raw)
        #expect(r.sizeBytes < flacBytes)
        #expect(abs(r.durationSeconds - 10) <= QualityLadder.verifyToleranceSeconds)
        #expect(r.loudnessLUFS != nil)
    }

    @Test func oggOpusAtTransparentIsRemuxed() throws {
        let dir = try makeTempDir()
        let r = try packer.pack(raw: Fixture.url("opus-10s.opus"), source: .oggOpus128, step: .transparent,
                                outputBase: dir.appendingPathComponent("t5"))
        #expect(r.plan == .remux)
        #expect(abs(r.durationSeconds - 10) <= 0.020)
    }

    @Test func garbageWebMFailsAsMalformed() throws {
        let dir = try makeTempDir()
        do {
            _ = try packer.pack(raw: Fixture.url("garbage.webm"), source: .yt251, step: .transparent,
                                outputBase: dir.appendingPathComponent("t6"))
            Issue.record("ожидали ошибку")
        } catch PackError.malformedContainer {
            // ожидаемо
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path(percentEncoded: false)).isEmpty)
    }

    @Test func vorbisIsRejectedUpFront() throws {
        let dir = try makeTempDir()
        let vorbis = SourceInfo(codec: .vorbis, container: .ogg, kbps: 160, lossless: false, sampleRate: 44_100)
        #expect(throws: PackError.unsupportedCodec("vorbis")) {
            _ = try packer.pack(raw: Fixture.url("garbage.webm"), source: vorbis, step: .transparent,
                                outputBase: dir.appendingPathComponent("t7"))
        }
    }

    @Test func verifyDeletesFileOnMismatch() throws {
        let dir = try makeTempDir()
        let copy = dir.appendingPathComponent("x.tmp.flac")
        try FileManager.default.copyItem(at: Fixture.url("flac-10s.flac"), to: copy)
        do {
            _ = try Packer.verify(copy, expectedSeconds: 99)
            Issue.record("ожидали ошибку")
        } catch PackError.verificationFailed(let expected, let actual) {
            #expect(expected == 99)
            #expect(abs(actual - 10) <= 0.010)
        }
        #expect(!FileManager.default.fileExists(atPath: copy.path(percentEncoded: false)))
    }

    @Test func removingOnFailureDeletesPartialFile() throws {
        struct Boom: Error {}
        let dir = try makeTempDir()
        let file = dir.appendingPathComponent("partial.tmp.caf")
        #expect(throws: Boom.self) {
            try Packer.removingOnFailure(file) {
                try Data([1, 2, 3]).write(to: file)
                throw Boom()
            }
        }
        #expect(!FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
    }

    @Test func failedPassthroughLeavesNoTempFiles() throws {
        let tmp = try makeTempDir()
        let inDir = tmp.appendingPathComponent("in")
        let outDir = tmp.appendingPathComponent("out")
        try FileManager.default.createDirectory(at: inDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let raw = inDir.appendingPathComponent("x.m4a")
        try Data(contentsOf: Fixture.url("garbage.webm")).write(to: raw)
        // copyItem проходит, затем AudioDuration.seconds(of: raw) бросает — файл уже создан.
        #expect(throws: (any Error).self) {
            _ = try packer.pack(raw: raw, source: .yt140, step: .transparent, outputBase: outDir.appendingPathComponent("t9"))
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: outDir.path(percentEncoded: false)).isEmpty)
    }

    @Test func failedFlacEncodeLeavesNoTempFiles() throws {
        let tmp = try makeTempDir()
        let inDir = tmp.appendingPathComponent("in")
        let outDir = tmp.appendingPathComponent("out")
        try FileManager.default.createDirectory(at: inDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let full = try Data(contentsOf: Fixture.url("flac-10s.flac"))
        let raw = inDir.appendingPathComponent("broken.flac")
        try full.prefix(full.count / 2).write(to: raw)
        do {
            _ = try packer.pack(raw: raw, source: .flacCD, step: .compact, outputBase: outDir.appendingPathComponent("t9"))
            Issue.record("ожидали ошибку")
        } catch {
            // Наблюдаемая ошибка: NSOSStatusErrorDomain -39 (eofErr) — энкодер упал посреди потока, выходной файл уже создан.
            _ = error
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: outDir.path(percentEncoded: false)).isEmpty)
    }

    // MARK: I-1: нулевая длительность

    /// WAV из заголовка без единого кадра.
    private func emptyWAV(at url: URL) throws {
        var d = Data("RIFF".utf8)
        d += Data(le(UInt32(36))) + Data("WAVEfmt ".utf8)
        d += Data(le(UInt32(16)) + le(UInt16(1)) + le(UInt16(2)) + le(UInt32(44_100)) + le(UInt32(176_400))
                  + le(UInt16(4)) + le(UInt16(16)))
        d += Data("data".utf8) + Data(le(UInt32(0)))
        try d.write(to: url)
    }

    @Test func emptyWAVEncodeIsRejected() throws {
        let tmp = try makeTempDir()
        let outDir = tmp.appendingPathComponent("out")
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let raw = tmp.appendingPathComponent("empty.wav")
        try emptyWAV(at: raw)
        let wav = SourceInfo(codec: .flac, container: .wav, kbps: 1_400, lossless: true, sampleRate: 44_100)
        do {
            _ = try packer.pack(raw: raw, source: wav, step: .compact, outputBase: outDir.appendingPathComponent("z1"))
            Issue.record("ожидали ошибку")
        } catch PackError.verificationFailed(_, let actual) {
            #expect(actual < 0.1)
        } catch {
            Issue.record("не та ошибка: \(error)")
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: outDir.path(percentEncoded: false)).isEmpty)
    }

    /// ffmpeg-овый m4a без кадров AVAudioFile не открывает (sourceUnreadable), поэтому проход passthrough→verify
    /// покрыт прямым вызовом verify на файле нулевой длительности при эталоне 0 (раньше 0 = 0 проходило).
    @Test func verifyRejectsZeroDurationEvenWhenExpectedIsZero() throws {
        let dir = try makeTempDir()
        let file = dir.appendingPathComponent("z2.tmp.wav")
        try emptyWAV(at: file)
        do {
            _ = try Packer.verify(file, expectedSeconds: 0)
            Issue.record("ожидали ошибку")
        } catch PackError.verificationFailed(let expected, let actual) {
            #expect(expected == 0)
            #expect(actual == 0)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path(percentEncoded: false)).isEmpty)
    }

    // MARK: I-2: контракт ошибок

    @Test func missingRawFileIsSourceUnreadable() throws {
        let outDir = try makeTempDir()
        let missing = outDir.appendingPathComponent("nope.m4a")
        for (source, step) in [(SourceInfo.yt140, QualityStep.transparent), (.flacCD, .compact)] {
            do {
                _ = try packer.pack(raw: missing, source: source, step: step, outputBase: outDir.appendingPathComponent("m"))
                Issue.record("ожидали ошибку")
            } catch PackError.sourceUnreadable {
                // ожидаемо
            } catch {
                Issue.record("не та ошибка: \(error)")
            }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: outDir.path(percentEncoded: false)).isEmpty)
    }

    @Test func normalizeMapsOutOfSpaceForms() {
        let cocoa = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError)
        let posix = NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))
        let osStatus = NSError(domain: NSOSStatusErrorDomain, code: -34)
        for e in [cocoa, posix, osStatus] {
            #expect(PackError.normalize(e) == .outOfSpace)
        }
        #expect(PackError.normalize(PackError.coreAudio(status: -34, call: "x")) == .outOfSpace)
        #expect(PackError.normalize(PackError.coreAudio(status: -50, call: "x")) == .coreAudio(status: -50, call: "x"))
        #expect(PackError.normalize(PackError.badOpusHead) == .badOpusHead)
        #expect(PackError.normalize(NSError(domain: NSCocoaErrorDomain, code: 260)) == .sourceUnreadable("NSCocoaErrorDomain 260"))
    }

    @Test func flacInOggIsUnsupportedCodec() throws {
        let outDir = try makeTempDir()
        let flacOgg = SourceInfo(codec: .flac, container: .ogg, kbps: 900, lossless: true, sampleRate: 44_100)
        #expect(throws: PackError.unsupportedCodec("flac in ogg")) {
            _ = try packer.pack(raw: Fixture.url("opus-10s.opus"), source: flacOgg, step: .compact,
                                outputBase: outDir.appendingPathComponent("o"))
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: outDir.path(percentEncoded: false)).isEmpty)
    }
}
