import Foundation
import Synchronization
import Testing
import Core
import Library
import Recognizer
import Sourcing
@testable import Presentation

/// План 20: дифф релизов, подписи, проверка подписок (6 часов, не больше 3 сразу), уведомления и расписание.
@MainActor @Suite(.serialized, .cleansTemp)
struct FollowModelTests {
    /// 2026-12-06 12:00 UTC.
    nonisolated static let today = Date(timeIntervalSince1970: 1_796_558_400)

    static func ref(_ id: String, year: Int?, kind: AlbumKind = .single, title: String? = nil) -> AlbumRef {
        AlbumRef(browseID: id, title: title ?? "T \(id)", artist: nil, year: year, kind: kind,
                 thumbnailURL: URL(string: "https://lh3.googleusercontent.com/\(id)"))
    }

    static var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    // MARK: - Дифф

    @Test func firstCheckSeedsEverythingAndOnlyThisYearIsRecent() {
        let fetched = [Self.ref("A", year: 2001, kind: .album), Self.ref("B", year: 2026), Self.ref("C", year: nil),
                       Self.ref("B", year: 2026)]
        let items = ReleaseDiff.diff(fetched: fetched, seen: [], firstCheck: true, currentYear: 2026)
        #expect(items.map(\.ref.browseID) == ["A", "B", "C"])
        #expect(items.map(\.isNew) == [false, true, false])
        #expect(items.map(\.quiet) == [true, true, true])
    }

    @Test func laterChecksMarkUnseenAsNewButNotOldBackCatalog() {
        let fetched = [Self.ref("SEEN", year: 2026), Self.ref("N1", year: 2026), Self.ref("N0", year: nil),
                       Self.ref("LAST", year: 2025), Self.ref("OLD", year: 2012)]
        let items = ReleaseDiff.diff(fetched: fetched, seen: ["SEEN"], firstCheck: false, currentYear: 2026)
        #expect(items.map(\.ref.browseID) == ["N1", "N0", "LAST", "OLD"])
        #expect(items.map(\.isNew) == [true, true, true, false])
        #expect(items.map(\.quiet) == [false, false, false, true])
    }

    // MARK: - Подписи

    @Test func captionNeverInventsADate() {
        #expect(ReleaseCaption.text(kind: "single", date: "2026-11-27", year: 2026) == "Сингл · 27 нояб. 2026")
        #expect(ReleaseCaption.text(kind: "album", date: nil, year: 2026) == "Альбом · 2026")
        #expect(ReleaseCaption.text(kind: "ep", date: nil, year: nil) == "EP · новое")
        #expect(ReleaseCaption.text(kind: "ep", date: "0000-00-00", year: 2025) == "EP · 2025")
        #expect(ReleaseCaption.when(date: "2026-05-01", year: nil) == "1 мая 2026")
    }

    // MARK: - Проверка

    /// Сеть-подделка: страницы по каналу, поиск по имени, даты Deezer; пик одновременных страниц.
    final class Net: Sendable {
        let pages: Mutex<[String: ArtistPage]>
        let found: [String: SuggestedArtist]
        let dates: [DeezerRelease]
        let failing: Set<String>
        private let state = Mutex<(now: Int, peak: Int, pages: [String], dates: [String])>((0, 0, [], []))

        init(pages: [String: ArtistPage], found: [String: SuggestedArtist] = [:], dates: [DeezerRelease] = [],
             failing: Set<String> = []) {
            self.pages = Mutex(pages)
            self.found = found
            self.dates = dates
            self.failing = failing
        }

        var peak: Int { state.withLock { $0.peak } }
        var pageCalls: [String] { state.withLock { $0.pages } }
        var dateCalls: [String] { state.withLock { $0.dates } }

        func set(_ page: ArtistPage) { pages.withLock { $0[page.browseID] = page } }

        var sources: FollowModel.Sources {
            FollowModel.Sources(
                artist: { id in
                    self.state.withLock { s in
                        s.now += 1
                        s.peak = max(s.peak, s.now)
                        s.pages.append(id)
                    }
                    defer { self.state.withLock { $0.now -= 1 } }
                    try await Task.sleep(for: .milliseconds(30))
                    if self.failing.contains(id) { throw URLError(.notConnectedToInternet) }
                    guard let page = self.pages.withLock({ $0[id] }) else { throw URLError(.badServerResponse) }
                    return page
                },
                findArtist: { name in self.found[name] },
                releaseDates: { artist in
                    self.state.withLock { $0.dates.append(artist) }
                    return self.dates
                },
                log: { _ in })
        }
    }

    static func page(_ id: String, _ name: String, albums: [AlbumRef] = [], singles: [AlbumRef] = []) -> ArtistPage {
        ArtistPage(browseID: id, name: name, audience: nil, photoURL: nil, topTracks: [], albums: albums,
                   singles: singles)
    }

    final class Clock: Sendable {
        let value = Mutex(Date(timeIntervalSince1970: 1_796_558_400))
        func advance(hours: Double) { value.withLock { $0 = $0.addingTimeInterval(hours * 3600) } }
        var now: @Sendable () -> Date { { self.value.withLock { $0 } } }
    }

    func model(_ net: Net, clock: Clock = Clock()) throws -> (FollowModel, LibraryStore) {
        let store = try LibraryStore(paths: StoragePaths(root: TempFiles.url("follow-model")))
        return (FollowModel(store: store, sources: net.sources, now: clock.now, calendar: Self.utc), store)
    }

    @Test func followSeedsThenANewReleaseReachesTheShelfWithADeezerDate() async throws {
        let net = Net(pages: ["UC1": Self.page("UC1", "Кино", albums: [Self.ref("OLD", year: 1989, kind: .album)],
                                              singles: [Self.ref("RECENT", year: 2026)])],
                      dates: [DeezerRelease(title: "Новая", releaseDate: "2026-12-04", recordType: "single")])
        let clock = Clock()
        let (model, _) = try model(net, clock: clock)
        _ = await model.follow(browseID: "UC1", name: "Кино").value
        #expect(model.isFollowing(browseID: "UC1", name: "Кино"))
        #expect(model.shelf.map(\.browseID) == ["RECENT"])
        #expect(model.shelf.first?.notified == true)            // затравка — без уведомления
        #expect(ReleaseNotifications.note(for: model.shelf, now: clock.now()) == nil)

        clock.advance(hours: 7)
        net.set(Self.page("UC1", "Кино", albums: [Self.ref("OLD", year: 1989, kind: .album)],
                          singles: [Self.ref("NEW", year: 2026, title: "Новая"), Self.ref("RECENT", year: 2026)]))
        let report = await model.check(force: false)
        #expect(report.checked == 1)
        #expect(report.found == 1)
        let new = try #require(model.shelf.first)
        #expect(new.browseID == "NEW")
        #expect(new.releaseDate == "2026-12-04")
        #expect(new.opened == false)
        #expect(new.notified == false)
        await model.markOpened(browseID: "NEW")
        #expect(model.shelf.first?.opened == true)
    }

    @Test func recentlyCheckedArtistIsSkippedUnlessForced() async throws {
        let net = Net(pages: ["UC1": Self.page("UC1", "Кино")])
        let clock = Clock()
        let (model, _) = try model(net, clock: clock)
        _ = await model.follow(browseID: "UC1", name: "Кино").value
        #expect(net.pageCalls.count == 1)
        clock.advance(hours: 5)
        var report = await model.check(force: false)
        #expect(report.skipped == 1)
        #expect(net.pageCalls.count == 1)
        report = await model.check(force: true)
        #expect(report.checked == 1)
        #expect(net.pageCalls.count == 2)
        clock.advance(hours: 6)
        report = await model.check(force: false)
        #expect(report.checked == 1)
        #expect(net.pageCalls.count == 3)
    }

    @Test func atMostThreeArtistsAtOnceAndOneFailureDoesNotBlockOthers() async throws {
        var pages: [String: ArtistPage] = [:]
        for i in 1...8 { pages["UC\(i)"] = Self.page("UC\(i)", "A\(i)") }
        let net = Net(pages: pages, failing: ["UC4"])
        let (model, store) = try model(net)
        for i in 1...8 { try store.follow(browseID: "UC\(i)", name: "A\(i)") }
        let report = await model.check(force: false)
        #expect(net.peak == 3)
        #expect(report.checked == 7)
        #expect(report.failed == 1)
        let failed = try #require(model.followed.first { $0.browseID == "UC4" })
        #expect(failed.checkedAt == nil)
        #expect(failed.checkError == "Нет сети")
    }

    @Test func yandexNameIsResolvedToAChannelOnFirstCheck() async throws {
        let net = Net(pages: ["UCz": Self.page("UCz", "Земфира", singles: [Self.ref("S", year: 2026)])],
                      found: ["земфира": SuggestedArtist(name: "Земфира", browseID: "UCz", thumbnailURL: nil)])
        let (model, _) = try model(net)
        let added = await model.followAll(names: ["земфира", "Никто"])
        #expect(added == 2)
        await model.check(force: false)
        let zemfira = try #require(model.followed.first { $0.name == "Земфира" })
        #expect(zemfira.browseID == "UCz")
        #expect(zemfira.checkedAt != nil)
        let nobody = try #require(model.followed.first { $0.name == "Никто" })
        #expect(nobody.checkError == "Исполнитель не найден на YouTube Music")
        #expect(model.isFollowing(browseID: "UCz", name: "Земфира"))
        #expect(model.shelf.map(\.browseID) == ["S"])
    }

    @Test func deezerIsAskedOnlyWhenSomethingIsNew() async throws {
        let net = Net(pages: ["UC1": Self.page("UC1", "Кино", albums: [Self.ref("OLD", year: 1989, kind: .album)])])
        let (model, _) = try model(net)
        _ = await model.follow(browseID: "UC1", name: "Кино").value
        #expect(net.dateCalls.isEmpty)
        #expect(model.shelf.isEmpty)
    }

    @Test func unfollowEmptiesTheShelf() async throws {
        let net = Net(pages: ["UC1": Self.page("UC1", "Кино", singles: [Self.ref("RECENT", year: 2026)])])
        let (model, _) = try model(net)
        _ = await model.follow(browseID: "UC1", name: "Кино").value
        let artist = try #require(model.followed.first)
        await model.unfollow(artist)
        #expect(model.followed.isEmpty)
        #expect(model.shelf.isEmpty)
        #expect(!model.isFollowing(browseID: "UC1", name: "Кино"))
    }

    @Test func everyCheckReportsToTheHookAndCancelStopsTheRest() async throws {
        var pages: [String: ArtistPage] = [:]
        for i in 1...9 { pages["UC\(i)"] = Self.page("UC\(i)", "A\(i)") }
        let net = Net(pages: pages)
        let (model, store) = try model(net)
        for i in 1...9 { try store.follow(browseID: "UC\(i)", name: "A\(i)") }
        var reports: [FollowModel.Report] = []
        model.onChecked = { reports.append($0) }
        let check = Task { await model.check(force: false) }
        try await Task.sleep(for: .milliseconds(10))
        model.cancelCheck()
        let report = await check.value
        #expect(report.checked < 9)
        #expect(net.pageCalls.count <= 3)
        #expect(reports == [report])
        // Отменённые не помечены проверенными — следующая проверка их возьмёт.
        let next = await model.check(force: false)
        #expect(next.checked + report.checked == 9)
        #expect(reports.count == 2)
    }

    // MARK: - Уведомления

    static func shelf(_ id: String, artist: String = "Кино", notified: Bool = false, opened: Bool = false,
                      seenHoursAgo: Double = 1, date: String? = nil) -> ShelfRelease {
        ShelfRelease(browseID: id, title: "T \(id)", artist: artist, kind: "single", year: 2026,
                     thumbnailURL: URL(string: "https://lh3/\(id)"), releaseDate: date,
                     firstSeenAt: today.addingTimeInterval(-seenHoursAgo * 3600), opened: opened, notified: notified)
    }

    @Test func oneNewReleaseGetsItsOwnNoteWithCoverAndTarget() throws {
        let release = Self.shelf("N", date: "2026-11-27")
        let note = try #require(ReleaseNotifications.note(for: [release, Self.shelf("SEED", notified: true)],
                                                          now: Self.today))
        #expect(note.title == "Новый релиз: Кино — T N")
        #expect(note.body == "Сингл · 27 нояб. 2026")
        #expect(note.releaseIDs == ["N"])
        #expect(note.target == .release(release))
        #expect(note.coverURL == URL(string: "https://lh3/N"))
    }

    @Test func severalAreGroupedAndSeedOldOrOpenedAreNever() throws {
        let shelf = [Self.shelf("A", artist: "Кино"), Self.shelf("B", artist: "Сплин"), Self.shelf("C", artist: "Кино"),
                     Self.shelf("SEED", notified: true), Self.shelf("STALE", seenHoursAgo: 24 * 4),
                     Self.shelf("SEEN", opened: true)]
        let note = try #require(ReleaseNotifications.note(for: shelf, now: Self.today))
        #expect(note.title == "3 новых релиза: Кино, Сплин")
        #expect(note.body == "T A, T B, T C")
        #expect(note.releaseIDs == ["A", "B", "C"])
        #expect(note.target == .shelf)
        #expect(note.coverURL == nil)
        #expect(ReleaseNotifications.note(for: [Self.shelf("X", notified: true)], now: Self.today) == nil)
    }

    @Test func groupTextPluralsAndLongArtistLists() throws {
        #expect(ReleaseNotifications.count(1) == "1 новый релиз")
        #expect(ReleaseNotifications.count(5) == "5 новых релизов")
        #expect(ReleaseNotifications.count(12) == "12 новых релизов")
        #expect(ReleaseNotifications.count(22) == "22 новых релиза")
        let shelf = (1...5).map { Self.shelf("R\($0)", artist: "A\($0)") }
        let note = try #require(ReleaseNotifications.note(for: shelf, now: Self.today))
        #expect(note.title == "5 новых релизов: A1, A2, A3…")
        #expect(note.body == "T R1, T R2, T R3 и ещё 2")
    }

    // MARK: - Расписание фоновой проверки

    @Test func scheduleFollowsTheEarliestDueArtist() {
        let now = Self.today
        func artist(checkedHoursAgo: Double?) -> FollowedArtist {
            FollowedArtist(id: 1, browseID: "UC", name: "A", followedAt: now,
                           checkedAt: checkedHoursAgo.map { now.addingTimeInterval(-$0 * 3600) }, checkError: nil)
        }
        #expect(RefreshSchedule.next(after: now, followed: []) == nil)
        #expect(RefreshSchedule.next(after: now, followed: [artist(checkedHoursAgo: 0)])
                == now.addingTimeInterval(6 * 3600))
        #expect(RefreshSchedule.next(after: now, followed: [artist(checkedHoursAgo: 0), artist(checkedHoursAgo: 5)])
                == now.addingTimeInterval(3600))
        #expect(RefreshSchedule.next(after: now, followed: [artist(checkedHoursAgo: nil)])
                == now.addingTimeInterval(15 * 60))
        #expect(RefreshSchedule.next(after: now, followed: [artist(checkedHoursAgo: 30)])
                == now.addingTimeInterval(15 * 60))
    }
}
