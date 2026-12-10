import Foundation
import Testing
import Core
import Library
import Sourcing
@testable import Presentation

/// Строка волны, которая уже в библиотеке, играет файлом (план 14): тем же видео, псевдонимом другого источника
/// или тем же треком (название, исполнитель, длительность ±4 с).
struct RadioLibraryTests {
    static func track(_ id: String, _ title: String, provider: Provider = .youtube, providerID: String,
                      artist: String? = "Radiohead", ms: Int = 300_000) -> LibraryTrack {
        LibraryTrack(id: id, title: title, artistName: artist, albumTitle: "OK Computer", durationMs: ms, gainDB: 0,
                     createdAt: "2026-12-06T10:00:00Z", provider: provider, providerID: providerID,
                     fileRelativePath: "Music/\(id).caf", codec: .opus, kbps: 160, sizeBytes: 1,
                     coverSHA256: nil, coverTintHex: nil)
    }

    static func row(_ id: String, _ title: String, artist: String? = "Radiohead", seconds: Int? = 300) -> Candidate {
        Candidate(provider: .youtube, providerID: id, title: title, artist: artist, album: nil,
                  durationSeconds: seconds, thumbnailURL: nil)
    }

    @Test func sameVideoOrAliasPlaysTheFile() {
        let library = RadioLibrary([Self.track("t1", "Airbag", providerID: "jNY_wLukVW0"),
                                    Self.track("t2", "Exit Music", provider: .jamendo, providerID: "77")])
        let airbag = Self.row("jNY_wLukVW0", "Airbag")
        #expect(library.match(airbag, key: airbag.id)?.id == "t1")
        let exit = Self.row("exitYT", "Exit Music (For A Film)", seconds: 100)  // по ключу — даже без сходства
        #expect(library.match(exit, key: "jamendo:77")?.id == "t2")
    }

    @Test func sameSongFromAnotherSourcePlaysTheFile() {
        let library = RadioLibrary([Self.track("t3", "Let Down", provider: .jamendo, providerID: "5", ms: 299_600)])
        #expect(library.match(Self.row("ZVgHPSyEIqk", "Let Down"), key: "youtube:ZVgHPSyEIqk")?.id == "t3")
        #expect(library.match(Self.row("live", "Let Down", seconds: 320), key: "youtube:live") == nil)
        #expect(library.match(Self.row("cover", "Let Down", artist: "Atlantic Notes"), key: "youtube:cover") == nil)
        #expect(library.match(Self.row("anon", "Let Down", artist: nil), key: "youtube:anon") == nil)
    }

    @Test func libraryTrackAsARadioSeed() {
        let jamendo = Self.track("t4", "Let Down", provider: .jamendo, providerID: "5", ms: 299_600)
        let anchored = RadioLibrary.candidate(for: jamendo, youtubeAnchor: "ZVgHPSyEIqk")
        #expect(anchored.id == "youtube:ZVgHPSyEIqk")
        #expect(anchored.title == "Let Down" && anchored.artist == "Radiohead" && anchored.durationSeconds == 300)
        #expect(RadioLibrary.candidate(for: jamendo).id == "jamendo:5")
    }
}
