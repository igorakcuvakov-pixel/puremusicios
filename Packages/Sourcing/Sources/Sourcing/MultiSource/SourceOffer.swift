import Core

/// Трек у одного источника: что показать и что оттуда можно взять.
public struct SourceOffer: Equatable, Sendable {
    public var candidate: Candidate
    /// Качество файла для сохранения; nil — сохранить отсюда нельзя (Jamendo: автор запретил скачивание).
    public var saveQuality: SourceQuality?
    /// Качество потока для прослушки; nil — слушать отсюда нельзя.
    public var streamQuality: SourceQuality?
    /// План 30: кто залил трек (SoundCloud `user.username`) — для уверенного совпадения «загрузчик = исполнитель».
    /// nil — источник не сообщает (у остальных так и есть).
    public var uploader: String?

    public init(candidate: Candidate, saveQuality: SourceQuality?, streamQuality: SourceQuality?,
                uploader: String? = nil) {
        self.candidate = candidate
        self.saveQuality = saveQuality
        self.streamQuality = streamQuality
        self.uploader = uploader
    }

    public var provider: Provider { candidate.provider }
}

/// Источник плана 06: отдаёт предложения с честным качеством. Строки поиска и выбор при сохранении строятся
/// из них; `search` (MusicSource) — те же кандидаты без качества.
public protocol OfferSource: MusicSource, StreamingSource {
    /// Не больше 10, лучшие совпадения первыми.
    func searchOffers(_ query: String) async throws -> [SourceOffer]
    /// Тот же трек при сохранении (кандидат другого источника). По умолчанию — поиск «артист название».
    func lookup(_ candidate: Candidate) async throws -> [SourceOffer]
}

extension OfferSource {
    public func search(_ query: String) async throws -> [Candidate] {
        try await searchOffers(query).map(\.candidate)
    }

    public func lookup(_ candidate: Candidate) async throws -> [SourceOffer] {
        try await searchOffers(TrackMatcher.lookupQuery(candidate))
    }
}

/// Источник, который сам отвечает на текст особого вида (ссылка Bandcamp): такой запрос уходит только ему,
/// а обычный текст — всем остальным, но не ему.
public protocol LinkClaimingSource: Sendable {
    func claims(_ text: String) -> Bool
}
