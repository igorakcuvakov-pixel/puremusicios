import Foundation
import Testing
import Core
@testable import Library

/// План 20: подписки на исполнителей и увиденные релизы (схема v11).
@Suite(.cleansTemp)
struct FollowStoreTests {
    let t0 = Date(timeIntervalSince1970: 1_796_000_000)

    func store() throws -> LibraryStore {
        try LibraryStore(paths: StoragePaths(root: TempFiles.url("follow-store")))
    }

    func release(_ id: String, isNew: Bool = false, year: Int? = 2026, date: String? = nil) -> ReleaseRecord {
        ReleaseRecord(browseID: id, title: "T \(id)", artist: nil, kind: "single", year: year,
                      thumbnailURL: URL(string: "https://lh3/\(id)"), releaseDate: date, isNew: isNew)
    }

    @Test func v11FollowsV7AndApplies() throws {
        let store = try store()
        let migrations = Schema.migrator().migrations
        let v11 = try #require(migrations.firstIndex(of: "v11"))
        #expect(migrations.firstIndex(of: "v7").map { $0 < v11 } == true)
        #expect(try store.db.read { try Schema.migrator().appliedMigrations($0) } == migrations)
    }

    @Test func followIsIdempotentByChannelAndByName() throws {
        let store = try store()
        let a = try store.follow(browseID: "UC1", name: "Кино", at: t0)
        let again = try store.follow(browseID: "UC1", name: "Кино", at: t0)
        #expect(a.id == again.id)
        let byName = try store.follow(browseID: nil, name: "КИНО!", at: t0)
        #expect(byName.id == a.id)
        #expect(try store.followedArtists().count == 1)
    }

    @Test func nameOnlyFollowGetsTheChannelWhenFollowedFromThePage() throws {
        let store = try store()
        let added = try store.followAll(names: ["Земфира", "Сплин", "земфира"], at: t0)
        #expect(added == 2)
        let page = try store.follow(browseID: "UCz", name: "Земфира", at: t0)
        let all = try store.followedArtists()
        #expect(all.count == 2)
        #expect(all.first { $0.id == page.id }?.browseID == "UCz")
        #expect(try store.followAll(names: ["Земфира"], at: t0) == 0)
    }

    @Test func resolvingToAnAlreadyFollowedChannelMerges() throws {
        let store = try store()
        let page = try store.follow(browseID: "UCs", name: "Сплин", at: t0)
        try store.followAll(names: ["Splin"], at: t0)
        let byName = try #require(try store.followedArtists().first { $0.browseID == nil })
        let kept = try store.resolveFollowed(id: byName.id, browseID: "UCs", name: "Сплин")
        #expect(kept.id == page.id)
        #expect(try store.followedArtists().map(\.id) == [page.id])
    }

    @Test func checkRecordsSeenAndKeepsOldRows() throws {
        let store = try store()
        let a = try store.follow(browseID: "UC1", name: "Кино", at: t0)
        try store.recordCheck(artistID: a.id, releases: [release("M1"), release("M2", isNew: true)], at: t0)
        #expect(try store.seenReleaseIDs(artistID: a.id) == ["M1", "M2"])
        // Повтор с тем же релизом не сбрасывает его флаги и время.
        try store.recordCheck(artistID: a.id, releases: [release("M2", isNew: false), release("M3", isNew: true)],
                              at: t0.addingTimeInterval(3600))
        let shelf = try store.shelfReleases(now: t0.addingTimeInterval(3600))
        #expect(shelf.map(\.browseID) == ["M3", "M2"])
        #expect(shelf.last?.firstSeenAt == t0)
        #expect(try store.followedArtists().first?.checkedAt == t0.addingTimeInterval(3600))
    }

    @Test func failureKeepsCheckedAtAndSuccessClearsTheError() throws {
        let store = try store()
        let a = try store.follow(browseID: "UC1", name: "Кино", at: t0)
        try store.recordCheck(artistID: a.id, releases: [], at: t0)
        try store.recordCheckFailure(artistID: a.id, message: "нет сети")
        var row = try #require(try store.followedArtists().first)
        #expect(row.checkedAt == t0)
        #expect(row.checkError == "нет сети")
        try store.recordCheck(artistID: a.id, releases: [], at: t0.addingTimeInterval(10))
        row = try #require(try store.followedArtists().first)
        #expect(row.checkError == nil)
    }

    @Test func unfollowRemovesReleasesFromTheShelf() throws {
        let store = try store()
        let a = try store.follow(browseID: "UC1", name: "Кино", at: t0)
        try store.recordCheck(artistID: a.id, releases: [release("M1", isNew: true)], at: t0)
        #expect(try store.shelfReleases(now: t0).count == 1)
        try store.unfollow(id: a.id)
        #expect(try store.shelfReleases(now: t0).isEmpty)
        #expect(try store.followedArtists().isEmpty)
        // Проверка, закончившаяся после «Не следить», ничего не воскрешает.
        try store.recordCheck(artistID: a.id, releases: [release("M1", isNew: true)], at: t0)
        #expect(try store.shelfReleases(now: t0).isEmpty)
    }

    @Test func shelfShowsOnlyNewRecentAndUsesTheFollowedName() throws {
        let store = try store()
        let a = try store.follow(browseID: "UC1", name: "Кино", at: t0)
        try store.recordCheck(artistID: a.id, releases: [release("OLD", isNew: true)], at: t0)
        let later = t0.addingTimeInterval(91 * 24 * 3600)
        try store.recordCheck(artistID: a.id, releases: [release("SEEN"), release("NEW", isNew: true)], at: later)
        let shelf = try store.shelfReleases(now: later)
        #expect(shelf.map(\.browseID) == ["NEW"])
        #expect(shelf.first?.artist == "Кино")
        #expect(shelf.first?.opened == false)
    }

    @Test func openingClearsTheBadgeAndNotifiedIsRemembered() throws {
        let store = try store()
        let a = try store.follow(browseID: "UC1", name: "Кино", at: t0)
        try store.recordCheck(artistID: a.id, releases: [release("M1", isNew: true), release("M2", isNew: true)], at: t0)
        try store.markReleaseOpened(browseID: "M1")
        try store.markReleasesNotified(browseIDs: ["M2"])
        let shelf = Dictionary(uniqueKeysWithValues: try store.shelfReleases(now: t0).map { ($0.browseID, $0) })
        #expect(shelf["M1"]?.opened == true)
        #expect(shelf["M2"]?.opened == false)
        #expect(shelf["M2"]?.notified == true)
        #expect(shelf["M1"]?.notified == false)
    }

    @Test func quietSeedIsBornNotified() throws {
        let store = try store()
        let a = try store.follow(browseID: "UC1", name: "Кино", at: t0)
        var seed = release("SEED", isNew: true)
        seed.quiet = true
        try store.recordCheck(artistID: a.id, releases: [seed, release("LOUD", isNew: true)], at: t0)
        let shelf = Dictionary(uniqueKeysWithValues: try store.shelfReleases(now: t0).map { ($0.browseID, $0) })
        #expect(shelf["SEED"]?.notified == true)
        #expect(shelf["LOUD"]?.notified == false)
    }

    @Test func sharedReleaseOfTwoFollowedArtistsIsOneRow() throws {
        let store = try store()
        let a = try store.follow(browseID: "UC1", name: "A", at: t0)
        let b = try store.follow(browseID: "UC2", name: "B", at: t0)
        try store.recordCheck(artistID: a.id, releases: [release("FEAT", isNew: true)], at: t0)
        try store.recordCheck(artistID: b.id, releases: [release("FEAT", isNew: true)], at: t0)
        #expect(try store.shelfReleases(now: t0).map(\.browseID) == ["FEAT"])
    }
}
