import Core

/// YouTube Music как `OfferSource`: кандидаты его поиска с ожидаемым качеством (файл — Opus ≈ 137, поток —
/// AAC ≈ 129). Точное качество файла даст resolve. Поток и resolve — у самого YouTubeSource (кэш ссылок,
/// пре-резолв, медленный путь — как в планах 02–04).
public struct YouTubeOffers: OfferSource {
    let base: any MusicSource & StreamingSource

    public init(_ base: any MusicSource & StreamingSource) {
        self.base = base
    }

    public var provider: Provider { base.provider }

    public func searchOffers(_ query: String) async throws -> [SourceOffer] {
        try await base.search(query).map(Self.offer)
    }

    public func resolve(providerID: String) async throws -> ResolvedStream {
        try await base.resolve(providerID: providerID)
    }

    public func playableStream(providerID: String) async throws -> PlayableStream {
        try await base.playableStream(providerID: providerID)
    }

    /// Строка YouTube (поиск, подсказка, альбом, ссылка) с ожидаемым качеством.
    public static func offer(_ candidate: Candidate) -> SourceOffer {
        SourceOffer(candidate: candidate, saveQuality: .youtubeExpected, streamQuality: .youtubeStream)
    }
}
