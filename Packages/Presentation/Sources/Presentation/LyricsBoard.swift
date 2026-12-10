import Foundation
import Observation
import Core
import Library
import Sourcing

/// Чей текст показать: трек библиотеки (текст хранится у него) или поток (текст живёт до конца сессии).
public struct LyricsItem: Equatable, Sendable {
    /// Ключ доски: id трека библиотеки или id строки потока («youtube:<videoId>»).
    public let id: String
    /// Трек библиотеки — текст записывается у него; nil — поток.
    public let trackID: String?
    /// «provider:providerID»: по нему текст потока находит тот же трек, когда его сохранили.
    public let sourceKey: String
    public let query: LyricsQuery

    /// durationSeconds — длительность по файлу (движок 10b), если известна; иначе из библиотеки.
    public init(track: LibraryTrack, durationSeconds: Double? = nil) {
        id = track.id
        trackID = track.id
        sourceKey = track.sourceKey
        query = LyricsQuery(title: track.title, artist: track.artistName, album: track.albumTitle,
                            durationSeconds: durationSeconds ?? Double(track.durationMs) / 1_000)
    }

    /// Поток: id строки (`Candidate.id` = «provider:providerID») — он же sourceKey трека, когда его сохранят.
    public init(streamID: String, title: String, artist: String?, album: String?, durationSeconds: Double?) {
        id = streamID
        trackID = nil
        sourceKey = streamID
        query = LyricsQuery(title: title, artist: artist, album: album, durationSeconds: durationSeconds)
    }
}

/// Что сейчас с текстом трека.
public enum LyricsState: Equatable, Sendable {
    case loading
    /// unsaved — почему текст не записался у трека: он показан, но офлайн его не будет.
    case loaded(LyricsContent, unsaved: String? = nil)
    /// Причина по-русски («Нет сети — текст не загрузился»); «Повторить» — `refresh`.
    case failed(String)
}

/// Откуда доска берёт тексты (в тестах — подделки).
public struct LyricsSources: Sendable {
    public var fetch: @Sendable (LyricsQuery) async throws -> LyricsRecord
    public var stored: @Sendable (_ trackID: String) async throws -> LyricsRecord?
    public var save: @Sendable (_ record: LyricsRecord, _ trackID: String) async throws -> Void

    public init(fetch: @escaping @Sendable (LyricsQuery) async throws -> LyricsRecord,
                stored: @escaping @Sendable (_ trackID: String) async throws -> LyricsRecord?,
                save: @escaping @Sendable (_ record: LyricsRecord, _ trackID: String) async throws -> Void) {
        self.fetch = fetch
        self.stored = stored
        self.save = save
    }

    /// LRCLIB и библиотека; база читается и пишется вне главного потока.
    public static func live(lrclib: LRCLIB, store: LibraryStore) -> LyricsSources {
        LyricsSources(
            fetch: { query in try await lrclib.lyrics(for: query) },
            stored: { trackID in try await Task.detached { try store.lyrics(trackID: trackID) }.value },
            save: { record, trackID in
                try await Task.detached { try store.saveLyrics(record, trackID: trackID) }.value
            })
    }
}

/// Итог одного прохода: что показать и что ответил LRCLIB (в кэш сессии).
struct LyricsOutcome: Sendable {
    var state: LyricsState
    var fetched: LyricsRecord?
}

/// Тексты песен для «Сейчас играет» (план 13, решение 4).
/// - Трек библиотеки: сначала база (офлайн); нет — кэш сессии или LRCLIB, ответ записывается у трека.
/// - Поток: кэш сессии или LRCLIB; ответ живёт до конца сессии по sourceKey.
/// - Новый трек библиотеки (не из первого снимка) получает текст сразу, по одному: офлайн он уже с ним.
/// - Сбой сети не хранится (повторное открытие и «Повторить» спрашивают снова); «нет текста» хранится
///   («Поискать ещё раз» — `refresh`).
@MainActor @Observable
public final class LyricsBoard {
    /// Строка подсвечивается чуть раньше своей метки: глаз успевает к началу слов.
    public static let lead: Double = 0.2

    /// Панель «Текст» вместо обложки; только на время работы приложения.
    public var isShown = false
    private(set) var states: [String: LyricsState] = [:]

    @ObservationIgnored private let sources: LyricsSources
    /// Ответы LRCLIB этой сессии по sourceKey: поток и только что сохранённый трек.
    @ObservationIgnored private var session: [String: LyricsRecord] = [:]
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]
    /// id треков из последнего снимка библиотеки; nil — снимка ещё не было.
    @ObservationIgnored private var knownTrackIDs: Set<String>?
    @ObservationIgnored private var prefetchQueue: [LyricsItem] = []
    @ObservationIgnored private var prefetching: Task<Void, Never>?

    public init(sources: LyricsSources) {
        self.sources = sources
    }

    public func state(of item: LyricsItem) -> LyricsState? {
        states[item.id]
    }

    /// Панель открыта на этом треке: текста ещё нет или прошлый раз был сбой — загрузить.
    public func show(_ item: LyricsItem) {
        switch states[item.id] {
        case nil, .failed?: load(item, refresh: false)
        case .loading?, .loaded?: return
        }
    }

    /// «Повторить» и «Поискать ещё раз»: заново в LRCLIB, мимо базы и кэша; у трека библиотеки ответ перезапишется.
    public func refresh(_ item: LyricsItem) {
        tasks[item.id]?.cancel()
        session[item.sourceKey] = nil
        load(item, refresh: true)
    }

    /// Снимок библиотеки (`AppModel.tracks`). Первый только запоминается: старые треки получат текст при первом
    /// открытии. Новые — в очередь за текстом; удалённые доска забывает.
    public func libraryChanged(_ tracks: [LibraryTrack]) {
        let ids = Set(tracks.map(\.id))
        defer { knownTrackIDs = ids }
        guard let known = knownTrackIDs else { return }
        for gone in known.subtracting(ids) {
            tasks.removeValue(forKey: gone)?.cancel()
            states[gone] = nil
        }
        let added = tracks.filter { !known.contains($0.id) && states[$0.id] == nil }
        guard !added.isEmpty else { return }
        prefetchQueue += added.map { LyricsItem(track: $0) }
        startPrefetch()
    }

    // MARK: - Внутреннее

    private func load(_ item: LyricsItem, refresh: Bool) {
        states[item.id] = .loading
        let sources = self.sources
        let cached = refresh ? nil : session[item.sourceKey]
        tasks[item.id] = Task { [weak self] in
            let outcome = await Self.resolve(item, cached: cached, refresh: refresh, sources: sources)
            guard let self, !Task.isCancelled else { return }
            if let record = outcome.fetched { session[item.sourceKey] = record }
            states[item.id] = outcome.state
            tasks[item.id] = nil
        }
    }

    private func startPrefetch() {
        guard prefetching == nil else { return }
        prefetching = Task { [weak self] in
            while let item = self?.prefetchQueue.first {
                self?.prefetchQueue.removeFirst()
                await self?.prefetch(item)
            }
            self?.prefetching = nil
        }
    }

    /// Текст нового трека — тем же проходом, что у панели. Трек уже удалён или панель его уже грузит — пропуск.
    private func prefetch(_ item: LyricsItem) async {
        guard knownTrackIDs?.contains(item.id) == true, states[item.id] == nil else { return }
        states[item.id] = .loading
        let outcome = await Self.resolve(item, cached: session[item.sourceKey], refresh: false, sources: sources)
        guard states[item.id] == .loading, tasks[item.id] == nil else { return }       // удалён или перезапрошен
        if let record = outcome.fetched { session[item.sourceKey] = record }
        states[item.id] = outcome.state
    }

    /// Один проход: у трека библиотеки — сначала база; затем кэш сессии или LRCLIB; ответ у трека библиотеки
    /// записывается. refresh — мимо базы (кэш вызывающий уже не передал).
    nonisolated static func resolve(_ item: LyricsItem, cached: LyricsRecord?, refresh: Bool,
                                    sources: LyricsSources) async -> LyricsOutcome {
        if let trackID = item.trackID, !refresh {
            do {
                if let stored = try await sources.stored(trackID) {
                    return LyricsOutcome(state: .loaded(stored.content))
                }
            } catch {
                return LyricsOutcome(state: .failed(ErrorText.describe(error, failed: "Текст не прочитался")))
            }
        }
        let record: LyricsRecord
        var fetched: LyricsRecord?
        if let cached {
            record = cached
        } else {
            do {
                record = try await sources.fetch(item.query)
                fetched = record
            } catch {
                return LyricsOutcome(state: .failed(ErrorText.lyrics(error)))
            }
        }
        guard let trackID = item.trackID else {
            return LyricsOutcome(state: .loaded(record.content), fetched: fetched)
        }
        do {
            try await sources.save(record, trackID)
            return LyricsOutcome(state: .loaded(record.content), fetched: fetched)
        } catch {
            let reason = ErrorText.describe(error, failed: "Текст не сохранился")
            return LyricsOutcome(state: .loaded(record.content, unsaved: reason), fetched: fetched)
        }
    }
}
