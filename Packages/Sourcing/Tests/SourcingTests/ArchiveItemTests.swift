import Foundation
import Testing
@testable import Sourcing

struct ArchiveItemTests {
    func parse(_ name: String, _ identifier: String) throws -> ArchiveItem {
        try ArchiveItem.parse(SourceFixture.data(name), identifier: identifier)
    }

    @Test func albumWithFlacOriginals() throws {
        let item = try parse("ia-metadata-A_Moon_Shaped_Pool.json", "A_Moon_Shaped_Pool")
        #expect(item.title == "A Moon Shaped Pool")
        #expect(item.creator == "Radiohead")
        #expect(item.tracks.count == 11)
        let first = try #require(item.tracks.first)
        #expect(first.title == "Burn The Witch")
        #expect(first.artist == "Radiohead")
        #expect(first.album == "A Moon Shaped Pool")
        #expect(first.number == 1)
        #expect(first.pack == ArchiveFile(name: "A Moon Shaped Pool/01 Burn The Witch.flac", codec: .flac, kbps: 1005,
                                          seconds: 221.88, precise: true))
        #expect(first.stream == ArchiveFile(name: "A Moon Shaped Pool/01 Burn The Witch.mp3", codec: .mp3, kbps: 185,
                                            seconds: 222, precise: false))
        #expect(first.durationSeconds == 222)
        let last = try #require(item.tracks.last)
        #expect(last.title == "True Love Waits")
        #expect(last.pack.kbps == 671)
        #expect(last.stream?.kbps == 178)
    }

    @Test func twoOriginalsOfOneTrackMerge() throws {
        let item = try parse("ia-metadata-nineinchnails_ghosts_I_IV.json", "nineinchnails_ghosts_I_IV")
        #expect(item.tracks.map(\.title) == ["1 Ghosts I", "2 Ghosts I"])
        let second = item.tracks[1]
        #expect(second.pack.name == "02_Ghosts_I.flac")
        #expect(second.pack.kbps == 617)
        #expect(second.pack.seconds == 196.25)
        #expect(second.stream?.name == "02_Ghosts_I_320kb.mp3")
        #expect(second.stream?.kbps == 320)
        #expect(second.album == "Ghosts I - IV")
    }

    @Test func singleWithoutTitlesTakesItemTitle() throws {
        let item = try parse("ia-metadata-pckt-single-radiohead-paranoid-android.json", "pckt-single-radiohead-paranoid-android")
        let track = try #require(item.tracks.first)
        #expect(item.tracks.count == 1)
        #expect(track.title == "Paranoid Android")
        #expect(track.artist == "Radiohead")
        #expect(track.album == nil)
        #expect(track.pack == ArchiveFile(name: "tape.mp3", codec: .mp3, kbps: 254, seconds: 385.8, precise: true))
        #expect(track.stream?.name == "tape.mp3")
    }

    @Test func itemWithoutFlacOrMP3HasNoTracks() throws {
        #expect(try parse("ia-metadata-in-rainbows-disk-2.json", "in-rainbows-disk-2").tracks.isEmpty)
    }

    @Test func missingItemIsGone() {
        #expect(throws: SourceAccessError.gone(.archive)) { _ = try ArchiveItem.parse(Data("{}".utf8), identifier: "nope") }
    }

    @Test func lengthsFormatsAndNames() {
        #expect(ArchiveItem.parseSeconds("221.88")?.seconds == 221.88)
        #expect(ArchiveItem.parseSeconds("221.88")?.precise == true)
        #expect(ArchiveItem.parseSeconds("03:42")?.seconds == 222)
        #expect(ArchiveItem.parseSeconds("03:42")?.precise == false)
        #expect(ArchiveItem.parseSeconds("1:02:03")?.seconds == 3723)
        #expect(ArchiveItem.parseSeconds("abc") == nil)
        #expect(ArchiveItem.formatKbps("320Kbps MP3") == 320)
        #expect(ArchiveItem.formatKbps("VBR MP3") == nil)
        #expect(ArchiveItem.stemTitle("A Moon Shaped Pool/01 Burn The Witch.flac") == "Burn The Witch")
        #expect(ArchiveItem.stemTitle("01_Ghosts_I.flac") == "Ghosts I")
        #expect(ArchiveItem.stemTitle("tape.mp3") == "tape")
        #expect(ArchiveItem.strippingCreator("Radiohead - Paranoid Android", "Radiohead") == "Paranoid Android")
        #expect(ArchiveItem.strippingCreator("Paranoid Android", "Radiohead") == "Paranoid Android")
    }
}
