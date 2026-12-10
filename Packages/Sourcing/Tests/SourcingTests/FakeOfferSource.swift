import Foundation
import Core
@testable import Sourcing

/// Источник-заглушка для поиска, выбора и прослушки: отвечает заданным, записывает вызовы.
struct FakeOfferSource: OfferSource {
    var provider: Provider
    var offers: [SourceOffer] = []
    /// Ответ `lookup`; nil — те же `offers`.
    var lookupOffers: [SourceOffer]? = nil
    var error: Error? = nil
    /// Задержка ответа поиска и lookup, с.
    var delay: Double = 0
    var stream: PlayableStream? = nil
    var streamError: Error? = nil
    let queries = Calls()
    let lookups = Calls()
    let streams = Calls()

    func searchOffers(_ query: String) async throws -> [SourceOffer] {
        queries.append(query)
        if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
        if let error { throw error }
        return offers
    }

    func lookup(_ candidate: Candidate) async throws -> [SourceOffer] {
        lookups.append(candidate.id)
        if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
        if let error { throw error }
        return lookupOffers ?? offers
    }

    func resolve(providerID: String) async throws -> ResolvedStream {
        throw SourceAccessError.gone(provider)
    }

    func playableStream(providerID: String) async throws -> PlayableStream {
        streams.append(providerID)
        if let streamError { throw streamError }
        guard let stream else { throw SourceAccessError.notStreamable(provider) }
        return stream
    }
}

/// Как Bandcamp: отвечает только на свои ссылки «https://x.bandcamp.com/…».
struct FakeClaimingSource: OfferSource, LinkClaimingSource {
    var provider: Provider { .bandcamp }
    let offers: [SourceOffer]
    let queries = Calls()

    func claims(_ text: String) -> Bool { text.hasPrefix("https://x.bandcamp.com/") }

    func searchOffers(_ query: String) async throws -> [SourceOffer] {
        queries.append(query)
        return claims(query) ? offers : []
    }

    func resolve(providerID: String) async throws -> ResolvedStream { throw SourceAccessError.gone(.bandcamp) }
    func playableStream(providerID: String) async throws -> PlayableStream { throw SourceAccessError.gone(.bandcamp) }
}

/// Записывает, что просили пре-резолвить.
final class RecordingPrefetch: StreamPrefetcher {
    let ids = Calls()
    func prefetchStream(providerID: String) async { ids.append(providerID) }
}

/// Треки примеров плана 06: студийная «True Love Waits» на YouTube, Archive и Jamendo, концертная — только на Archive.
enum Tracks {
    static let yt = Candidate.make(.youtube, "yt1", "True Love Waits", "Radiohead", seconds: 285,
                                   album: "A Moon Shaped Pool", thumbnail: "https://lh3.googleusercontent.com/tlw=w544")
    static let ia = Candidate.make(.archive, "A_Moon_Shaped_Pool/A Moon Shaped Pool/11 True Love Waits.flac",
                                   "True Love Waits", "Radiohead", seconds: 286, album: "A Moon Shaped Pool",
                                   thumbnail: "https://archive.org/services/img/A_Moon_Shaped_Pool")
    static let iaLive = Candidate.make(.archive, "rh-2001-oslo/07 True Love Waits.mp3", "True Love Waits", "Radiohead",
                                       seconds: 331)
    static let jam = Candidate.make(.jamendo, "1532771", "True Love Waits", "Radiohead", seconds: 287)
}
