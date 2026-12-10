import Foundation
import Testing
import Core
@testable import Sourcing

struct MultiSourceSearchTests {
    struct Setup {
        let search: MultiSourceSearch
        let book: OfferBook
        let status: SourceStatusBoard
        let box: SourcePreferencesBox
    }

    func setup(_ sources: [any OfferSource], prefs: SourcePreferences = SourcePreferences(jamendoClientID: "k"),
               prefetcher: (any StreamPrefetcher)? = nil, deadline: Double = 1) -> Setup {
        let book = OfferBook()
        let status = SourceStatusBoard()
        let box = SourcePreferencesBox(prefs)
        return Setup(search: MultiSourceSearch(sources: sources, preferences: box, book: book, status: status,
                                               prefetcher: prefetcher, extraDeadline: deadline),
                     book: book, status: status, box: box)
    }

    @Test func oneListOffersInBook() async throws {
        let youtube = FakeOfferSource(provider: .youtube, offers: [.youtube(Tracks.yt)])
        let archive = FakeOfferSource(provider: .archive, offers: [.flac(Tracks.ia)])
        let s = setup([youtube, archive])
        #expect(try await s.search.search("radiohead true love waits") == [Tracks.yt])
        #expect(s.book.offers(for: Tracks.yt.id)?.map(\.provider) == [.archive, .youtube])
        #expect(s.status.note(for: .archive) == nil)
    }

    @Test func slowExtraIsSkippedAndNoted() async throws {
        let youtube = FakeOfferSource(provider: .youtube, offers: [.youtube(Tracks.yt)])
        let archive = FakeOfferSource(provider: .archive, offers: [.flac(Tracks.ia)], delay: 5)
        let s = setup([youtube, archive], deadline: 0.2)
        let started = ContinuousClock.now
        #expect(try await s.search.search("radiohead") == [Tracks.yt])
        #expect(ContinuousClock.now - started < .seconds(2))
        #expect(s.book.offers(for: Tracks.yt.id)?.map(\.provider) == [.youtube])
        #expect(s.status.note(for: .archive) == "не успел ответить при последнем поиске")
    }

    @Test func primaryFailureStillShowsExtras() async throws {
        let youtube = FakeOfferSource(provider: .youtube, error: URLError(.timedOut))
        let archive = FakeOfferSource(provider: .archive, offers: [.flac(Tracks.ia)])
        let s = setup([youtube, archive])
        #expect(try await s.search.search("radiohead") == [Tracks.ia])
        #expect(s.status.note(for: .youtube) == "не успел ответить при последнем поиске")
    }

    @Test func allFailedThrowsPrimaryReason() async {
        let youtube = FakeOfferSource(provider: .youtube, error: URLError(.notConnectedToInternet))
        let archive = FakeOfferSource(provider: .archive, error: URLError(.cannotConnectToHost))
        let s = setup([youtube, archive])
        await #expect(throws: URLError(.notConnectedToInternet)) { try await s.search.search("radiohead") }
        #expect(s.status.note(for: .archive) == "не ответил при последнем поиске — проверь сеть")
    }

    @Test func archiveAloneFailsWithItsName() async {
        let youtube = FakeOfferSource(provider: .youtube, offers: [.youtube(Tracks.yt)])
        let archive = FakeOfferSource(provider: .archive, error: URLError(.cannotConnectToHost))
        let s = setup([youtube, archive], prefs: SourcePreferences(disabled: [.youtube]))
        await #expect(throws: SourceAccessError.unreachable(.archive)) { try await s.search.search("radiohead") }
        #expect(youtube.queries.all.isEmpty)
    }

    @Test func disabledAndKeylessAreNotAsked() async throws {
        let youtube = FakeOfferSource(provider: .youtube, offers: [.youtube(Tracks.yt)])
        let archive = FakeOfferSource(provider: .archive, offers: [.flac(Tracks.ia)])
        let jamendo = FakeOfferSource(provider: .jamendo, offers: [.flac(Tracks.jam)])
        // Jamendo включён, но без ключа.
        let s = setup([youtube, archive, jamendo], prefs: SourcePreferences(disabled: [.archive]))
        _ = try await s.search.search("radiohead")
        #expect(youtube.queries.all == ["radiohead"])
        #expect(archive.queries.all.isEmpty)
        #expect(jamendo.queries.all.isEmpty)
    }

    @Test func nothingEnabledSaysSo() async {
        let s = setup([FakeOfferSource(provider: .youtube)], prefs: SourcePreferences(disabled: [.youtube]))
        await #expect(throws: SourceAccessError.allDisabled) { try await s.search.search("x") }
    }

    @Test func claimedLinkGoesOnlyToItsSource() async throws {
        let link = "https://x.bandcamp.com/track/song"
        let youtube = FakeOfferSource(provider: .youtube, offers: [.youtube(Tracks.yt)])
        let bandcamp = FakeClaimingSource(offers: [SourceOffer(candidate: .make(.bandcamp, link, "Song", "X", seconds: 200),
                                                               saveQuality: .bandcamp128, streamQuality: .bandcamp128)])
        let s = setup([youtube, bandcamp])
        #expect(s.search.claims(link))
        #expect(!s.search.claims("radiohead"))
        #expect(try await s.search.search(link).map(\.provider) == [.bandcamp])
        #expect(youtube.queries.all.isEmpty)
        _ = try await s.search.search("radiohead")
        #expect(bandcamp.queries.all == [link])
        s.box.set(SourcePreferences(disabled: [.bandcamp]))
        #expect(!s.search.claims(link))
    }

    @Test func prefetchOnlyForYouTubeRows() async throws {
        let prefetch = RecordingPrefetch()
        let youtube = FakeOfferSource(provider: .youtube, offers: [.youtube(Tracks.yt)])
        let archive = FakeOfferSource(provider: .archive, offers: [.flac(Tracks.ia), .flac(Tracks.iaLive)])
        let s = setup([youtube, archive], prefetcher: prefetch)
        _ = try await s.search.search("radiohead true love waits")
        await s.search.prefetchStream(providerID: Tracks.yt.providerID)
        await s.search.prefetchStream(providerID: Tracks.iaLive.providerID)
        await s.search.prefetchStream(providerID: "sugg1")   // подсказка: в книге её нет, она YouTube
        #expect(prefetch.ids.all == [Tracks.yt.providerID, "sugg1"])
        s.box.set(SourcePreferences(disabled: [.youtube]))
        await s.search.prefetchStream(providerID: "sugg2")
        #expect(prefetch.ids.all.count == 2)
    }

    @Test func youtubeOffersCarryExpectedQuality() async throws {
        struct Base: MusicSource, StreamingSource {
            var provider: Provider { .youtube }
            func search(_ query: String) async throws -> [Candidate] { [Tracks.yt] }
            func resolve(providerID: String) async throws -> ResolvedStream { throw SourceError.youtubeNoAudioStream }
            func playableStream(providerID: String) async throws -> PlayableStream { throw SourceError.youtubeNoAudioStream }
        }
        #expect(try await YouTubeOffers(Base()).searchOffers("x") == [.youtube(Tracks.yt)])
        #expect(YouTubeOffers.offer(Tracks.yt) == .youtube(Tracks.yt))
    }

    @Test func suggestionsOnlyWhileYouTubeIsOn() async throws {
        struct Fixed: SuggestionSource {
            func suggestions(for prefix: String) async throws -> TrackSuggestions {
                TrackSuggestions(artist: nil, albums: [], tracks: [Tracks.yt])
            }
        }
        let box = SourcePreferencesBox()
        let gated = GatedSuggestions(base: Fixed(), preferences: box)
        #expect(try await gated.suggestions(for: "ra").tracks == [Tracks.yt])
        box.set(SourcePreferences(disabled: [.youtube]))
        #expect(try await gated.suggestions(for: "ra") == .empty)
    }
}
