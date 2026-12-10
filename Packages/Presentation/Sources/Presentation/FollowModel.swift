import Foundation
import Observation
import Library
import Recognizer
import Sourcing

/// «Следить за артистами» (план 20): подписки, проверка новых релизов и полка «Новые релизы» на Главной.
/// Проверка — при запуске и по «потянуть вниз»: не больше 3 исполнителей сразу, проверенный меньше 6 часов назад
/// пропускается (кроме «потянуть вниз»). Сбой исполнителя — в лог и в его строку, полку не блокирует.
@MainActor @Observable
public final class FollowModel {
    /// Откуда берутся данные: страница исполнителя YouTube Music, поиск канала по имени, даты Deezer, лог.
    public struct Sources: Sendable {
        public var artist: @Sendable (_ browseID: String) async throws -> ArtistPage
        public var findArtist: @Sendable (_ name: String) async throws -> SuggestedArtist?
        public var releaseDates: @Sendable (_ artist: String) async throws -> [DeezerRelease]
        public var log: @Sendable (String) -> Void

        public init(artist: @escaping @Sendable (String) async throws -> ArtistPage,
                    findArtist: @escaping @Sendable (String) async throws -> SuggestedArtist?,
                    releaseDates: @escaping @Sendable (String) async throws -> [DeezerRelease],
                    log: @escaping @Sendable (String) -> Void) {
            self.artist = artist
            self.findArtist = findArtist
            self.releaseDates = releaseDates
            self.log = log
        }

        /// Приложение: YouTube Music и Deezer (без cookie, User-Agent «Plastinka»).
        public static func live(source: some ArtistSource, lookup: MetadataLookup = MetadataLookup(),
                                log: @escaping @Sendable (String) -> Void) -> Sources {
            Sources(artist: { try await source.artist(browseID: $0) },
                    findArtist: { try await source.findArtist(name: $0) },
                    releaseDates: { try await lookup.deezerReleases(artist: $0) },
                    log: log)
        }
    }

    /// Итог проверки.
    public struct Report: Equatable, Sendable {
        public var checked = 0
        public var skipped = 0
        public var failed = 0
        /// Найдено новых релизов (не затравка).
        public var found = 0

        public init(checked: Int = 0, skipped: Int = 0, failed: Int = 0, found: Int = 0) {
            self.checked = checked
            self.skipped = skipped
            self.failed = failed
            self.found = found
        }
    }

    public nonisolated static let recheckInterval: TimeInterval = 6 * 3600
    public nonisolated static let maxConcurrent = 3

    /// Отслеживаемые по алфавиту.
    public private(set) var followed: [FollowedArtist] = []
    /// Полка «Новые релизы»: свежие первыми.
    public private(set) var shelf: [ShelfRelease] = []
    public private(set) var isChecking = false
    /// Почему не вышло последнее действие с подписками (по-русски); nil — вышло.
    public private(set) var error: String?

    let store: LibraryStore
    let sources: Sources
    let now: @Sendable () -> Date
    let calendar: Calendar
    @ObservationIgnored private var running: Task<Report, Never>?
    /// После каждой проверки (запуск, «потянуть вниз», «Следить», фон): уведомление о новых и заявка фоновой проверки.
    @ObservationIgnored public var onChecked: (@MainActor (Report) async -> Void)?

    public init(store: LibraryStore, sources: Sources, now: @escaping @Sendable () -> Date = { .now },
                calendar: Calendar = .current) {
        self.store = store
        self.sources = sources
        self.now = now
        self.calendar = calendar
    }

    /// Строка исполнителя страницы: по каналу, иначе по имени (подписка из Яндекса без канала). Без канала (строки
    /// Яндекса) — по имени у любой подписки, как `LibraryStore.followAll`.
    public func followedArtist(browseID: String?, name: String) -> FollowedArtist? {
        let key = LibraryStore.followKey(name)
        guard let browseID else { return followed.first { LibraryStore.followKey($0.name) == key } }
        if let match = followed.first(where: { $0.browseID == browseID }) { return match }
        return followed.first { $0.browseID == nil && LibraryStore.followKey($0.name) == key }
    }

    public func isFollowing(browseID: String?, name: String) -> Bool {
        followedArtist(browseID: browseID, name: name) != nil
    }

    /// Перечитать подписки и полку.
    public func load() async {
        let store = self.store
        let now = self.now()
        do {
            let (followed, shelf) = try await Task.detached(priority: .userInitiated) {
                (try store.followedArtists(), try store.shelfReleases(now: now))
            }.value
            self.followed = followed
            self.shelf = shelf
        } catch {
            self.error = ErrorText.describe(error, failed: "Не прочитались подписки")
        }
    }

    /// «Следить». Подписка пишется сразу; первая проверка исполнителя (затравка: всё виденное, «недавние» — на полку)
    /// идёт следом в фоне — кнопка её не ждёт. Возвращает эту проверку.
    @discardableResult
    public func follow(browseID: String?, name: String) async -> Task<Report, Never> {
        let store = self.store
        let date = now()
        await mutate("Не получилось подписаться") {
            _ = try store.follow(browseID: browseID, name: name, at: date)
        }
        return Task { await self.check(force: false) }
    }

    /// «Не следить»: его релизы уходят с полки.
    public func unfollow(_ artist: FollowedArtist) async {
        let store = self.store
        await mutate("Не получилось отписаться") { try store.unfollow(id: artist.id) }
    }

    /// «Следить за всеми» (исполнители из Яндекса). Сколько добавлено; проверка новых — следом в фоне.
    @discardableResult
    public func followAll(names: [String]) async -> Int {
        let store = self.store
        let date = now()
        let added = await mutate("Не получилось подписаться") { try store.followAll(names: names, at: date) } ?? 0
        if added > 0 { Task { await self.check(force: false) } }
        return added
    }

    /// Тап по релизу полки (или уведомлению): метка «новое» снимается.
    public func markOpened(browseID: String) async {
        guard shelf.contains(where: { $0.browseID == browseID && !$0.opened }) else { return }
        let store = self.store
        await mutate("Не сохранилось") { try store.markReleaseOpened(browseID: browseID) }
    }

    /// Уведомление показано: второй раз о них не сообщаем.
    public func markNotified(_ browseIDs: [String]) async {
        let store = self.store
        await mutate("Не сохранилось") { try store.markReleasesNotified(browseIDs: browseIDs) }
    }

    /// Проверить подписки. force — «потянуть вниз»: и проверенных меньше 6 часов назад. Идёт проверка — ждём её
    /// (а с force — потом ещё одну, уже с force).
    @discardableResult
    public func check(force: Bool) async -> Report {
        if let running {
            let report = await running.value
            guard force else { return report }
        }
        let task = Task {
            let report = await self.runCheck(force: force)
            await self.onChecked?(report)
            return report
        }
        running = task
        isChecking = true
        let report = await task.value
        if running == task {
            running = nil
            isChecking = false
        }
        return report
    }

    /// Конец фонового времени iOS: идущая проверка отменяется; записанное по исполнителям остаётся.
    public func cancelCheck() {
        running?.cancel()
    }

    private func runCheck(force: Bool) async -> Report {
        await load()
        let date = now()
        let year = calendar.component(.year, from: date)
        let due = followed.filter { Self.isDue($0, now: date, force: force) }
        var report = Report(skipped: followed.count - due.count)
        let store = self.store
        let sources = self.sources
        await withTaskGroup(of: Outcome.self) { group in
            var queue = due[...]
            var active = 0
            repeat {
                // Не больше трёх сразу: следующий стартует, когда кто-то закончил.
                while active < Self.maxConcurrent, !Task.isCancelled, let artist = queue.popFirst() {
                    active += 1
                    group.addTask { await Self.checkOne(artist, store: store, sources: sources, now: date, year: year) }
                }
                guard let outcome = await group.next() else { break }
                active -= 1
                switch outcome {
                case .checked(let found):
                    report.checked += 1
                    report.found += found
                case .failed: report.failed += 1
                case .cancelled: break
                }
            } while active > 0 || !queue.isEmpty
        }
        await load()
        sources.log("follow: проверено \(report.checked), пропущено \(report.skipped), сбоев \(report.failed), "
                    + "новых \(report.found)")
        return report
    }

    /// Пора проверять: никогда не проверялся, проверен 6 и больше часов назад или «потянуть вниз».
    public nonisolated static func isDue(_ artist: FollowedArtist, now: Date, force: Bool) -> Bool {
        guard !force, let checked = artist.checkedAt else { return true }
        return now.timeIntervalSince(checked) >= recheckInterval
    }

    enum Outcome: Sendable {
        case checked(found: Int)
        case failed
        case cancelled
    }

    /// Один исполнитель: канал (по имени — поиском, с записью), дискография, дифф против виденного, даты Deezer только
    /// для новых, запись. Сбой — причина в строку исполнителя и в лог, время проверки не сдвигается.
    nonisolated static func checkOne(_ artist: FollowedArtist, store: LibraryStore, sources: Sources, now: Date,
                                     year: Int) async -> Outcome {
        do {
            var artist = artist
            if artist.browseID == nil {
                guard let found = try await sources.findArtist(artist.name) else { throw FollowError.notFound }
                artist = try store.resolveFollowed(id: artist.id, browseID: found.browseID, name: found.name)
            }
            guard let browseID = artist.browseID else { throw FollowError.notFound }
            let page = try await sources.artist(browseID)
            let seen = try store.seenReleaseIDs(artistID: artist.id)
            let items = ReleaseDiff.diff(fetched: page.albums + page.singles, seen: seen,
                                         firstCheck: artist.checkedAt == nil, currentYear: year)
            var dates: [DeezerRelease] = []
            if items.contains(where: \.isNew) {
                do {
                    dates = try await sources.releaseDates(page.name)
                } catch {
                    if Task.isCancelled { return .cancelled }
                    sources.log("follow: даты Deezer для «\(page.name)» — \(error)")
                }
            }
            let records = items.map { item in
                ReleaseRecord(browseID: item.ref.browseID, title: item.ref.title, artist: item.ref.artist ?? page.name,
                              kind: item.ref.kind.rawValue, year: item.ref.year, thumbnailURL: item.ref.thumbnailURL,
                              releaseDate: item.isNew
                                  ? ReleaseDateMatch.date(title: item.ref.title, year: item.ref.year, in: dates) : nil,
                              isNew: item.isNew, quiet: item.quiet)
            }
            if Task.isCancelled { return .cancelled }
            try store.recordCheck(artistID: artist.id, releases: records, at: now)
            return .checked(found: records.filter { $0.isNew && !$0.quiet }.count)
        } catch {
            if Task.isCancelled || error is CancellationError { return .cancelled }
            let message = (error as? FollowError)?.text
                ?? ErrorText.describe(error, failed: "Не проверился «\(artist.name)»")
            sources.log("follow: «\(artist.name)» — \(message)")
            try? store.recordCheckFailure(artistID: artist.id, message: message)
            return .failed
        }
    }

    @discardableResult
    private func mutate<T: Sendable>(_ action: String, _ work: @escaping @Sendable () throws -> T) async -> T? {
        var result: T?
        do {
            result = try await Task.detached(priority: .userInitiated) { try work() }.value
            error = nil
        } catch {
            self.error = ErrorText.describe(error, failed: action)
        }
        await load()
        return result
    }
}

/// Причины сбоя проверки по-русски.
enum FollowError: Error {
    case notFound

    var text: String {
        switch self {
        case .notFound: "Исполнитель не найден на YouTube Music"
        }
    }
}
