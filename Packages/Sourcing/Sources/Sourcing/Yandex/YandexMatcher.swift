import Foundation
import Core

/// Итог сопоставления трека Яндекса со строками «Песен» YouTube Music.
public enum MatchVerdict: Equatable, Sendable {
    case auto(Candidate)
    /// До трёх строк, лучшие первыми, — выбирает пользователь.
    case review([Candidate])
    case notFound
}

/// Трек Яндекса → строка YouTube Music (план 09, решение 3). Нормализация — та же, что у альбомов (`AlbumMatching`).
public enum YandexMatcher {
    public static let durationTolerance = 3
    public static let looseDurationTolerance = 10
    public static let reviewLimit = 3
    static let reviewScore = 4

    /// «Кино Группа крови».
    public static func query(_ track: YandexTrack) -> String {
        [track.artists.first, track.title].compactMap { $0 }.joined(separator: " ")
    }

    public static func verdict(_ track: YandexTrack, rows: [Candidate]) -> MatchVerdict {
        if let sure = rows.first(where: { isSure(track, $0) }) { return .auto(sure) }
        let scored = rows.enumerated()
            .map { (index: $0.offset, row: $0.element, score: score(track, $0.element)) }
            .filter { $0.score >= reviewScore }
            .sorted { ($0.score, -$0.index) > ($1.score, -$1.index) }
        guard !scored.isEmpty else { return .notFound }
        return .review(scored.prefix(reviewLimit).map(\.row))
    }

    /// Название, исполнитель и длительность ±3 с (обе известны).
    static func isSure(_ track: YandexTrack, _ row: Candidate) -> Bool {
        guard titleMatches(track, row), artistMatches(track, row), let gap = durationGap(track, row) else { return false }
        return gap <= durationTolerance
    }

    /// Название +2, исполнитель +2, длительность ±3 с +2 или ±10 с +1.
    static func score(_ track: YandexTrack, _ row: Candidate) -> Int {
        var score = 0
        if titleMatches(track, row) { score += 2 }
        if artistMatches(track, row) { score += 2 }
        if let gap = durationGap(track, row) {
            if gap <= durationTolerance { score += 2 } else if gap <= looseDurationTolerance { score += 1 }
        }
        return score
    }

    static func titleMatches(_ track: YandexTrack, _ row: Candidate) -> Bool {
        let title = AlbumMatching.normalized(row.title)
        return title == AlbumMatching.normalized(track.title) || title == AlbumMatching.normalized(track.displayTitle)
    }

    /// Любой исполнитель Яндекса и любой кредит строки (или её строка исполнителя).
    static func artistMatches(_ track: YandexTrack, _ row: Candidate) -> Bool {
        let names = row.artists.map(\.name) + [row.artist].compactMap { $0 }
        return track.artists.contains { artist in names.contains { AlbumMatching.artistsMatch(artist, $0) } }
    }

    /// Разница в секундах; nil — у Яндекса или у строки длительность неизвестна.
    static func durationGap(_ track: YandexTrack, _ row: Candidate) -> Int? {
        guard track.durationMs > 0, let seconds = row.durationSeconds else { return nil }
        return abs(Int((Double(track.durationMs) / 1_000).rounded()) - seconds)
    }
}
