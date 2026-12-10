import Foundation
import Testing
import Core
@testable import Sourcing

struct VideoSearchTests {
    static let live = Candidate.make(.youtube, "liveOslo001", "True Love Waits (Live in Oslo)", "Radiohead", seconds: 331)
    static let clip = Candidate.make(.youtube, "tlwClip0001", "True Love Waits", "Radiohead", seconds: 286)
    static let concert = Candidate.make(.youtube, "concert0001", "Live in Berlin (September 2016)", "Radiohead",
                                        seconds: 7729)

    func search(_ found: [Candidate], prefs: SourcePreferences = SourcePreferences(), delay: Double = 0,
                deadline: Double = 1, book: OfferBook = OfferBook(), calls: Calls = Calls()) -> VideoSearch {
        VideoSearch(search: { query in
            calls.append(query)
            if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
            return found
        }, preferences: SourcePreferencesBox(prefs), book: book, deadline: deadline)
    }

    @Test func onlyWhileYouTubeAndVideosAreOn() async throws {
        let calls = Calls()
        #expect(try await search([Self.live], calls: calls).videos("radiohead") == [Self.live])
        let videosOff = SourcePreferences().settingVideos(enabled: false)
        #expect(try await search([Self.live], prefs: videosOff, calls: calls).videos("radiohead").isEmpty)
        let youtubeOff = SourcePreferences(disabled: [.youtube])
        #expect(try await search([Self.live], prefs: youtubeOff, calls: calls).videos("radiohead").isEmpty)
        #expect(try await search([Self.live], calls: calls).videos("https://x.bandcamp.com/track/song").isEmpty)
        #expect(calls.all == ["radiohead"])
    }

    @Test func slowVideosTimeOut() async {
        let started = ContinuousClock.now
        await #expect(throws: URLError(.timedOut)) {
            try await search([Self.live], delay: 5, deadline: 0.2).videos("radiohead")
        }
        #expect(ContinuousClock.now - started < .seconds(2))
    }

    @Test func videosAreBookedAsExactlyThisVideo() async throws {
        let book = OfferBook()
        book.record([MergedTrack(display: Self.clip, offers: [.flac(Tracks.ia), .youtube(Self.clip)])])
        _ = try await search([Self.live, Self.clip], book: book).videos("true love waits")
        #expect(book.offers(for: Self.live.id) == [YouTubeOffers.offer(Self.live)])
        // Строка песен с тем же id уже в книге — её предложения не трогаем.
        #expect(book.offers(for: Self.clip.id)?.map(\.provider) == [.archive, .youtube])
    }

    @Test func rowsSkipWhatSongsShowAndAreCapped() {
        let sameID = Candidate.make(.youtube, Tracks.yt.providerID, "True Love Waits (Official Audio)", "Radiohead",
                                    seconds: 285)
        let covers = (1...15).map { Candidate.make(.youtube, "cover\($0)", "Cover \($0)", "Band", seconds: 200) }
        let rows = VideoSearch.rows([sameID, Self.clip, Self.live, Self.live] + covers, below: [Tracks.yt])
        // sameID — тот же id, что у песни; clip — тот же трек (286 против 285 с); live — другое название.
        #expect(rows.first == Self.live)
        #expect(!rows.contains(sameID) && !rows.contains(Self.clip))
        #expect(rows.count == VideoSearch.limit)
        #expect(rows.filter { $0 == Self.live }.count == 1)
    }

    @Test func longVideosAreShownButNotPrefetched() {
        #expect(VideoSearch.isPrefetchable(Self.live))
        #expect(VideoSearch.isPrefetchable(Candidate.make(.youtube, "edge", "Edge", "X", seconds: VideoSearch.longSeconds)))
        #expect(!VideoSearch.isPrefetchable(Self.concert))
        #expect(!VideoSearch.isPrefetchable(Candidate.make(.youtube, "nodur", "No duration", "X")))
    }
}
