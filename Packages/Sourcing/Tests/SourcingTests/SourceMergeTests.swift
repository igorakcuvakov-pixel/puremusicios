import Testing
import Core
@testable import Sourcing

struct SourceMergeTests {
    @Test func sameTrackIsOneRowBestOfferFirst() {
        let rows = SourceMerge.merge(query: "radiohead true love waits",
                                     lists: [[.youtube(Tracks.yt)], [.flac(Tracks.ia), .flac(Tracks.iaLive)],
                                             [.streamOnly(Tracks.jam)]])
        // Концертная (331 с против 285) — другая запись: своя строка.
        #expect(rows.map(\.display) == [Tracks.yt, Tracks.iaLive])
        #expect(rows[0].offers.map(\.provider) == [.archive, .youtube, .jamendo])
        #expect(rows[1].offers.map(\.provider) == [.archive])
    }

    @Test func extraOnlyRowsAreCapped() {
        let extras = (1...8).map { SourceOffer.flac(.make(.archive, "live/\($0).flac", "Song \($0)", "Band", seconds: 100 + $0 * 10)) }
        let rows = SourceMerge.merge(query: "band", lists: [[.youtube(.make(.youtube, "v", "Other", "Band", seconds: 10))], extras])
        #expect(rows.count == 1 + SourceMerge.extraOnlyLimit)
        #expect(rows.first?.display.provider == .youtube)
    }

    @Test func moreRelevantRowsGoFirst() {
        let cover = Candidate.make(.youtube, "c", "Звезда (кавер)", "Ансамбль", seconds: 200)
        let original = Candidate.make(.archive, "kino/zvezda.flac", "Звезда по имени Солнце", "Кино", seconds: 225)
        let rows = SourceMerge.merge(query: "кино звезда", lists: [[.youtube(cover)], [.flac(original)]])
        #expect(rows.map(\.display.provider) == [.archive, .youtube])
    }

    @Test func duplicatesAreDropped() {
        let rows = SourceMerge.merge(query: "x", lists: [[.youtube(Tracks.yt), .youtube(Tracks.yt)], [.flac(Tracks.ia), .flac(Tracks.ia)]])
        #expect(rows.count == 1)
        #expect(rows[0].offers.count == 2)
    }

    @Test func baseRowsAreNeverGlued() {
        let video = Candidate.make(.youtube, "yt2", "True Love Waits", "Radiohead", seconds: 286)
        let rows = SourceMerge.merge(query: "true love waits", lists: [[.youtube(Tracks.yt), .youtube(video)]])
        #expect(rows.count == 2)
    }

    @Test func bookRemembersAndForgetsOldest() {
        let book = OfferBook(capacity: 2)
        let rows = ["a", "b", "c"].map { MergedTrack(display: .make(.youtube, $0, $0, "X"), offers: [.youtube(.make(.youtube, $0, $0, "X"))]) }
        book.record(rows)
        #expect(book.offers(for: "youtube:a") == nil)
        #expect(book.offers(for: "youtube:c")?.count == 1)
    }
}
