import Foundation
import Testing
import Core
import Sourcing
@testable import Presentation

struct SourceFormattingTests {
    @Test func linesSayWhereFromAndHowGood() {
        let yt = Candidate(provider: .youtube, providerID: "v", title: "T", artist: "A", album: nil, durationSeconds: 286,
                           thumbnailURL: nil)
        let ia = Candidate(provider: .archive, providerID: "i/11.flac", title: "T", artist: "A", album: nil,
                           durationSeconds: 286, thumbnailURL: nil)
        let flac = SourceOffer(candidate: ia, saveQuality: SourceQuality(codec: .flac, kbps: 671, lossless: true),
                               streamQuality: SourceQuality(codec: .mp3, kbps: 178))
        let youtube = SourceOffer(candidate: yt, saveQuality: .youtubeExpected, streamQuality: .youtubeStream)
        #expect(Formatting.sourceLines(save: flac, stream: youtube)
                == ["Файл: Internet Archive · FLAC", "Поток: YouTube Music · AAC ≈ 129"])
        #expect(Formatting.sourceLines(save: nil, stream: nil) == ["Файл: сохранить неоткуда", "Поток: слушать неоткуда"])
        #expect(Formatting.sourceLine(provider: .archive, isStream: false) == "Источник: Internet Archive")
        #expect(Formatting.sourceLine(provider: .jamendo, isStream: true) == "Источник: Jamendo · поток")
    }
}
