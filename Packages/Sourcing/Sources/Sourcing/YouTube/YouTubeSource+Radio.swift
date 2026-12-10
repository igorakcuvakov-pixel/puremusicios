import Foundation

/// Радио плана 14: волна YouTube Music и тот же трек для семени из другого источника.
extension YouTubeSource: RadioSource {
    public func radio(_ start: RadioStart) async throws -> RadioPage {
        try await searcher.radio(start)
    }

    public func radioMore(_ continuation: String) async throws -> RadioPage {
        try await searcher.radioMore(continuation)
    }

    /// Строка YouTube — она сама, без сети. Иначе — «Песни» по «артист название» и первая строка, где тот же трек
    /// (`TrackMatcher.isSameTrack`: название, артист, длительность ±4 с). Не нашёлся — nil.
    public func findTrack(like candidate: Candidate) async throws -> Candidate? {
        if candidate.provider == .youtube { return candidate }
        let query = TrackMatcher.lookupQuery(candidate)
        guard !query.isEmpty else { return nil }
        return try await searcher.songs(query).first { TrackMatcher.isSameTrack($0, candidate) }
    }
}
