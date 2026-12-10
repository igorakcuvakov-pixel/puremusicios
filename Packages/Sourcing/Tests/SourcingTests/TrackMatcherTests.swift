import Testing
import Core
@testable import Sourcing

struct TrackMatcherTests {
    let yt = Candidate.make(.youtube, "v1", "Burn the Witch", "Radiohead", seconds: 220, album: "A Moon Shaped Pool")

    @Test func sameRecordingAcrossSourcesMatches() {
        #expect(TrackMatcher.isSameTrack(yt, .make(.archive, "AMSP/01.flac", "Burn The Witch", "Radiohead", seconds: 222)))
    }

    @Test func remasterSuffixIsIgnored() {
        #expect(TrackMatcher.isSameTrack(yt, .make(.archive, "x", "Burn the Witch (2016 Remaster)", "Radiohead", seconds: 221)))
    }

    @Test func liveVersionIsAnotherTrack() {
        #expect(!TrackMatcher.isSameTrack(yt, .make(.archive, "x", "Burn the Witch", "Radiohead", seconds: 260)))
    }

    @Test func artistMustMatch() {
        #expect(!TrackMatcher.isSameTrack(yt, .make(.archive, "x", "Burn the Witch", "Someone Else", seconds: 220)))
        #expect(!TrackMatcher.isSameTrack(yt, .make(.archive, "x", "Burn the Witch", nil, seconds: 220)))
        #expect(TrackMatcher.isSameTrack(yt, .make(.archive, "x", "Burn the Witch", "Radiohead & Thom Yorke", seconds: 220)))
    }

    @Test func withoutDurationAlbumsDecide() {
        let suggestion = Candidate.make(.youtube, "v2", "Burn the Witch", "Radiohead", album: "A Moon Shaped Pool")
        #expect(TrackMatcher.isSameTrack(suggestion, .make(.archive, "x", "Burn The Witch", "Radiohead", album: "A Moon Shaped Pool")))
        #expect(!TrackMatcher.isSameTrack(suggestion, .make(.archive, "y", "Burn The Witch", "Radiohead", album: "Live in Paris")))
        #expect(TrackMatcher.isSameTrack(suggestion, .make(.archive, "z", "Burn The Witch", "Radiohead")))
    }

    @Test func wordsAreLowercasedWithoutYo() {
        #expect(TrackMatcher.words("Ёлка — Прованс (Live)!") == ["елка", "прованс", "live"])
    }

    @Test func relevanceCountsQueryWordPrefixes() {
        #expect(TrackMatcher.relevance(query: "radiohead burn", yt) == 1)
        #expect(TrackMatcher.relevance(query: "radiohead true love", yt) == 1.0 / 3)
        #expect(TrackMatcher.relevance(query: "", yt) == 0)
    }

    @Test func lookupQueryIsArtistThenTitle() {
        #expect(TrackMatcher.lookupQuery(yt) == "Radiohead Burn the Witch")
    }
}
