import Foundation
import Library
import Presentation

/// Страница в стеке «Поиска» или «Моё»: альбом, исполнитель, альбом библиотеки. Модель создаётся при переходе
/// и живёт, пока страница в стеке: назад-вперёд по стеку не перезагружает её. Загрузку держит сама страница,
/// а не `.task` вида (его гасит переход на следующую страницу): уход со страницы назад её отменяет,
/// повторный показ той же страницы — продолжает.
@MainActor
final class Route: Hashable {
    enum Screen {
        case album(AlbumModel)
        case artist(ArtistModel)
        /// Альбом из «Моё» → «Альбомы»: страница YouTube Music, без связи — скачанные треки.
        case libraryAlbum(LibraryAlbum, AlbumModel)
        /// Строка корня «Моё» (план 16): «Альбомы», «Треки» (в задаче 9 — и списки).
        case mine(MineRow)
        /// Плейлист (план 16): по id; строки — из снимка `LibraryLists`.
        case playlist(String)
    }

    let screen: Screen
    /// Страница ссылки из поиска: строка «По ссылке» показывает её, поэтому уход назад загрузку не гасит.
    let keepsLoading: Bool
    /// Страница загрузилась: год и browseID альбомов — в библиотеку.
    private let loaded: @MainActor (Screen) -> Void
    private var load: Task<Void, Never>?
    private var tracks: Task<Void, Never>?
    private var tracksToken = 0

    init(_ screen: Screen, keepsLoading: Bool = false, loaded: @escaping @MainActor (Screen) -> Void) {
        self.screen = screen
        self.keepsLoading = keepsLoading
        self.loaded = loaded
    }

    nonisolated static func == (lhs: Route, rhs: Route) -> Bool { lhs === rhs }
    nonisolated func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }

    /// Та же страница — второй переход на неё не нужен (двойной тап, повторный выбор в меню).
    func shows(same other: Route) -> Bool {
        switch (screen, other.screen) {
        case (.album(let lhs), .album(let rhs)): lhs.target == rhs.target
        case (.artist(let lhs), .artist(let rhs)): lhs.target == rhs.target
        case (.libraryAlbum(let lhs, _), .libraryAlbum(let rhs, _)): lhs.id == rhs.id
        case (.mine(let lhs), .mine(let rhs)): lhs == rhs
        case (.playlist(let lhs), .playlist(let rhs)): lhs == rhs
        default: false
        }
    }

    /// Загрузить страницу, если она ещё не загружена: первый показ или возврат после отменённой загрузки.
    func start() {
        if let load, !load.isCancelled { return }
        guard isLoading else { return }
        begin()
    }

    /// «Повторить» после сбоя.
    func retry() {
        load?.cancel()
        begin()
    }

    /// Страницу убрали из стека: загрузка и сбор «Всех треков» больше никому не нужны.
    func stop() {
        guard !keepsLoading else { return }
        load?.cancel()
        tracks?.cancel()
        tracks = nil
        tracksToken += 1
    }

    /// «Все треки» исполнителя: собрать (или дождаться идущего сбора). Уход со страницы сбор отменяет.
    func loadTracks() async {
        guard case .artist(let model) = screen else { return }
        if let running = tracks {
            await running.value
            return
        }
        tracksToken += 1
        let token = tracksToken
        let task = Task { [weak self] in
            await model.loadTracks()
            if let self, self.tracksToken == token { self.tracks = nil }
        }
        tracks = task
        await task.value
    }

    private var isLoading: Bool {
        switch screen {
        case .album(let model), .libraryAlbum(_, let model): model.state == .loading
        case .artist(let model): model.state == .loading
        case .mine, .playlist: false
        }
    }

    private func begin() {
        let screen = self.screen
        let loaded = self.loaded
        load = Task {
            switch screen {
            case .album(let model), .libraryAlbum(_, let model): await model.load()
            case .artist(let model): await model.load()
            case .mine, .playlist: return
            }
            guard !Task.isCancelled else { return }
            loaded(screen)
        }
    }
}
