import Foundation
import Observation
import Core
import Library
import Sourcing

/// Сеть «Плейлиста дня» (план 22): тот же трек на YouTube Music, его волна, страница релиза. Запросы — те же, что у
/// радио и альбомов (без cookie, User-Agent «Plastinka»); тесты дают фикстуры.
public struct DailySources: Sendable {
    public var findTrack: @Sendable (Candidate) async throws -> Candidate?
    /// Первая страница волны трека (videoId), строки по порядку.
    public var radio: @Sendable (_ videoID: String) async throws -> [Candidate]
    public var album: @Sendable (_ browseID: String) async throws -> AlbumDetails
    /// YouTube Music включён в «Источниках»; выключен — нового нет, без сети.
    public var youtubeEnabled: @MainActor () -> Bool

    public init(findTrack: @escaping @Sendable (Candidate) async throws -> Candidate?,
                radio: @escaping @Sendable (String) async throws -> [Candidate],
                album: @escaping @Sendable (String) async throws -> AlbumDetails,
                youtubeEnabled: @escaping @MainActor () -> Bool = { true }) {
        self.findTrack = findTrack
        self.radio = radio
        self.album = album
        self.youtubeEnabled = youtubeEnabled
    }

    public static func live(source: some RadioSource & AlbumSource,
                            youtubeEnabled: @escaping @MainActor () -> Bool) -> DailySources {
        DailySources(findTrack: { try await source.findTrack(like: $0) },
                     radio: { try await source.radio(.video($0)).tracks },
                     album: { try await source.album(browseID: $0) },
                     youtubeEnabled: youtubeEnabled)
    }
}

/// «Плейлист дня» (план 22): ~25 треков, ~90 мин — знакомое, забытое и новое (`DailyPlan`), дугой энергии
/// (`arrange` — его даёт приложение: анализы и план 12). Собирается в первый раз за локальные сутки и лежит в базе
/// (`daily_mix`): весь день, и после перезапуска, тот же; раньше — только «Обновить». Сбой — честный текст в `failure`,
/// никаких подстановок.
@MainActor @Observable
public final class DailyPlaylist {
    /// Собранный день.
    public struct Today: Equatable, Sendable {
        public var day: String
        public var items: [DailyItem]
        public var createdAt: Date

        public init(day: String, items: [DailyItem], createdAt: Date) {
            self.day = day
            self.items = items
            self.createdAt = createdAt
        }

        /// «6 декабря».
        public var title: String { DailyPlan.title(day: day) }
        /// Длительность, с (неизвестные — 0).
        public var durationSeconds: Double { items.reduce(0) { $0 + $1.durationSeconds } }
        /// «25 треков · 1 ч 32 мин».
        public var caption: String {
            [Formatting.trackCount(items.count),
             durationSeconds >= 60 ? Formatting.albumLength(Int(durationSeconds)) : nil]
                .compactMap { $0 }
                .joined(separator: " · ")
        }
        /// Новое — потоки по порядку списка (их приложение качает в хранилище байтов заранее).
        public var streams: [Candidate] {
            items.compactMap { if case .stream(let candidate) = $0.content { candidate } else { nil } }
        }
    }

    /// Почему не собрался (весь).
    public enum Failure {
        public static let needNetworkOrMusic = "Нужна сеть или хотя бы немного своей музыки"
        public static let youtubeOff = "Включи YouTube Music в «Источниках» или сохрани немного своей музыки"
        public static let nothingToStartFrom = "Пока не из чего собрать — сохрани или послушай что-нибудь"
        /// Собран, но без нового: сеть не ответила.
        public static let offlineNote = "Без нового — не было сети"
    }

    public private(set) var today: Today?
    public private(set) var isBuilding = false
    /// Почему не собрался; прежний день (если был) остаётся.
    public private(set) var failure: String?
    /// Собран, но не весь: «Без нового — не было сети».
    public private(set) var note: String?

    @ObservationIgnored private let store: LibraryStore
    @ObservationIgnored private let sources: DailySources
    @ObservationIgnored private let arrange: @MainActor ([DailyItem]) async -> [DailyItem]
    @ObservationIgnored private let libraryKeys: @MainActor (Set<String>) -> Set<String>
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let calendar: Calendar

    /// - arrange: порядок дня (дуга энергии и план 12); по умолчанию — как подобрано;
    /// - libraryKeys: ключи библиотеки с псевдонимами источников (сохранённое с другого источника — не новое);
    /// - now, calendar: часы и календарь (граница дня — локальная полночь).
    public init(store: LibraryStore, sources: DailySources,
                arrange: @escaping @MainActor ([DailyItem]) async -> [DailyItem] = { $0 },
                libraryKeys: @escaping @MainActor (Set<String>) -> Set<String> = { $0 },
                now: @escaping @Sendable () -> Date = { Date() }, calendar: Calendar = .current) {
        self.store = store
        self.sources = sources
        self.arrange = arrange
        self.libraryKeys = libraryKeys
        self.now = now
        self.calendar = calendar
    }

    /// Сегодняшний день по часам.
    public var dayKey: String { DailyPlan.dayKey(now(), calendar: calendar) }

    /// Сегодняшний: уже есть — ничего; в базе — прочитать (после перезапуска); нет — собрать. Зовётся при запуске,
    /// при возвращении приложения и с карточки: наступила полночь — новый день.
    public func ensureToday() async {
        let day = dayKey
        guard today?.day != day, !isBuilding else { return }
        isBuilding = true
        let store = self.store
        do {
            let stored = try await Task.detached(priority: .userInitiated) { try store.dailyMix(day: day) }.value
            if let stored, !stored.entries.isEmpty {
                isBuilding = false
                ready(Today(day: day, items: stored.entries.compactMap(DailyItem.init), createdAt: stored.createdAt),
                      note: nil)
                return
            }
        } catch {
            isBuilding = false
            failure = ErrorText.describe(error, failed: "Плейлист дня не читается")
            return
        }
        await build(day: day, replacing: [])
    }

    /// «Обновить»: собрать сегодняшний заново — без того, что в нём было (своё — в последнюю очередь, новое — нет).
    /// Не вышло — прежний остаётся.
    public func refresh() async {
        guard !isBuilding else { return }
        let day = dayKey
        isBuilding = true
        await build(day: day, replacing: today?.day == day ? today?.items.map(\.record) ?? [] : [])
    }

    /// «Сохранить как плейлист»: новый плейлист «Плейлист дня — 6 декабря» со строками дня по порядку (новое — ожидающим
    /// и на скачивание, как «Добавить в плейлист…»). id плейлиста; nil — не вышло (причина — в `lists.actionError`).
    public func saveAsPlaylist(_ lists: LibraryLists) async -> String? {
        guard let today else { return nil }
        guard let id = await lists.createPlaylist(named: DailyPlan.playlistName(day: today.day)) else { return nil }
        for item in today.items {
            guard await lists.add(item.listTarget, to: id) != nil else { return nil }
        }
        return id
    }

    // MARK: - Сборка

    /// isBuilding уже поднят вызывающим (двойной сборки нет).
    private func build(day: String, replacing: [DailyRecord]) async {
        failure = nil
        defer { isBuilding = false }
        let store = self.store
        let at = now()
        do {
            var inputs = try await Task.detached(priority: .userInitiated) {
                DailyInputs(day: day, now: at, tracks: try store.allTracks(), liked: try store.shelf().liked,
                            tallies: try store.journalTallies(),
                            yesterday: try store.dailyMix(before: day)?.entries.map(\.record) ?? [],
                            releases: try store.shelfReleases(now: at, limit: 10, maxAge: DailyPlan.releaseAge))
            }.value
            inputs.replaced = replacing
            inputs.libraryKeys = libraryKeys(Set(inputs.tracks.map(\.sourceKey)).union(inputs.podcastKeys))
            let fresh = await fetchFresh(inputs)
            // Подбор — сортировки по всей библиотеке и журналу: вне главного потока.
            let snapshot = inputs
            let picked = await Task.detached(priority: .userInitiated) {
                DailyPlan.select(snapshot, fresh: fresh.rows)
            }.value
            guard picked.count >= DailyPlan.minimumCount else {
                failure = fresh.youtubeOff ? Failure.youtubeOff
                    : fresh.offline ? Failure.needNetworkOrMusic : Failure.nothingToStartFrom
                return
            }
            let items = await arrange(picked)
            let records = items.map(\.record)
            try await Task.detached(priority: .userInitiated) { try store.saveDailyMix(day: day, records: records, at: at) }
                .value
            let note = fresh.offline && !items.contains { $0.kind == .fresh } ? Failure.offlineNote : nil
            ready(Today(day: day, items: items, createdAt: at), note: note)
        } catch {
            failure = ErrorText.describe(error, failed: "Плейлист дня не собрался")
        }
    }

    private func ready(_ day: Today, note: String?) {
        today = day
        failure = nil
        self.note = note
    }

    /// Новое: первые треки свежих релизов (≤ 2), потом волны семян вперемешку. offline — все запросы упали;
    /// youtubeOff — YouTube Music выключен.
    private func fetchFresh(_ inputs: DailyInputs) async -> (rows: [Candidate], offline: Bool, youtubeOff: Bool) {
        guard sources.youtubeEnabled() else { return ([], false, true) }
        let (seeds, releases, excluded) = await Task.detached(priority: .userInitiated) {
            (DailyPlan.seeds(inputs), DailyPlan.releases(inputs), DailyPlan.exclusion(inputs))
        }.value
        guard !seeds.isEmpty || !releases.isEmpty else { return ([], false, false) }
        let sources = self.sources
        // Волны семян — параллельно, порядок — как у семян.
        let waves = await withTaskGroup(of: (Int, [Candidate]?).self) { group in
            for (index, seed) in seeds.enumerated() {
                group.addTask {
                    do {
                        guard let anchor = try await sources.findTrack(seed) else { return (index, []) }
                        let rows = try await sources.radio(anchor.providerID)
                        return (index, rows.filter { $0.id != anchor.id && $0.id != seed.id })
                    } catch {
                        return (index, nil)
                    }
                }
            }
            var result = [[Candidate]?](repeating: nil, count: seeds.count)
            for await (index, rows) in group { result[index] = rows }
            return result
        }
        var failures = waves.filter { $0 == nil }.count
        var head: [Candidate] = []
        for release in releases {
            do {
                let album = try await sources.album(release.browseID)
                if let first = album.tracks.lazy.compactMap(\.candidate).first(where: { !excluded.contains($0) }) {
                    head.append(first)
                }
            } catch {
                failures += 1
            }
        }
        let rows = head + RadioStation.interleave(waves.map { $0 ?? [] })
        return (rows, failures == seeds.count + releases.count, false)
    }
}
