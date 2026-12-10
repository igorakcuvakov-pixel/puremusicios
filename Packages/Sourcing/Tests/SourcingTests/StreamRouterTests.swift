import Foundation
import Testing
import Core
@testable import Sourcing

struct StreamRouterTests {
    static let mp3 = PlayableStream(url: URL(string: "https://archive.org/download/x/11.mp3")!, durationSeconds: 286)
    static let aac = PlayableStream(url: URL(string: "https://rr1---sn-test.googlevideo.com/videoplayback?itag=140")!,
                                    durationSeconds: 285)

    func router(_ sources: [any OfferSource], book: OfferBook = OfferBook(),
                prefs: SourcePreferences = SourcePreferences()) -> StreamRouter {
        StreamRouter(sources: sources, preferences: SourcePreferencesBox(prefs), book: book)
    }

    @Test func youtubeUnlessBetterStreamIsKnown() {
        let vbr = OfferBook.with(Tracks.yt, [.youtube(Tracks.yt), .flac(Tracks.ia, streamKbps: 185)])
        #expect(router([], book: vbr).choices(for: Tracks.yt).map(\.provider) == [.youtube, .archive])
        let cbr = OfferBook.with(Tracks.yt, [.youtube(Tracks.yt), .flac(Tracks.ia, streamKbps: 320)])
        #expect(router([], book: cbr).choices(for: Tracks.yt).map(\.provider) == [.archive, .youtube])
        #expect(router([]).choices(for: Tracks.yt).map(\.provider) == [.youtube])
    }

    @Test func failedStreamFallsToNext() async throws {
        let youtube = FakeOfferSource(provider: .youtube, streamError: URLError(.timedOut))
        let archive = FakeOfferSource(provider: .archive, stream: Self.mp3)
        let r = router([youtube, archive], book: .with(Tracks.yt, [.youtube(Tracks.yt), .flac(Tracks.ia)]))
        #expect(try await r.playableStream(for: Tracks.yt) == RoutedStream(stream: Self.mp3, candidate: Tracks.ia))
        #expect(youtube.streams.all == [Tracks.yt.providerID])
    }

    @Test func lastFailureNamesItsSource() async {
        let archive = FakeOfferSource(provider: .archive, streamError: URLError(.cannotConnectToHost))
        let r = router([archive], book: .with(Tracks.iaLive, [.flac(Tracks.iaLive)]))
        await #expect(throws: SourceAccessError.unreachable(.archive)) { try await r.playableStream(for: Tracks.iaLive) }
    }

    @Test func cancellationIsNotFallenThrough() async {
        let youtube = FakeOfferSource(provider: .youtube, streamError: CancellationError())
        let archive = FakeOfferSource(provider: .archive, stream: Self.mp3)
        let r = router([youtube, archive], book: .with(Tracks.yt, [.youtube(Tracks.yt), .flac(Tracks.ia)]))
        await #expect(throws: CancellationError.self) { try await r.playableStream(for: Tracks.yt) }
        #expect(archive.streams.all.isEmpty)
    }

    @Test func switchedOffSourceIsSaid() async {
        let r = router([FakeOfferSource(provider: .youtube, stream: Self.aac)], prefs: SourcePreferences(disabled: [.youtube]))
        await #expect(throws: SourceAccessError.disabled(.youtube)) { try await r.playableStream(for: Tracks.yt) }
    }
}
