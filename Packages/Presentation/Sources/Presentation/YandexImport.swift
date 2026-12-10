import Foundation
import Observation
import Core
import Library
import Sourcing

/// Где лежит токен Яндекса (в приложении — Keychain). Значение никуда не пишется и не логируется.
public protocol YandexTokenVault: Sendable {
    func token() throws -> String?
    func save(_ token: String) throws
    func remove() throws
}

/// Сеть Яндекса и поиск «Песен» — подменяются в тестах.
public struct YandexServices: Sendable {
    public var account: @Sendable (String) async throws -> YandexAccount
    public var library: @Sendable (String, @escaping @Sendable (String) -> Void) async throws -> YandexLibrary
    public var search: @Sendable (String) async throws -> [Candidate]

    public init(account: @escaping @Sendable (String) async throws -> YandexAccount,
                library: @escaping @Sendable (String, @escaping @Sendable (String) -> Void) async throws -> YandexLibrary,
                search: @escaping @Sendable (String) async throws -> [Candidate]) {
        self.account = account
        self.library = library
        self.search = search
    }

    /// Настоящий Яндекс и «Песни» YouTube Music (тот же поиск, что во вкладке «Поиск», фильтр «Песни»).
    public static func live(youtube: YouTubeSource) -> YandexServices {
        YandexServices(account: { try await YandexMusicAPI(token: $0).account() },
                       library: { token, progress in try await YandexMusicAPI(token: token).library(progress: progress) },
                       search: { try await youtube.search($0) })
    }
}

/// Переезд из Яндекс Музыки (план 09): вход, импорт и «Подтянуть новое» (одно действие, идемпотентное), «Проверь»,
/// «Не найдено». Найденное раскладывается в «Моё» и уходит в постоянную очередь загрузок.
/// План 29: пока Яндекс отдаёт звук (вход, Плюс, источник включён — `yandexAudio`), новый трек импорта сопоставляется
/// сам с собой (точный id, без поиска) и качается с Яндекса; YouTube — запасной (`SaveRouter`). Здесь же — что известно
/// о Плюсе (`hasPlus`, `audioAccess`): от него зависит, участвует ли Яндекс в поиске и сохранении.
@MainActor
@Observable
public final class YandexImport {
    public enum Phase: Equatable, Sendable {
        case idle
        case working(String)
        case matching(done: Int, total: Int)
        case finished(String)
        case failed(String)

        public var isBusy: Bool {
            switch self {
            case .working, .matching: true
            default: false
            }
        }
    }

    public static let youtubeOff =
        "Импорту нужен YouTube Music или Яндекс Музыка с Плюсом — включи источник в «Настройки» → «Источники»"

    public private(set) var phase: Phase = .idle
    public private(set) var isSignedIn: Bool
    public private(set) var login: String?
    /// План 29: подписка Плюс — из аккаунта (вход, импорт, `checkAccount`) и по ответам загрузок; nil — неизвестно.
    public private(set) var hasPlus: Bool?
    public private(set) var summary = YandexSummary()
    public private(set) var review: [YandexRow] = []
    public private(set) var notFound: [YandexRow] = []
    public private(set) var albums: [YandexMark] = []
    public private(set) var artists: [YandexMark] = []
    public private(set) var actionError: String?

    @ObservationIgnored private let store: LibraryStore
    @ObservationIgnored private let jobs: DownloadJobs
    @ObservationIgnored private let vault: YandexTokenVault
    @ObservationIgnored private let services: YandexServices
    @ObservationIgnored private let youtubeEnabled: @MainActor () -> Bool
    @ObservationIgnored private let yandexAudio: @MainActor () -> Bool
    @ObservationIgnored private let libraryKey: @MainActor (Candidate) -> String
    @ObservationIgnored private let matchConcurrency: Int
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private var accountChecked = false

    /// - yandexAudio: Яндекс сейчас отдаёт звук (в приложении — `SourcePreferences.isActive(.yandex)`);
    /// - libraryKey: ключ библиотеки для строки (SourceAliases) — сохранённая с другого источника кладётся та;
    /// - matchConcurrency: сколько поисков сразу (тесты — 1, для порядка).
    public init(store: LibraryStore, jobs: DownloadJobs, vault: YandexTokenVault, services: YandexServices,
                youtubeEnabled: @escaping @MainActor () -> Bool,
                yandexAudio: @escaping @MainActor () -> Bool = { false },
                libraryKey: @escaping @MainActor (Candidate) -> String = { $0.id },
                matchConcurrency: Int = 3, now: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store
        self.jobs = jobs
        self.vault = vault
        self.services = services
        self.youtubeEnabled = youtubeEnabled
        self.yandexAudio = yandexAudio
        self.libraryKey = libraryKey
        self.matchConcurrency = matchConcurrency
        self.now = now
        self.isSignedIn = (try? vault.token()) != nil
    }

    // MARK: - Вход

    /// Токен из окна входа: сначала проверка аккаунтом, потом Keychain.
    public func signIn(token: String) async {
        phase = .working("Проверяю вход")
        do {
            let account = try await services.account(token)
            try vault.save(token)
            isSignedIn = true
            login = account.login
            hasPlus = account.hasPlus
            accountChecked = true
            phase = .idle
        } catch {
            phase = .failed(Self.describe(error, failed: "Вход не удался"))
        }
    }

    /// «Выйти»: токен удаляется, импортированное остаётся в библиотеке.
    public func signOut() {
        do {
            try vault.remove()
        } catch {
            actionError = Self.describe(error, failed: "Выйти не удалось")
            return
        }
        isSignedIn = false
        login = nil
        hasPlus = nil
        phase = .idle
    }

    // MARK: - Звук (план 29)

    /// Может ли Яндекс отдавать звук: вход есть и Плюс не известен как отсутствующий.
    public var audioAccess: YandexAccess {
        guard isSignedIn else { return .signedOut }
        return hasPlus == false ? .noPlus : .ready
    }

    /// Раз за запуск (открыты «Настройки»): узнать Плюс и логин. Вход отозван — выход; сеть — молча, повтор в следующий раз.
    public func checkAccount() async {
        guard isSignedIn, !accountChecked, !phase.isBusy, let token = try? vault.token() else { return }
        accountChecked = true
        do {
            let account = try await services.account(token)
            login = account.login
            hasPlus = account.hasPlus ?? hasPlus
        } catch {
            if (error as? YandexError) == .unauthorized {
                forgetToken()
            } else {
                accountChecked = false
            }
        }
    }

    /// Что источник звука узнал по ходу загрузок: полный файл — Плюс есть; 401 — вход снят. Только отрывок бывает и
    /// у подписчика (трек ограничен правообладателем), поэтому Плюс подтверждённый аккаунтом им не снимается; не
    /// подтверждённый — сначала спрашивается аккаунт (раз за запуск), молчит — значит, Плюса нет.
    public func noteAudio(_ event: YandexAudioEvent) async {
        switch event {
        case .plus(true):
            if hasPlus != true { hasPlus = true }
        case .plus(false):
            guard hasPlus == nil else { return }
            if !accountChecked { await checkAccount() }
            if hasPlus == nil { hasPlus = false }
        case .unauthorized:
            forgetToken()
        }
    }

    // MARK: - Импорт

    /// «Импортировать библиотеку» и «Подтянуть новое из Яндекса»: забрать, записать, сопоставить новое, разложить,
    /// поставить на скачивание. Повтор ничего не дублирует.
    public func run() async {
        guard !phase.isBusy else { return }
        actionError = nil
        guard youtubeEnabled() || yandexAudio() else {
            phase = .failed(Self.youtubeOff)
            return
        }
        guard let token = readToken() else { return }
        phase = .working("Проверяю вход")
        let library: YandexLibrary
        do {
            library = try await services.library(token) { [weak self] step in
                Task { @MainActor in self?.progress(step) }
            }
        } catch {
            fail(error, action: "Импорт не удался")
            return
        }
        login = library.account.login
        hasPlus = library.account.hasPlus ?? hasPlus
        let date = now()
        let recorded: Void? = await perform("Импорт не записался") { try $0.recordYandex(library, at: date) }
        guard recorded != nil else {
            phase = .failed(actionError ?? "Импорт не записался")
            return
        }
        let stopped = await settle()
        phase = stopped.map(Phase.failed) ?? .finished(Self.report(summary, skipped: library.skippedPlaylists))
    }

    /// «Это он»: строка — сопоставление; трек ложится в свои места и на скачивание.
    public func pick(_ row: YandexRow, _ candidate: StoredCandidate) async {
        let date = now()
        let saved: Void? = await perform("Выбор не сохранился") {
            try $0.setYandexMatch(id: row.track.id, state: .picked, candidates: row.candidates, chosen: candidate, at: date)
        }
        guard saved != nil else { return }
        await place()
        await jobs.pump()
        await reload()
    }

    /// «Нет подходящего»: трек уходит в «Не найдено».
    public func reject(_ row: YandexRow) async {
        let date = now()
        await perform("Не сохранилось") {
            try $0.setYandexMatch(id: row.track.id, state: .notFound, candidates: row.candidates, chosen: nil, at: date)
        }
        await reload()
    }

    /// «Искать снова»: «Не найдено» — снова в поиск (Яндекс не запрашивается).
    public func searchAgain() async {
        guard !phase.isBusy else { return }
        guard youtubeEnabled() || yandexAudio() else {
            phase = .failed(Self.youtubeOff)
            return
        }
        let date = now()
        let reset: Void? = await perform("Не удалось начать поиск заново") { try $0.resetYandexNotFound(at: date) }
        guard reset != nil else { return }
        let stopped = await settle()
        phase = stopped.map(Phase.failed) ?? .finished("Поиск заново закончен. Не найдено: \(summary.notFound).")
    }

    /// Итог, «Проверь», «Не найдено», альбомы, исполнители — из базы.
    public func reload() async {
        guard let state = await perform("Не прочитался импорт", { store in
            (try store.yandexSummary(), try store.yandexRows(.review), try store.yandexRows(.notFound),
             try store.yandexMarks(.album), try store.yandexMarks(.artist))
        }) else { return }
        (summary, review, notFound, albums, artists) = state
    }

    // MARK: - Внутри

    /// Сопоставить новое, разложить, насос очереди, экран. nil — всё прошло; иначе — причина остановки.
    private func settle() async -> String? {
        let stopped = await match()
        await place()
        await jobs.pump()
        await reload()
        return stopped
    }

    /// По `matchConcurrency` поисков сразу; итог каждого пишется сразу. Сбой — остановка (несопоставленные остаются
    /// 'new' и продолжатся в следующий раз). Яндекс отдаёт звук — поиска нет (`matchToYandex`).
    private func match() async -> String? {
        guard let rows = await perform("Не прочитались треки Яндекса", { try $0.yandexRows(.new) }) else {
            return actionError
        }
        guard !rows.isEmpty else { return nil }
        if yandexAudio() { return await matchToYandex(rows) }
        let total = rows.count
        let limit = max(1, matchConcurrency)
        let search = services.search
        let store = self.store
        let date = now()
        var done = 0
        var failure: Error?
        phase = .matching(done: 0, total: total)
        await withTaskGroup(of: Error?.self) { group in
            var queue = rows[...]
            var running = 0
            while true {
                while running < limit, failure == nil, let row = queue.popFirst() {
                    running += 1
                    group.addTask { await Self.matchOne(row.track, search: search, store: store, at: date) }
                }
                guard running > 0, let result = await group.next() else { break }
                running -= 1
                if let result {
                    failure = failure ?? result
                } else {
                    done += 1
                    phase = .matching(done: done, total: total)
                }
            }
        }
        guard let failure else { return nil }
        return "Сопоставлено \(done) из \(total) — \(Self.describe(failure, failed: "Поиск в YouTube Music не удался")); "
            + "«Подтянуть новое» продолжит"
    }

    nonisolated static func matchOne(_ track: YandexTrack, search: @escaping @Sendable (String) async throws -> [Candidate],
                                     store: LibraryStore, at date: Date) async -> Error? {
        do {
            let rows = try await search(YandexMatcher.query(track))
            switch YandexMatcher.verdict(track, rows: rows) {
            case .auto(let row):
                try store.setYandexMatch(id: track.id, state: .auto, candidates: [StoredCandidate(row)],
                                         chosen: StoredCandidate(row), at: date)
            case .review(let rows):
                try store.setYandexMatch(id: track.id, state: .review, candidates: rows.map(StoredCandidate.init),
                                         chosen: nil, at: date)
            case .notFound:
                try store.setYandexMatch(id: track.id, state: .notFound, candidates: [], chosen: nil, at: date)
            }
            return nil
        } catch {
            return error
        }
    }

    /// План 29: каждый новый трек — сам с собой (`yandex:<id>`, метаданные каталога), без сети. Тот же трек уже
    /// в библиотеке (сохранён раньше с YouTube или другого источника: ключ строки или название, исполнитель,
    /// длительность ±4 с — `RadioLibrary`) — выбирается он: кладётся сохранённый, второй раз не качается.
    private func matchToYandex(_ rows: [YandexRow]) async -> String? {
        let own = rows.map { Candidate(yandex: $0.track) }
        let keys = own.map(libraryKey)
        let date = now()
        phase = .working("Раскладываю треки Яндекса")
        let matched: Void? = await perform("Треки Яндекса не сопоставились") { store in
            let library = RadioLibrary(try store.allTracks())
            for (row, (candidate, key)) in zip(rows, zip(own, keys)) {
                let chosen = library.match(candidate, key: key)
                    .map { StoredCandidate(RadioLibrary.candidate(for: $0)) } ?? StoredCandidate(candidate)
                try store.setYandexMatch(id: row.track.id, state: .auto, candidates: [chosen], chosen: chosen, at: date)
            }
        }
        return matched == nil ? actionError : nil
    }

    /// Неразложенные места → с ключом библиотеки (сохранённая под другим источником кладётся та) → в базу.
    private func place() async {
        guard let placements = await perform("Треки не легли в списки", { try $0.yandexPlacements() }),
              !placements.isEmpty else { return }
        let routed = placements.map { item -> YandexPlacement in
            var item = item
            let candidate = item.pending.candidate
            let key = libraryKey(candidate)
            if key != candidate.id, let source = SourceKey(key) {
                item.savedAs = SourceRef(provider: source.provider, providerID: source.providerID)
            }
            return item
        }
        let date = now()
        await perform("Треки не легли в списки") { try $0.placeYandex(routed, at: date) }
    }

    private func progress(_ step: String) {
        if case .working = phase { phase = .working(step) }
    }

    private func readToken() -> String? {
        do {
            if let token = try vault.token() { return token }
            isSignedIn = false
            phase = .failed(YandexError.signedOut.messageRU)
        } catch {
            phase = .failed(Self.describe(error, failed: "Токен Яндекса не прочитался"))
        }
        return nil
    }

    /// Отозванный токен — выход: экран снова предлагает «Войти в Яндекс».
    private func fail(_ error: Error, action: String) {
        if (error as? YandexError) == .unauthorized { forgetToken() }
        phase = .failed(Self.describe(error, failed: action))
    }

    /// Токен отозван или истёк: он больше не нужен, экран снова предлагает «Войти в Яндекс».
    private func forgetToken() {
        try? vault.remove()
        isSignedIn = false
        login = nil
        hasPlus = nil
    }

    @discardableResult
    private func perform<T: Sendable>(_ failed: String, _ work: @escaping @Sendable (LibraryStore) throws -> T) async -> T? {
        let store = self.store
        do {
            return try await Task.detached(priority: .userInitiated) { try work(store) }.value
        } catch {
            actionError = ErrorText.describe(error, failed: failed)
            return nil
        }
    }

    nonisolated static func describe(_ error: Error, failed action: String) -> String {
        if let yandex = error as? YandexError { return yandex.messageRU }
        return ErrorText.describe(error, failed: action)
    }

    nonisolated static func report(_ summary: YandexSummary, skipped: [String]) -> String {
        var text = "Готово. Треков: \(summary.tracks), в «Мне нравится»: \(summary.liked), плейлистов: \(summary.playlists). "
            + "Сразу: \(summary.auto + summary.picked), проверь: \(summary.review), не найдено: \(summary.notFound)."
        if !skipped.isEmpty {
            text += " Не открылись плейлисты: " + skipped.map { "«\($0)»" }.joined(separator: ", ") + "."
        }
        return text
    }
}

extension StoredCandidate {
    public init(_ candidate: Candidate) {
        self.init(provider: candidate.provider, providerID: candidate.providerID, title: candidate.title,
                  artist: candidate.artist, album: candidate.album, durationSeconds: candidate.durationSeconds,
                  thumbnailURL: candidate.thumbnailURL, albumBrowseID: candidate.albumBrowseID)
    }

    /// Обратно — для прослушки на «Проверь».
    public var candidate: Candidate {
        Candidate(provider: provider, providerID: providerID, title: title, artist: artist, album: album,
                  durationSeconds: durationSeconds, thumbnailURL: thumbnailURL, albumBrowseID: albumBrowseID)
    }
}
