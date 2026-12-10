import Foundation
import Testing
import Core

/// Исполнители трека: известный список как есть, без него — строка, поделённая по разделителям.
struct ArtistCreditTests {
    @Test func splitsCommonSeparators() {
        #expect(ArtistCredit.split("eibell, Odd Era. и fedo DJ") == ["eibell", "Odd Era.", "fedo DJ"])
        #expect(ArtistCredit.split("Radiohead & Thom Yorke") == ["Radiohead", "Thom Yorke"])
        #expect(ArtistCredit.split("Drake feat. Rihanna") == ["Drake", "Rihanna"])
        #expect(ArtistCredit.split("A FT. B x C") == ["A", "B", "C"])
        #expect(ArtistCredit.split("Radiohead") == ["Radiohead"])
        #expect(ArtistCredit.split("Кино и Кино") == ["Кино"])               // повтор — один раз
        #expect(ArtistCredit.split("Malcolm X") == ["Malcolm X"])             // «x» — только между именами
    }

    @Test func knownCreditsWinOverSplitting() {
        let one = [ArtistCredit(name: "Sweet Dreams, Sleep Tight", browseID: "UCyswaHj8hG2YlRgVgVMDbcg")]
        #expect(ArtistCredit.choices(artist: "Sweet Dreams, Sleep Tight", credits: one) == one)
        #expect(ArtistCredit.choices(artist: "Sweet Dreams, Sleep Tight", credits: []).map(\.name)
                == ["Sweet Dreams", "Sleep Tight"])                           // старый трек: риск решения 9
        #expect(ArtistCredit.choices(artist: nil, credits: []).isEmpty)
        #expect(ArtistCredit.choices(artist: "", credits: []).isEmpty)
    }

    @Test func encodesWithStableKeys() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode([ArtistCredit(name: "slō", browseID: "UCicBs5c3f4rp7dcc-Oo7Fmg"),
                                       ArtistCredit(name: "Odd Era.")])
        #expect(String(decoding: data, as: UTF8.self)
                == #"[{"browseID":"UCicBs5c3f4rp7dcc-Oo7Fmg","name":"slō"},{"name":"Odd Era."}]"#)
    }
}
