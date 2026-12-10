import Foundation
import Core

/// Поток, который включился, и чей он.
public struct RoutedStream: Equatable, Sendable {
    public var stream: PlayableStream
    /// Кандидат источника, чей поток играет (у строки YouTube это может быть трек Archive).
    public var candidate: Candidate

    public init(stream: PlayableStream, candidate: Candidate) {
        self.stream = stream
        self.candidate = candidate
    }

    public var provider: Provider { candidate.provider }
}

/// Откуда слушать строку по тапу: YouTube, если только у другого источника не известен поток лучше (решение
/// пользователя 2026-12-06: MP3 320 с Archive лучше AAC ≈ 129, VBR ≈ 185 — нет). Яндекс — всегда последним
/// (план 29): движок настроен на YouTube, MP3 Яндекса играет AVPlayer, если остальные не включились. Лишних запросов нет: только
/// предложения строки из последнего поиска. Не включился поток первого — следующий; отмена — сразу наружу.
public struct StreamRouter: Sendable {
    let sources: [any OfferSource]
    let preferences: SourcePreferencesBox
    let book: OfferBook

    public init(sources: [any OfferSource], preferences: SourcePreferencesBox, book: OfferBook) {
        self.sources = sources
        self.preferences = preferences
        self.book = book
    }

    public func choices(for display: Candidate) -> [SourceOffer] {
        let prefs = preferences.current
        let offers = book.offers(for: display.id) ?? [SourcePicker.assumed(display)]
        return SourceRanking.forStreaming(offers.filter { prefs.isActive($0.provider) && $0.streamQuality != nil })
    }

    public func playableStream(for display: Candidate) async throws -> RoutedStream {
        let ordered = choices(for: display)
        guard !ordered.isEmpty else {
            let prefs = preferences.current
            if !prefs.isEnabled(display.provider) { throw SourceAccessError.disabled(display.provider) }
            if display.provider == .yandex, let refusal = prefs.yandex.refusal { throw refusal }
            if !prefs.isActive(display.provider) { throw SourceAccessError.notConfigured(display.provider) }
            throw SourceAccessError.notStreamable(display.provider)
        }
        var lastError: Error = SourceAccessError.notStreamable(display.provider)
        for offer in ordered {
            guard let source = sources.first(where: { $0.provider == offer.provider }) else { continue }
            do {
                let stream = try await source.playableStream(providerID: offer.candidate.providerID)
                return RoutedStream(stream: stream, candidate: offer.candidate)
            } catch {
                if error is CancellationError || (error as? URLError)?.code == .cancelled { throw error }
                lastError = SourceAccessError.surface(error, provider: offer.provider)
            }
        }
        throw lastError
    }
}
