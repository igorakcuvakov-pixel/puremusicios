import Testing
import Core
@testable import Sourcing

struct SourceQualityTests {
    @Test func ladderFollowsUserPolicy() {
        let flac = SourceQuality(codec: .flac, kbps: 0, lossless: true)
        let opus160 = SourceQuality(codec: .opus, kbps: 160)
        let aac256 = SourceQuality(codec: .aac, kbps: 256)
        let mp3320 = SourceQuality(codec: .mp3, kbps: 320)
        #expect([flac, opus160, mp3320, SourceQuality.bandcamp128].map(\.tier) == [5, 4, 3, 1])
        #expect(opus160.tier == aac256.tier)
        #expect(SourceQuality.youtubeExpected.tier == 4)
        #expect(SourceQuality.youtubeStream.tier == 2)
        #expect(SourceQuality(codec: .mp3, kbps: 185).tier == 2)
        #expect(SourceQuality(codec: .mp3, kbps: 0).tier == 0)
    }

    @Test func labels() {
        #expect(SourceQuality(codec: .flac, kbps: 1005, lossless: true).label == "FLAC")
        #expect(SourceQuality.youtubeExpected.label == "Opus ≈ 137")
        #expect(SourceQuality.youtubeStream.label == "AAC ≈ 129")
        #expect(SourceQuality(codec: .mp3, kbps: 320).label == "MP3 320")
        #expect(SourceQuality(codec: .mp3, kbps: 0).label == "MP3")
    }

    @Test func savingPrefersLosslessThenTieBreak() {
        let yt = SourceOffer.youtube(.make(.youtube, "v", "Song", "Artist"))
        let ia = SourceOffer.flac(.make(.archive, "i/1.flac", "Song", "Artist"))
        let jam = SourceOffer.flac(.make(.jamendo, "7", "Song", "Artist"))
        let bc = SourceOffer(candidate: .make(.bandcamp, "https://a.bandcamp.com/track/s", "Song", "Artist"),
                             saveQuality: .bandcamp128, streamQuality: .bandcamp128)
        let only = SourceOffer.streamOnly(.make(.jamendo, "8", "Song", "Artist"))
        #expect(SourceRanking.forSaving([bc, yt, only, jam, ia]).map(\.provider)
                == [.archive, .jamendo, .youtube, .bandcamp, .jamendo])
        #expect(SourceRanking.forSaving([bc, yt, only, jam, ia]).last?.saveQuality == nil)
    }

    @Test func streamingKeepsYouTubeUnlessBetterIsKnown() {
        let yt = SourceOffer.youtube(.make(.youtube, "v", "Song", "Artist"))
        let vbr = SourceOffer.flac(.make(.archive, "i/1.flac", "Song", "Artist"), streamKbps: 185)
        let mp3320 = SourceOffer.flac(.make(.archive, "i/2.flac", "Song", "Artist"), streamKbps: 320)
        #expect(SourceRanking.forStreaming([vbr, yt]).first?.provider == .youtube)
        #expect(SourceRanking.forStreaming([yt, mp3320]).first?.provider == .archive)
    }
}
