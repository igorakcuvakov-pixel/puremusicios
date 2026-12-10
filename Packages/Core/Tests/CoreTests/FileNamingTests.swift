import Foundation
import Testing
@testable import Core

struct FileNamingTests {
    let base = URL(filePath: "/x/Documents/Music/f001")

    @Test func temporaryAndScratchNames() {
        #expect(FileNaming.temporaryURL(base: base, ext: "caf").path(percentEncoded: false) == "/x/Documents/Music/f001.tmp.caf")
        #expect(FileNaming.sourceScratchURL(base: base).lastPathComponent == "f001.src.tmp.caf")
    }

    @Test func finalNameFromTemporary() {
        let tmp = FileNaming.temporaryURL(base: base, ext: "m4a")
        #expect(FileNaming.finalURL(fromTemporary: tmp)?.path(percentEncoded: false) == "/x/Documents/Music/f001.m4a")
        #expect(FileNaming.finalURL(fromTemporary: FileNaming.sourceScratchURL(base: base)) == nil)
        #expect(FileNaming.finalURL(fromTemporary: URL(filePath: "/x/f001.caf")) == nil)
    }

    @Test func sweepMask() {
        #expect(FileNaming.isTemporary("f001.tmp.caf"))
        #expect(FileNaming.isTemporary("f001.src.tmp.caf"))
        #expect(!FileNaming.isTemporary("f001.caf"))
    }

    @Test func codecRawValuesAreStable() {
        // Эти строки лежат в базе (passport.source_codec, file_version.codec) — менять нельзя.
        let all: [Codec] = [.opus, .aac, .mp3, .flac, .alac, .pcm, .vorbis]
        #expect(all.map(\.rawValue) == ["opus", "aac", "mp3", "flac", "alac", "pcm", "vorbis"])
        #expect(CoverSource.youtubeFrame.rawValue == "youtube_frame")
        #expect(PackMode.passthrough.rawValue == "passthrough")
    }
}
