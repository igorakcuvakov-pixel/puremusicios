import Foundation
import Observation
import Sourcing

/// Состояние страницы альбома: треклист с кандидатом под каждый трек.
@MainActor @Observable
public final class AlbumModel {
    /// Что открыть: найденный альбом, поиск по артисту и названию («⋯» в плеере) или browseID из ссылки.
    /// Известный browseID (из строки песни или ссылки) открывает страницу сразу, без поиска альбома.
    public enum Target: Equatable, Sendable {
        case ref(AlbumRef)
        case lookup(artist: String?, title: String, browseID: String?)
        /// Ссылка на альбом YouTube Music (MPREb_…).
        case browseID(String)
    }

    public enum State: Equatable, Sendable {
        case loading
        case loaded(AlbumDetails)
        /// «Альбом не найден на YouTube Music».
        case notFound
        /// Причина по-русски.
        case failed(String)
    }

    public let target: Target
    public private(set) var state: State = .loading
    /// Последняя загрузка упала из-за сети (нет связи, YouTube не отвечает): «Моё» показывает скачанное с «Нет связи».
    public private(set) var isOffline = false

    @ObservationIgnored private let source: any AlbumSource

    public init(source: any AlbumSource, target: Target) {
        self.source = source
        self.target = target
    }

    /// Загрузить (и «Повторить» после сбоя). Отмена — не ошибка: состояние остаётся «загружаю».
    public func load() async {
        state = .loading
        do {
            guard let browseID = try await browseID() else {
                isOffline = false
                state = .notFound
                return
            }
            state = .loaded(try await source.album(browseID: browseID))
            isOffline = false
        } catch {
            guard !SearchModel.isCancellation(error) else { return }
            isOffline = SearchModel.networkReason(error) != nil
            state = .failed(Self.describe(error))
        }
    }

    /// Кандидаты треков, которых нет в `saved` (ключи `Candidate.id`), в порядке треклиста;
    /// треки «нет на YouTube» пропускаются. Пока альбом не загружен — пусто.
    public func missing(saved: Set<String>) -> [Candidate] {
        guard case .loaded(let details) = state else { return [] }
        return details.tracks.compactMap(\.candidate).filter { !saved.contains($0.id) }
    }

    /// «Альбом · 1997 · 12 треков · 53 мин»; пока альбом не загружен — пустая строка.
    public var subtitle: String {
        guard case .loaded(let details) = state else { return "" }
        return Formatting.albumSubtitle(details)
    }

    private func browseID() async throws -> String? {
        switch target {
        case .ref(let ref):
            return ref.browseID
        case .browseID(let browseID):
            return browseID
        case .lookup(_, _, let browseID?):
            return browseID
        case .lookup(let artist, let title, nil):
            return try await source.findAlbum(artist: artist, title: title)?.browseID
        }
    }

    /// Нет сети / YouTube не отвечает — как в поиске; остальное — «Альбом не загрузился: …».
    public nonisolated static func describe(_ error: Error) -> String {
        ErrorText.describe(error, failed: "Альбом не загрузился")
    }
}
