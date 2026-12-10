import Foundation
import Observation
import Core
import Downloader
import Library
import Sourcing

/// Что положить в список: трек библиотеки (id строки `track`, скачанный или ожидающий) или строка (поиск, альбом,
/// исполнитель, поток «Сейчас играет»).
public enum ListTarget: Equatable, Hashable, Sendable {
    case track(String)
    case candidate(Candidate)
}

/// Итог «Добавить в плейлист…».
public enum AddResult: Equatable, Sendable {
    case added
    /// «Уже в плейлисте «X»».
    case alreadyThere
}

/// «Мне нравится» и плейлисты для экранов (план 16): снимок списков из базы, ♥, плейлисты, ожидающие треки
/// и их скачивание через ту же доску, что ⤓. База — вне главного потока; сбой — честная причина в `actionError`.
@MainActor @Observable
public final class LibraryLists {
    /// Снимок списков: его ведёт наблюдение базы (перестановка меняет его сразу, до записи).
    public private(set) var shelf: Shelf = .empty
    /// Почему списки не читаются; наблюдение повторяется само, первое удачное чтение причину снимает.
    public private(set) var readError: String?
    /// Почему не вышло последнее действие; следующее действие или тап по причине её снимает.
    public var actionError: String?
    /// Лайкнутые: id строк `track` и ключи источников — ♥ в строках без перебора списка.
    public private(set) var likedIDs: Set<String> = []
    public private(set) var likedKeys: Set<String> = []

    /// Плейлисты со своей обложкой: id → ревизия файла (сменилась — картинку надо загрузить заново).
    public private(set) var customCovers: [String: Int] = [:]

    @ObservationIgnored private let store: LibraryStore
    @ObservationIgnored private let covers: PlaylistCovers
    @ObservationIgnored private let board: SaveBoard
    @ObservationIgnored private let libraryKey: @MainActor (Candidate) -> String
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private var observation: Task<Void, Never>?

    /// - libraryKey: ключ библиотеки для строки — свой или того источника, с которого её сохранили (SourceAliases);
    /// - now: часы для дат лайков и плейлистов.
    public init(store: LibraryStore, board: SaveBoard,
                libraryKey: @escaping @MainActor (Candidate) -> String = { $0.id },
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store
        self.covers = PlaylistCovers(paths: store.paths)
        self.board = board
        self.libraryKey = libraryKey
        self.now = now
        board.onFinish = { [weak self] id, outcome in self?.finished(id, outcome) }
    }

    // MARK: - Чтение

    /// Подписаться на списки (один раз, при запуске). Сбой — `readError` и повтор (1, 2, 5, 10, 30 с).
    public func observe() {
        guard observation == nil else { return }
        let store = self.store
        let covers = self.covers
        Task { [weak self] in
            let found = await Task.detached(priority: .utility) { covers.all() }.value
            self?.customCovers = found
        }
        observation = Task { [weak self] in
            await RetryingObservation.run({ store.observeShelf() },
                                          onValue: { shelf in self?.apply(shelf) },
                                          onError: { error in
                                              self?.readError = error.map {
                                                  ErrorText.describe($0, failed: "Плейлисты не читаются")
                                              }
                                          })
        }
    }

    private func apply(_ shelf: Shelf) {
        self.shelf = shelf
        likedIDs = Set(shelf.liked.map(\.id))
        likedKeys = Set(shelf.liked.map(\.sourceKey))
    }

    /// Перечитать сразу: неудачная перестановка базу не тронула, наблюдение промолчит.
    private func reload() async {
        let store = self.store
        if let shelf = try? await Task.detached(priority: .userInitiated, operation: { try store.shelf() }).value {
            apply(shelf)
        }
    }

    // MARK: - ♥

    public func isLiked(_ target: ListTarget) -> Bool {
        switch target {
        case .track(let id): likedIDs.contains(id)
        case .candidate(let candidate): likedKeys.contains(candidate.id) || likedKeys.contains(libraryKey(candidate))
        }
    }

    /// ♥: поставить или снять.
    public func toggleLike(_ target: ListTarget) async {
        if isLiked(target) { await unlike(target) } else { await like(target) }
    }

    /// Поставить лайк. Несохранённая строка — ожидающей в «Мне нравится» и на скачивание тем же путём, что ⤓.
    public func like(_ target: ListTarget) async {
        await place(target, in: .liked, failed: "Не удалось поставить лайк")
    }

    /// Снять лайк: трек уходит только из «Мне нравится». Ожидающий, которого больше нет ни в одном списке, исчезает,
    /// его загрузка останавливается (решение 4).
    public func unlike(_ target: ListTarget) async {
        guard let trackID = likedTrackID(target) else { return }
        let store = self.store
        let date = now()
        guard let dropped = await perform("Не удалось убрать лайк", { try store.unlike(trackID: trackID, at: date) })
        else { return }
        if let dropped { stopSaving(dropped) }
    }

    /// id строки в «Мне нравится» для цели (строка — по своему ключу или ключу сохранённого источника).
    func likedTrackID(_ target: ListTarget) -> String? {
        switch target {
        case .track(let id):
            return likedIDs.contains(id) ? id : nil
        case .candidate(let candidate):
            let keys = [candidate.id, libraryKey(candidate)]
            return shelf.liked.first { keys.contains($0.sourceKey) }?.id
        }
    }

    // MARK: - Плейлисты

    /// Плейлисты, где цель уже лежит (✓ в листе «Добавить в плейлист…»).
    public func playlistIDs(containing target: ListTarget) -> Set<String> {
        let matches: (ListedTrack) -> Bool
        switch target {
        case .track(let id):
            matches = { $0.id == id }
        case .candidate(let candidate):
            let keys = [candidate.id, libraryKey(candidate)]
            matches = { keys.contains($0.sourceKey) }
        }
        return Set(shelf.playlists.filter { $0.items.contains(where: matches) }.map(\.id))
    }

    /// Лежит ли трек в «Мне нравится» или в плейлисте — вопрос перед удалением трека говорит об этом.
    public func isListed(trackID: String) -> Bool {
        likedIDs.contains(trackID) || shelf.playlists.contains { $0.items.contains { $0.id == trackID } }
    }

    /// «Добавить в плейлист…»: в конец; уже там — `.alreadyThere`. Несохранённая строка — ожидающей и на скачивание.
    /// nil — не вышло (причина — в `actionError`).
    public func add(_ target: ListTarget, to playlistID: String) async -> AddResult? {
        guard let placed = await place(target, in: .playlist(playlistID), failed: "Не удалось добавить в плейлист")
        else { return nil }
        return placed.added ? .added : .alreadyThere
    }

    /// Новый плейлист: его id или nil (причина — в `actionError`).
    @discardableResult
    public func createPlaylist(named name: String) async -> String? {
        let store = self.store
        let date = now()
        return await perform("Не удалось создать плейлист") { try store.createPlaylist(name: name, at: date) }
    }

    /// «Новый плейлист» в листе «Добавить в плейлист…»: создать и сразу положить.
    @discardableResult
    public func createPlaylist(named name: String, adding target: ListTarget) async -> String? {
        guard let id = await createPlaylist(named: name) else { return nil }
        _ = await add(target, to: id)
        return id
    }

    public func renamePlaylist(_ id: String, to name: String) async {
        let store = self.store
        await perform("Не удалось переименовать плейлист") { try store.renamePlaylist(id: id, to: name) }
    }

    /// Удалить плейлист; ожидающие, лежавшие только в нём, перестают качаться.
    public func deletePlaylist(_ id: String) async {
        let store = self.store
        guard let dropped = await perform("Не удалось удалить плейлист", { try store.deletePlaylist(id: id) })
        else { return }
        removeCoverFile(id)
        for pending in dropped { stopSaving(pending) }
    }

    /// Своя обложка плейлиста из выбранной картинки (квадрат, до 1200 px, JPEG).
    public func setCover(_ data: Data, for playlistID: String) async {
        let covers = self.covers
        guard await perform("Не удалось сохранить обложку", { try covers.save(data, for: playlistID) }) != nil
        else { return }
        customCovers = covers.all()
    }

    /// «Убрать свою обложку»: снова коллаж.
    public func removeCover(of playlistID: String) async {
        removeCoverFile(playlistID)
        actionError = nil
    }

    private func removeCoverFile(_ playlistID: String) {
        covers.remove(playlistID)
        customCovers[playlistID] = nil
    }

    public func remove(trackID: String, from playlistID: String) async {
        let store = self.store
        guard let dropped = await perform("Не удалось убрать из плейлиста", {
            try store.removeFromPlaylist(id: playlistID, trackID: trackID)
        }) else { return }
        if let dropped { stopSaving(dropped) }
    }

    /// Перетаскивание в «Править» (`.onMove`): порядок на экране меняется сразу, база — следом. Сбой — причина
    /// и прежний порядок из базы.
    public func move(in playlistID: String, from source: IndexSet, to destination: Int) async {
        guard let index = shelf.playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        let items = shelf.playlists[index].items
        guard let move = PlaylistOrder.move(items.map(\.id), from: source, to: destination) else { return }
        shelf.playlists[index].items = PlaylistOrder.reordered(items, from: source, to: destination)
        let store = self.store
        let moved: Void? = await perform("Не удалось переставить трек") {
            try store.movePlaylistItem(playlistID: playlistID, trackID: move.trackID, after: move.after,
                                       before: move.before)
        }
        if moved == nil { await reload() }
    }

    /// «Сохранить этот порядок» (план 27): позиции плейлиста — в порядке trackIDs (как на экране после сортировки).
    /// Экран — сразу, база — следом; сбой — причина и прежний порядок из базы. true — сохранено.
    @discardableResult
    public func saveOrder(of playlistID: String, trackIDs: [String]) async -> Bool {
        if let index = shelf.playlists.firstIndex(where: { $0.id == playlistID }) {
            let items = shelf.playlists[index].items
            let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var seen = Set<String>()
            var ordered = trackIDs.compactMap { id in seen.insert(id).inserted ? byID[id] : nil }
            ordered += items.filter { !seen.contains($0.id) }
            shelf.playlists[index].items = ordered
        }
        let store = self.store
        let saved: Void? = await perform("Не удалось сохранить порядок") {
            try store.setPlaylistOrder(playlistID: playlistID, trackIDs: trackIDs)
        }
        if saved == nil { await reload() }
        return saved != nil
    }

    // MARK: - Ожидающие

    /// Запуск: ожидающие без причины (оборвались вместе с приложением) — снова на скачивание; упавшие
    /// и остановленные ждут «Повторить» (решение 3).
    public func resumePending() async {
        let store = self.store
        // Строки постоянной очереди (план 09) продолжает DownloadJobs — здесь только ♥ и плейлисты без задачи.
        guard let pending = await perform("Не удалось продолжить скачивание", { try store.pendingTracksToResume() })
        else { return }
        for track in pending where track.failReason == nil { save(track) }
    }

    /// «Повторить»: причина снимается, трек снова на скачивании.
    public func retry(_ pending: PendingTrack) async {
        let store = self.store
        let cleared: Void? = await perform("Не удалось повторить") {
            try store.markPending(provider: pending.provider, providerID: pending.providerID, failReason: nil)
        }
        guard cleared != nil else { return }
        save(pending)
    }

    /// «Стоп» на ожидающей строке: строка остаётся — «Остановлено» и «Повторить».
    public func stopSaving(_ pending: PendingTrack) {
        board.stop(pending.candidate)
    }

    /// Что показать у ожидающей строки: ход сохранения этой сессии, иначе — сохранённая причина.
    public func status(of pending: PendingTrack) -> SaveStatus {
        Self.status(board: board.status(of: pending.candidate), stored: pending.failReason, provider: pending.provider)
    }

    /// provider — источник ожидающей строки: причина его словами (план 30: «отрывок Go+» у SoundCloud — не «Плюс»
    /// Яндекса); nil — общий текст.
    public nonisolated static func status(board: SaveStatus?, stored: String?, provider: Provider? = nil) -> SaveStatus {
        if let board { return board }
        switch stored {
        case nil: return .active(.queued)
        case "stopped": return .stopped
        case "interrupted": return .failed(SaveStatus.interruptedMessage)
        case let raw?:
            guard let failure = DownloadFailure(rawValue: raw) else { return .failed(SaveStatus.interruptedMessage) }
            return .failed(provider.map { failure.messageRU(provider: $0) } ?? failure.messageRU)
        }
    }

    // MARK: - Внутреннее

    /// Итог сохранения любой строки (SaveBoard.onFinish): скачана — ожидающий с этим ключом закрепляется (лайк,
    /// плейлисты, отметки — на скачанный трек); сбой и стоп — причина в базе, видна и после перезапуска.
    /// Ожидающего с этим ключом нет — запись ничего не меняет.
    func finished(_ id: String, _ outcome: SaveOutcome) {
        guard let source = SourceKey(id) else { return }
        let store = self.store
        Task {
            await record("Не удалось обновить списки") {
                switch outcome {
                case .saved(let trackID):
                    _ = try store.settlePending(provider: source.provider, providerID: source.providerID, into: trackID)
                case .failed(let failure):
                    try store.markPending(provider: source.provider, providerID: source.providerID,
                                          failReason: failure?.rawValue ?? "interrupted")
                case .stopped:
                    try store.markPending(provider: source.provider, providerID: source.providerID,
                                          failReason: "stopped")
                }
            }
        }
    }

    /// Положить цель. Строка, сохранённая под другим ключом (SourceAliases), — это её скачанный трек; несохранённая —
    /// ожидающей строкой и на скачивание тем же путём, что ⤓.
    @discardableResult
    private func place(_ target: ListTarget, in placement: Placement, failed: String) async -> Placed? {
        let store = self.store
        let date = now()
        switch target {
        case .track(let id):
            return await perform(failed) { try store.place(trackID: id, in: placement, at: date) }
        case .candidate(let candidate):
            let pending = PendingTrack(candidate)
            let alias = SourceKey(libraryKey(candidate))
            let placed = await perform(failed) { () throws -> Placed in
                if let alias, let saved = try store.trackID(provider: alias.provider, providerID: alias.providerID) {
                    return try store.place(trackID: saved, in: placement, at: date)
                }
                return try store.place(pending, in: placement, at: date)
            }
            if let placed, placed.isPending { save(pending) }
            return placed
        }
    }

    /// На скачивание, если ещё не качается и не скачан.
    private func save(_ pending: PendingTrack) {
        let candidate = pending.candidate
        guard !board.isActive(candidate), !board.isSaved(candidate) else { return }
        board.save(candidate)
    }

    /// Работа с базой вне главного потока. Сбой — причина в `actionError` и nil; начало действия снимает прошлую.
    @discardableResult
    private func perform<T: Sendable>(_ failed: String, _ work: @escaping @Sendable () throws -> T) async -> T? {
        actionError = nil
        do {
            return try await Task.detached(priority: .userInitiated) { try work() }.value
        } catch {
            actionError = ErrorText.describe(error, failed: failed)
            return nil
        }
    }

    /// То же для итогов в фоне: прошлую причину на экране не снимает.
    private func record(_ failed: String, _ work: @escaping @Sendable () throws -> Void) async {
        do {
            try await Task.detached(priority: .utility) { try work() }.value
        } catch {
            actionError = ErrorText.describe(error, failed: failed)
        }
    }
}

extension PendingTrack {
    /// Строка → ожидающий трек: что известно из поиска.
    public init(_ candidate: Candidate) {
        self.init(provider: candidate.provider, providerID: candidate.providerID, title: candidate.title,
                  artistName: candidate.artist, albumTitle: candidate.album,
                  albumBrowseID: candidate.album == nil ? nil : candidate.albumBrowseID,
                  durationMs: (candidate.durationSeconds ?? 0) * 1_000, thumbnailURL: candidate.thumbnailURL,
                  artists: candidate.artists)
    }

    /// Обратно: по ней — скачивание тем же путём, что ⤓, прослушка потоком и меню строки.
    public var candidate: Candidate {
        Candidate(provider: provider, providerID: providerID, title: title, artist: artistName, album: albumTitle,
                  durationSeconds: durationMs > 0 ? durationMs / 1_000 : nil, thumbnailURL: thumbnailURL,
                  albumBrowseID: albumBrowseID, artists: artists)
    }
}

/// "<provider>:<providerID>" (`Candidate.id`, `LibraryTrack.sourceKey`) → части.
struct SourceKey: Sendable {
    let provider: Provider
    let providerID: String

    init?(_ key: String) {
        let parts = key.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2, let provider = Provider(rawValue: parts[0]) else { return nil }
        self.provider = provider
        self.providerID = parts[1]
    }
}

/// Обложка строки списка: файл библиотеки или картинка из поиска.
public enum ListCover: Hashable, Sendable {
    case library(sha256: String)
    case remote(URL)
}

extension ListedTrack {
    public var cover: ListCover? {
        switch content {
        case .saved(let track): track.coverSHA256.map { .library(sha256: $0) }
        case .pending(let pending): pending.thumbnailURL.map { .remote($0) }
        }
    }
}

/// Коллаж шапки списка (решение 7).
public enum Collage {
    /// Первые четыре разные обложки; разных меньше четырёх — одна, первая; обложек нет — пусто.
    public static func covers(_ items: [ListedTrack]) -> [ListCover] {
        covers(items.map(\.cover))
    }

    /// То же для любых строк («Плейлист дня»): nil — строка без обложки.
    public static func covers(_ covers: [ListCover?]) -> [ListCover] {
        var distinct: [ListCover] = []
        for cover in covers.compactMap({ $0 }) where !distinct.contains(cover) {
            distinct.append(cover)
            if distinct.count == 4 { return distinct }
        }
        return Array(distinct.prefix(1))
    }
}

/// Перестановка строк плейлиста (`.onMove` SwiftUI): кого двигают и между кем он встаёт.
public enum PlaylistOrder {
    public struct Move: Equatable, Sendable {
        public var trackID: String
        public var after: String?
        public var before: String?

        public init(trackID: String, after: String?, before: String?) {
            self.trackID = trackID
            self.after = after
            self.before = before
        }
    }

    /// Двигают одну строку; несколько или на то же место — nil.
    public static func move(_ ids: [String], from source: IndexSet, to destination: Int) -> Move? {
        guard source.count == 1, let from = source.first, ids.indices.contains(from) else { return nil }
        let order = reordered(ids, from: source, to: destination)
        guard order != ids, let at = order.firstIndex(of: ids[from]) else { return nil }
        return Move(trackID: ids[from], after: at > 0 ? order[at - 1] : nil,
                    before: at + 1 < order.count ? order[at + 1] : nil)
    }

    /// Порядок после `.onMove`: destination — индекс в прежнем массиве, как у SwiftUI.
    public static func reordered<T>(_ items: [T], from source: IndexSet, to destination: Int) -> [T] {
        var rest: [T] = []
        var insertAt = destination
        for (index, item) in items.enumerated() {
            if source.contains(index) {
                if index < destination { insertAt -= 1 }
            } else {
                rest.append(item)
            }
        }
        let moving = source.filter { items.indices.contains($0) }.map { items[$0] }
        rest.insert(contentsOf: moving, at: min(max(insertAt, 0), rest.count))
        return rest
    }
}
