import Foundation
import Synchronization
import Testing
import Core
import Library
import Sourcing
@testable import Presentation

/// Сеть «Плейлиста дня» на фикстурах: волна каждого видео — свои строки, релизы — свои треклисты; журнал вызовов;
/// offline — каждый запрос падает, как без сети.
final class FakeDailyNetwork: Sendable {
    struct State {
        var waves: [String: [Candidate]] = [:]
        var albums: [String: [Candidate]] = [:]
        var calls: [String] = []
        var offline = false
    }

    let state = Mutex(State())

    var calls: [String] { state.withLock { $0.calls } }

    func sources(youtube: Bool = true) -> DailySources {
        DailySources(
            findTrack: { [self] seed in
                try state.withLock { s in
                    s.calls.append("find:\(seed.providerID)")
                    if s.offline { throw URLError(.notConnectedToInternet) }
                }
                return seed
            },
            radio: { [self] videoID in
                try state.withLock { s in
                    s.calls.append("radio:\(videoID)")
                    if s.offline { throw URLError(.notConnectedToInternet) }
                    // Как у YouTube Music: первая строка волны — само семя.
                    return [DailyFixtures.fresh(videoID)] + (s.waves[videoID] ?? (1...20).map {
                        DailyFixtures.fresh("\(videoID)-\($0)")
                    })
                }
            },
            album: { [self] browseID in
                try state.withLock { s in
                    s.calls.append("album:\(browseID)")
                    if s.offline { throw URLError(.notConnectedToInternet) }
                    let ref = AlbumRef(browseID: browseID, title: browseID, artist: "A", year: 2026, kind: .single,
                                       thumbnailURL: nil)
                    let tracks = (s.albums[browseID] ?? []).enumerated().map { i, c in
                        AlbumTrack(number: i + 1, title: c.title, durationSeconds: 200, candidate: c,
                                   matchedBySearch: false)
                    }
                    return AlbumDetails(ref: ref, artist: "A", year: 2026, trackCount: tracks.count, totalSeconds: nil,
                                        coverURL: nil, tracks: tracks)
                }
            },
            youtubeEnabled: { youtube })
    }
}

/// «Плейлист дня» поверх настоящей библиотеки (план 22): один раз в сутки, тот же после перезапуска, новый после
/// полуночи без вчерашнего, «Обновить», честные тексты без сети, «Сохранить как плейлист».
@MainActor
@Suite(.serialized, .cleansTemp)
struct DailyPlaylistTests {
    typealias F = DailyFixtures

    final class Clock: Sendable {
        let date: Mutex<Date>
        init(_ date: Date) { self.date = Mutex(date) }
        var now: @Sendable () -> Date { { [self] in date.withLock { $0 } } }
        func set(_ value: Date) { date.withLock { $0 = value } }
    }

    func makeStore() throws -> LibraryStore {
        try LibraryStore(paths: StoragePaths(root: TempFiles.url("daily")))
    }

    /// Трек, сохранённый daysAgo назад; ♥ и дослушанное прослушивание за playedDaysAgo — по желанию.
    @discardableResult
    nonisolated func commit(_ store: LibraryStore, _ n: Int, savedDaysAgo: Double = 100, liked: Bool = false,
                playedDaysAgo: Double? = nil) throws -> String {
        let name = "f\(n)-\(UUID().uuidString.lowercased())"
        let url = FileNaming.temporaryURL(base: store.paths.musicDir.appending(path: name), ext: "caf")
        try Data(repeating: 7, count: 100).write(to: url)
        let version = PackedVersion(id: name, temporaryURL: url, codec: .opus, kbps: 137, mode: .remux,
                                    step: .transparent, sizeBytes: 100, loudnessLUFS: -9, peakDB: -0.5, gainDB: -5)
        let passport = Passport(provider: .youtube, providerID: "vid\(n)",
                                source: SourceInfo(codec: .opus, container: .webm, kbps: 137, lossless: false,
                                                   sampleRate: 48_000),
                                fetchedAt: F.now)
        let id = try store.commitVersion(version, newTrack: NewTrack(title: "Песня \(n)", artistName: "Исполнитель \(n)",
                                                                     albumTitle: nil, durationMs: 200_000,
                                                                     passport: passport, cover: nil),
                                         now: F.now - savedDaysAgo * F.day)
        if liked { try store.place(trackID: id, in: .liked, at: F.now - 200 * F.day) }
        if let playedDaysAgo {
            let play = "p\(n)-\(UUID().uuidString)"
            try store.beginPlay(PlayStart(id: play, trackID: id, streamID: nil, title: "Песня \(n)",
                                          artist: "Исполнитель \(n)", album: nil, artworkURL: nil, durationSeconds: 200,
                                          startedAt: F.now - playedDaysAgo * F.day, source: .library))
            try store.updatePlay(id: play, playedSeconds: 200, endReason: .finished)
        }
        return id
    }

    /// Треки numbers разом — вне главного потока (наполнение базы не держит соседние тесты главного потока).
    nonisolated func commit(_ store: LibraryStore, _ numbers: ClosedRange<Int>, savedDaysAgo: Double = 100,
                            liked: Bool = false, playedDaysAgo: Double? = nil) async throws {
        for n in numbers { try commit(store, n, savedDaysAgo: savedDaysAgo, liked: liked, playedDaysAgo: playedDaysAgo) }
    }

    /// 30 знакомых (♥, дослушаны 20 дней назад), 30 забытых (сохранены 90 дней назад, не звучали).
    func stock(_ store: LibraryStore) async throws {
        try await commit(store, 1...30, liked: true, playedDaysAgo: 20)
        try await commit(store, 31...60, savedDaysAgo: 90)
    }

    func daily(_ store: LibraryStore, _ network: FakeDailyNetwork, clock: Clock = Clock(F.now), youtube: Bool = true,
               arrange: @escaping @MainActor ([DailyItem]) async -> [DailyItem] = { $0 }) -> DailyPlaylist {
        DailyPlaylist(store: store, sources: network.sources(youtube: youtube), arrange: arrange, now: clock.now,
                      calendar: F.moscow)
    }

    @Test func buildsOnceADayAndSurvivesRelaunch() async throws {
        let store = try makeStore()
        try await stock(store)
        let network = FakeDailyNetwork()
        let first = daily(store, network)
        await first.ensureToday()
        let today = try #require(first.today)
        #expect(today.day == "2026-12-06")
        #expect(today.items.count == 25)
        #expect(F.count(today.items, .familiar) == 12)
        #expect(F.count(today.items, .gem) == 5)
        #expect(F.count(today.items, .fresh) == 8)
        #expect(first.failure == nil)
        #expect(today.streams.map(\.id) == today.items.filter { $0.kind == .fresh }.map(\.id))
        let calls = network.calls.count
        #expect(calls > 0)

        await first.ensureToday()                                    // тот же день — ничего
        #expect(first.today == today)
        #expect(network.calls.count == calls)

        // «Перезапуск»: новая модель на той же базе, позже в тот же день — тот же список, без сети.
        let relaunched = daily(store, network, clock: Clock(F.now + 10 * 3_600))
        await relaunched.ensureToday()
        #expect(relaunched.today?.items == today.items)
        #expect(relaunched.today?.createdAt == today.createdAt)
        #expect(network.calls.count == calls)
    }

    @Test func midnightStartsANewDayWithoutYesterday() async throws {
        let store = try makeStore()
        try await stock(store)
        let network = FakeDailyNetwork()
        let clock = Clock(Date(timeIntervalSince1970: 1_796_590_740))          // 23:59 МСК
        let model = daily(store, network, clock: clock)
        await model.ensureToday()
        let yesterday = try #require(model.today)
        #expect(yesterday.day == "2026-12-06")

        clock.set(Date(timeIntervalSince1970: 1_796_590_860))                  // 00:01 МСК
        await model.ensureToday()
        let today = try #require(model.today)
        #expect(today.day == "2026-12-07")
        #expect(today.items.count == 25)
        #expect(Set(today.items.map(\.sourceKey)).isDisjoint(with: yesterday.items.map(\.sourceKey)))
        #expect(try store.dailyMix(before: "2026-12-07")?.entries.map(\.record.sourceKey)
                == yesterday.items.map(\.sourceKey))
    }

    @Test func refreshReplacesTodayAvoidingItsItems() async throws {
        let store = try makeStore()
        try await stock(store)
        let model = daily(store, FakeDailyNetwork())
        await model.ensureToday()
        let before = try #require(model.today)
        await model.refresh()
        let after = try #require(model.today)
        #expect(after.day == before.day)
        #expect(after.items.count == 25)
        #expect(Set(after.items.map(\.sourceKey)).isDisjoint(with: before.items.map(\.sourceKey)))
        #expect(try store.dailyMix(day: "2026-12-06")?.entries.map(\.record.sourceKey) == after.items.map(\.sourceKey))
    }

    /// Пустая библиотека и нет сети — честный текст, ничего не сохранено; есть своё — собран без нового, с пометкой.
    @Test func offlineIsHonest() async throws {
        let store = try makeStore()
        try store.beginPlay(PlayStart(id: "s", trackID: nil, streamID: "youtube:heard", title: "Слышал", artist: "Х",
                                      album: nil, artworkURL: nil, durationSeconds: 200, startedAt: F.now - F.day,
                                      source: .stream))
        let network = FakeDailyNetwork()
        network.state.withLock { $0.offline = true }
        let empty = daily(store, network)
        await empty.ensureToday()
        #expect(empty.today == nil)
        #expect(empty.failure == "Нужна сеть или хотя бы немного своей музыки")
        #expect(try store.dailyMix(day: "2026-12-06") == nil)

        try await commit(store, 1...30, savedDaysAgo: 5)
        let own = daily(store, network)
        await own.ensureToday()
        #expect(own.today?.items.count == 25)
        #expect(own.today?.items.allSatisfy { $0.kind == .library } == true)
        #expect(own.note == "Без нового — не было сети")
        #expect(own.failure == nil)
    }

    @Test func nothingToStartFromAndYouTubeOff() async throws {
        let store = try makeStore()
        let network = FakeDailyNetwork()
        let nothing = daily(store, network)
        await nothing.ensureToday()
        #expect(nothing.failure == "Пока не из чего собрать — сохрани или послушай что-нибудь")
        #expect(network.calls.isEmpty)

        try commit(store, 1)
        let off = daily(store, network, youtube: false)
        await off.ensureToday()
        #expect(off.failure == "Включи YouTube Music в «Источниках» или сохрани немного своей музыки")
        #expect(network.calls.isEmpty)
    }

    /// Новое: первые треки свежих релизов (уже сохранённый пропускается) — первыми, потом волны семян вперемешку.
    @Test func newReleasesLeadTheNewPart() async throws {
        let store = try makeStore()
        try await commit(store, 1...4, liked: true, playedDaysAgo: 20)
        let artist = try store.follow(browseID: "UCa", name: "A", at: F.now - F.day)
        try store.recordCheck(artistID: artist.id, releases: [
            ReleaseRecord(browseID: "MPREb_new", title: "Новый", artist: "A", kind: "single", year: 2026,
                          thumbnailURL: nil, releaseDate: nil, isNew: true),
            ReleaseRecord(browseID: "MPREb_two", title: "Второй", artist: "A", kind: "album", year: 2026,
                          thumbnailURL: nil, releaseDate: nil, isNew: true),
        ], at: F.now - F.day)
        let network = FakeDailyNetwork()
        network.state.withLock {
            $0.albums["MPREb_new"] = [F.fresh("rel1")]
            $0.albums["MPREb_two"] = [F.fresh("vid1"), F.fresh("rel2")]          // первый уже в библиотеке
            for n in 1...4 { $0.waves["vid\(n)"] = (1...5).map { F.fresh("w\(n)-\($0)") } }
        }
        let model = daily(store, network)
        await model.ensureToday()
        let fresh = try #require(model.today).items.filter { $0.kind == .fresh }.map(\.id)
        #expect(Array(fresh.prefix(2)) == ["youtube:rel1", "youtube:rel2"])
        #expect(fresh.count == 21)                                              // своих 4 — остальное новым
        #expect(!fresh.contains("youtube:vid1"))
        #expect(Set(network.calls.filter { $0.hasPrefix("album:") }) == ["album:MPREb_new", "album:MPREb_two"])
    }

    /// Порядок дня — от `arrange` (приложение: дуга энергии); он и сохраняется.
    @Test func arrangedOrderIsWhatIsStored() async throws {
        let store = try makeStore()
        try await stock(store)
        let model = daily(store, FakeDailyNetwork(), arrange: { $0.reversed() })
        await model.ensureToday()
        let today = try #require(model.today)
        #expect(today.items.first?.kind == .familiar)                          // чередование начиналось со знакомого…
        #expect(today.items.last?.kind == .familiar)                           // …и им же кончалось: FNG…NF
        let stored = try #require(try store.dailyMix(day: "2026-12-06"))
        #expect(stored.entries.compactMap(DailyItem.init) == today.items)
    }

    @Test func saveAsPlaylistCopiesTheDay() async throws {
        let store = try makeStore()
        try await stock(store)
        let model = daily(store, FakeDailyNetwork())
        await model.ensureToday()
        let today = try #require(model.today)
        let fake = FakeDownloads()
        let lists = LibraryLists(store: store, board: SaveBoard(downloads: fake.downloads), now: { F.now })
        lists.observe()

        let id = try #require(await model.saveAsPlaylist(lists))
        #expect(lists.actionError == nil)
        #expect(await eventually { lists.shelf.playlist(id)?.items.count == 25 })
        let playlist = try #require(lists.shelf.playlist(id))
        #expect(playlist.name == "Плейлист дня — 6 декабря")
        #expect(playlist.items.map(\.sourceKey) == today.items.map(\.sourceKey))
        // Новое — ожидающими и на скачивание, как «Добавить в плейлист…».
        #expect(playlist.items.filter(\.isPending).count == 8)
        #expect(await eventually { today.streams.allSatisfy { fake.hasStream($0.providerID) } })
    }
}
