import Testing
import Core
@testable import Sourcing

struct SourcePickerArtistsTests {
    /// Сохранение строки YouTube с Internet Archive: исполнители — те, что у строки (решение 9).
    @Test func savingFromAnotherSourceKeepsTheRowArtists() {
        let credits = [ArtistCredit(name: "slō", browseID: "UCicBs5c3f4rp7dcc-Oo7Fmg"),
                       ArtistCredit(name: "twilight", browseID: "UCOrkwQACtky11RKcEXzXXjw")]
        let display = Candidate(provider: .youtube, providerID: "v1", title: "let down", artist: "slō и twilight",
                                album: nil, durationSeconds: 200, thumbnailURL: nil, artists: credits)
        let other = SourceOffer(candidate: Candidate(provider: .archive, providerID: "item/let-down.flac",
                                                     title: "Let Down", artist: "slo", album: nil,
                                                     durationSeconds: 201, thumbnailURL: nil),
                                saveQuality: nil, streamQuality: nil)
        let saved = SourcePicker.saving(other, as: display)
        #expect(saved.candidate.provider == .archive)
        #expect(saved.candidate.artist == "slō и twilight")
        #expect(saved.candidate.artists == credits)
    }
}
