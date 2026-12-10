import Foundation
import Core

/// Источник, который не ответил на поиск другого источника, и почему (ошибка как есть — текст даёт `ErrorText`).
public struct AltSourceFailure: Sendable {
    public var provider: Provider
    public var error: any Error

    public init(provider: Provider, error: any Error) {
        self.provider = provider
        self.error = error
    }
}

/// Итог поиска другого источника.
public struct AltResults: Sendable {
    /// Строка текущего источника, если поиск её нашёл (пометки цензуры «сейчас»).
    public var current: AltCandidate?
    /// Остальные строки, лучшие первыми (`AltRanking`).
    public var rows: [AltCandidate]
    /// Кто упал или не успел.
    public var failures: [AltSourceFailure]
    /// Кого не спрашивали: выключен в Настройках, без ключа или входа.
    public var skipped: [Provider]

    public init(current: AltCandidate?, rows: [AltCandidate], failures: [AltSourceFailure], skipped: [Provider]) {
        self.current = current
        self.rows = rows
        self.failures = failures
        self.skipped = skipped
    }
}

/// «Скачать из другого источника…»: тот же трек у всех включённых источников разом — YouTube Music, Яндекс (его
/// поиск отдаёт и другие выпуски той же песни: альбом, сингл, сборник, с цензурой и без), SoundCloud, Archive,
/// Jamendo. В отличие от единого поиска (`MultiSourceSearch`), строки не склеиваются: пользователь выбирает именно
/// источник и выпуск. Каждый источник — со своим сроком; не успел или упал — строки без него и причина
/// в `failures`. Источник, который отвечает только на свои ссылки (`LinkClaimingSource`, Bandcamp), здесь не
/// спрашивается: обычного поиска у него нет.
public struct AltSourceSearch: Sendable {
    /// Ждём каждый источник не дольше (YouTube отвечает ≈ 1 с, Archive бывает медленным).
    public static let defaultDeadline: Double = 8

    let sources: [any OfferSource]
    let preferences: SourcePreferencesBox
    let deadline: Double

    public init(sources: [any OfferSource], preferences: SourcePreferencesBox,
                deadline: Double = AltSourceSearch.defaultDeadline) {
        self.sources = sources
        self.preferences = preferences
        self.deadline = deadline
    }

    /// Ни одного включённого источника — `SourceAccessError.allDisabled`; пустой запрос — пусто без запросов.
    public func search(_ query: String, target: AltTarget) async throws -> AltResults {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefs = preferences.current
        let searchable = sources.filter { !($0 is any LinkClaimingSource) }
        let active = searchable.filter { prefs.isActive($0.provider) }
        let skipped = searchable.map(\.provider).filter { !prefs.isActive($0) }
        guard !active.isEmpty else { throw SourceAccessError.allDisabled }
        guard !text.isEmpty else { return AltResults(current: nil, rows: [], failures: [], skipped: skipped) }

        let deadline = self.deadline
        let results = await withTaskGroup(of: (Int, Result<[SourceOffer], any Error>).self) { group in
            for (index, source) in active.enumerated() {
                group.addTask {
                    do {
                        return (index, .success(try await Deadline.run(seconds: deadline) {
                            try await source.searchOffers(text)
                        }))
                    } catch {
                        return (index, .failure(error))
                    }
                }
            }
            var out = [Result<[SourceOffer], any Error>](repeating: .success([]), count: active.count)
            for await (index, result) in group { out[index] = result }
            return out
        }
        try Task.checkCancellation()

        var offers: [SourceOffer] = []
        var failures: [AltSourceFailure] = []
        for (source, result) in zip(active, results) {
            switch result {
            case .success(let found):
                offers += found
            case .failure(let error):
                if error is CancellationError || (error as? URLError)?.code == .cancelled { continue }
                failures.append(AltSourceFailure(provider: source.provider,
                                                 error: SourceAccessError.surface(error, provider: source.provider)))
            }
        }
        let ranked = AltRanking.rank(offers, target: target)
        return AltResults(current: ranked.first(where: \.isCurrent), rows: ranked.filter { !$0.isCurrent },
                          failures: failures, skipped: skipped)
    }

    /// Поток отрывка — у самого источника строки, тем же путём, что обычная прослушка (`StreamingSource`).
    public func previewStream(_ candidate: Candidate) async throws -> PlayableStream {
        guard let source = sources.first(where: { $0.provider == candidate.provider }) else {
            throw SourceAccessError.notStreamable(candidate.provider)
        }
        return try await source.playableStream(providerID: candidate.providerID)
    }
}

/// Окно отрывка: ≈ 15 с из середины трека (там обычно припев — цензура слышна сразу).
public enum PreviewWindow {
    public static let seconds: Double = 15

    /// Откуда начать: середина минус половина окна; короткий трек — с начала; длительность неизвестна — с начала.
    public static func start(duration: Double?) -> Double {
        guard let duration, duration.isFinite, duration > seconds else { return 0 }
        return max(0, duration / 2 - seconds / 2)
    }
}
