import Foundation
import Observation
import Library
import Sourcing

/// Страница исполнителя: канал YouTube Music (шапка, «Популярное», альбомы, синглы) и «Все треки» — треклисты
/// всех релизов без дублей по популярности, собираются лениво, не больше `releaseWidth` релизов одновременно, с честным
/// счётчиком. С историей (`ArtistPopularityHistory`) у строк — стрелки мест с прошлого снимка (≈ сутки назад и раньше).
@MainActor @Observable
public final class ArtistModel {
    /// Что открыть: канал (UC…) или имя («⋯» трека библиотеки — канал неизвестен, ищем по имени).
    public enum Target: Equatable, Sendable {
        case browseID(String, name: String?)
        case name(String)
    }

    public enum State: Equatable, Sendable {
        case loading
        case loaded(ArtistPage)
        /// «Исполнитель не найден на YouTube Music».
        case notFound
        /// Причина по-русски.
        case failed(String)
    }

    public enum TracksState: Equatable, Sendable {
        /// Ещё не собирали (или сбор прервали уходом со страницы).
        case idle
        case loading
        case loaded
        /// Часть релизов не собралась; собранное видно, «Повторить» доберёт остальное.
        case failed(String)
    }

    /// Сколько релизов собирается одновременно.
    public nonisolated static let releaseWidth = 4
    /// Сколько обложек в коллаже шапки.
    public nonisolated static let collageLimit = 12

    public let target: Target
    public private(set) var state: State = .loading
    /// «Все треки», собранные на сейчас, по популярности (`ArtistDiscography.byPopularity`).
    public private(set) var tracks: [ArtistTrack] = []
    public private(set) var tracksState: TracksState = .idle
    public private(set) var releasesLoaded = 0
    /// Стрелки «Популярного»: id кандидата → изменение места с прошлого снимка. Пусто — истории ещё нет.
    public private(set) var topChanges: [String: RankChange] = [:]
    /// Стрелки «Всех треков»: `ArtistTrack.id` → изменение места. Только когда собраны все релизы: у неполного списка
    /// места со снимком не сравнимы.
    public private(set) var trackChanges: [String: RankChange] = [:]

    @ObservationIgnored private let artists: any ArtistSource
    @ObservationIgnored private let albums: any AlbumSource
    @ObservationIgnored private var details: [String: AlbumDetails] = [:]
    @ObservationIgnored private var tracksTask: Task<Void, Never>?
    @ObservationIgnored private let history: ArtistPopularityHistory?
    @ObservationIgnored private let now: () -> Date

    /// `history` — снимки мест для стрелок (nil — без стрелок); `now` — часы (в тестах — «через сутки»).
    public init(artists: any ArtistSource, albums: any AlbumSource, target: Target,
                history: ArtistPopularityHistory? = nil, now: @escaping () -> Date = { Date() }) {
        self.artists = artists
        self.albums = albums
        self.target = target
        self.history = history
        self.now = now
    }

    /// Имя для заголовка: из страницы, а до неё — из того, чем открыли.
    public var title: String {
        if case .loaded(let page) = state { return page.name }
        switch target {
        case .browseID(_, let name): return name ?? ""
        case .name(let name): return name
        }
    }

    public var page: ArtistPage? {
        if case .loaded(let page) = state { return page }
        return nil
    }

    /// Релизы для «Все треки»: альбомы, EP и синглы.
    public var releasesTotal: Int { page.map { $0.albums.count + $0.singles.count } ?? 0 }

    /// Кандидаты «Всех треков» (для «Скачать всё»), без «нет на YouTube».
    public var candidates: [Candidate] { tracks.compactMap(\.track.candidate) }

    /// Обложки коллажа: альбомы, потом синглы; до 12, без повторов.
    public var collage: [URL] {
        guard let page else { return [] }
        var seen = Set<URL>()
        return Array((page.albums + page.singles).compactMap(\.thumbnailURL).filter { seen.insert($0).inserted }
            .prefix(Self.collageLimit))
    }

    /// Загрузить канал (и «Повторить» после сбоя). Отмена — не ошибка: состояние остаётся «загружаю».
    public func load() async {
        state = .loading
        do {
            let browseID: String
            switch target {
            case .browseID(let id, _):
                browseID = id
            case .name(let name):
                guard let found = try await artists.findArtist(name: name) else {
                    state = .notFound
                    return
                }
                browseID = found.browseID
            }
            let page = try await artists.artist(browseID: browseID)
            state = .loaded(page)
            noteTop(page)
        } catch {
            guard !SearchModel.isCancellation(error) else { return }
            state = .failed(Self.describe(error))
        }
    }

    /// Собрать «Все треки»: каждый ещё не собранный релиз через album(browseID:), по `releaseWidth` за раз.
    /// Список растёт по мере ответов; повторный вызов добирает только недостающие (после сбоя — «Повторить»).
    /// Уже идущий сбор — дождаться его.
    public func loadTracks() async {
        if let running = tracksTask {
            await running.value
            return
        }
        guard let page else { return }
        let pending = ArtistDiscography.order(page.albums + page.singles).filter { details[$0.browseID] == nil }
        guard !pending.isEmpty else {
            tracksState = .loaded
            return
        }
        let task = Task { await collect(pending, page: page) }
        tracksTask = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        tracksTask = nil
    }

    private func collect(_ pending: [AlbumRef], page: ArtistPage) async {
        let total = page.albums.count + page.singles.count
        tracksState = .loading
        let source = albums
        var failures: [String] = []
        await withTaskGroup(of: (String, Result<AlbumDetails, Error>).self) { group in
            var queue = pending[...]
            func next() {
                guard let ref = queue.popFirst() else { return }
                group.addTask {
                    do { return (ref.browseID, .success(try await source.album(browseID: ref.browseID))) }
                    catch { return (ref.browseID, .failure(error)) }
                }
            }
            for _ in 0..<Self.releaseWidth { next() }
            while let (id, result) = await group.next() {
                switch result {
                case .success(let album):
                    details[id] = album
                    releasesLoaded = details.count
                    tracks = ArtistDiscography.byPopularity(ArtistDiscography.tracks(of: Array(details.values)),
                                                            top: page.topTracks, topPlays: page.topPlays)
                case .failure(let error):
                    if !SearchModel.isCancellation(error) { failures.append(Self.describe(error, plain: true)) }
                }
                if !Task.isCancelled { next() }
            }
        }
        if Task.isCancelled {
            tracksState = .idle
        } else if failures.isEmpty {
            tracksState = .loaded
            noteAllTracks(page)
        } else {
            let count = failures.count
            let verb = count % 10 == 1 && count % 100 != 11 ? "Не загрузился" : "Не загрузились"
            tracksState = .failed("\(verb) \(count) \(Self.releases(count)) из \(total): " + (failures.first ?? ""))
        }
    }

    /// Прослушивания и стрелка строки «Популярного».
    public func popularity(ofTop candidate: Candidate) -> TrackPopularity {
        TrackPopularity(plays: page?.topPlays[candidate.id], change: topChanges[candidate.id])
    }

    /// Прослушивания и стрелка строки «Всех треков».
    public func popularity(of item: ArtistTrack) -> TrackPopularity {
        TrackPopularity(plays: item.plays, change: trackChanges[item.id])
    }

    /// Страница загрузилась: стрелки «Популярного» от прошлого снимка, потом снимок сегодняшний (раз в день).
    private func noteTop(_ page: ArtistPage) {
        guard let history else { return }
        let date = now()
        topChanges = history.baseline(list: .top, artist: page.browseID, now: date)?
            .changes(of: page.topTracks, key: { TitleMatching.normalized($0.title) }, id: \.id) ?? [:]
        history.record(.top(of: page, at: date), list: .top, artist: page.browseID)
    }

    /// Собраны все релизы: стрелки «Всех треков» (только у песен с сигналом популярности), потом снимок.
    private func noteAllTracks(_ page: ArtistPage) {
        guard let history else { return }
        let date = now()
        let ranked = tracks.filter(\.isRanked)
        trackChanges = history.baseline(list: .all, artist: page.browseID, now: date)?
            .changes(of: ranked, key: \.key, id: \.id) ?? [:]
        history.record(.allTracks(tracks, at: date), list: .all, artist: page.browseID)
    }

    /// Скачанные треки исполнителя для «Слушать»: сначала в порядке «Всех треков» (по популярности, и «Популярного»),
    /// потом остальные его треки из библиотеки — в её порядке.
    public func libraryTracks(in library: [LibraryTrack]) -> [LibraryTrack] {
        let byKey = Dictionary(library.map { ($0.sourceKey, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        var result: [LibraryTrack] = []
        let known = tracks.compactMap(\.track.candidate) + (page?.topTracks ?? [])
        for candidate in known {
            if let track = byKey[candidate.id], seen.insert(track.id).inserted { result.append(track) }
        }
        for track in library where !seen.contains(track.id) && TitleMatching.sameArtist(track.artistName, title) {
            seen.insert(track.id)
            result.append(track)
        }
        return result
    }

    /// Нет сети / YouTube не отвечает — как в поиске; остальное — «Исполнитель не загрузился: …».
    /// plain — без приставки (для строки про релизы).
    public nonisolated static func describe(_ error: Error, plain: Bool = false) -> String {
        if plain { return ErrorText.networkReason(error) ?? ErrorText.reason(error) }
        return ErrorText.describe(error, failed: "Исполнитель не загрузился")
    }

    /// 1 релиз, 2 релиза, 5 релизов.
    nonisolated static func releases(_ count: Int) -> String {
        switch (count % 10, count % 100) {
        case (_, 11...14): "релизов"
        case (1, _): "релиз"
        case (2...4, _): "релиза"
        default: "релизов"
        }
    }
}
