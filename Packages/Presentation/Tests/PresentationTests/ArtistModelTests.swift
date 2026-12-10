import Foundation
import Synchronization
import Testing
import Core
import Library
import Sourcing
@testable import Presentation

/// Исполнитель и его релизы: заданные ответы, журнал вызовов, задержки и сбои по browseID; пик одновременных album().
final class FakeArtistSource: ArtistSource, AlbumSource {
    let page: Result<ArtistPage, Error>
    let found: SuggestedArtist?
    let albums: [String: AlbumDetails]
    private let failing: Mutex<Set<String>>
    let delay: Double
    private let state = Mutex<(log: [String], now: Int, peak: Int)>(([], 0, 0))

    init(page: Result<ArtistPage, Error>, found: SuggestedArtist? = nil, albums: [String: AlbumDetails] = [:],
         failing: Set<String> = [], delay: Double = 0.02) {
        self.page = page
        self.found = found
        self.albums = albums
        self.failing = Mutex(failing)
        self.delay = delay
    }

    var calls: [String] { state.withLock { $0.log } }
    /// Сбойные релизы снова отвечают.
    func heal() { failing.withLock { $0 = [] } }
    var peak: Int { state.withLock { $0.peak } }

    func findArtist(name: String) async throws -> SuggestedArtist? {
        state.withLock { $0.log.append("find:\(name)") }
        return found
    }

    func artist(browseID: String) async throws -> ArtistPage {
        state.withLock { $0.log.append("artist:\(browseID)") }
        return try page.get()
    }

    func findAlbum(artist: String?, title: String) async throws -> AlbumRef? { nil }

    func album(browseID: String) async throws -> AlbumDetails {
        state.withLock {
            $0.log.append("album:\(browseID)")
            $0.now += 1
            $0.peak = max($0.peak, $0.now)
        }
        defer { state.withLock { $0.now -= 1 } }
        try await Task.sleep(for: .seconds(delay))
        if failing.withLock({ $0.contains(browseID) }) { throw SourceError.searchFailed("HTTP 500") }
        guard let details = albums[browseID] else { throw SourceError.searchFailed("нет \(browseID)") }
        return details
    }
}

@MainActor
struct ArtistModelTests {
    static func ref(_ id: String, _ kind: AlbumKind, _ year: Int, cover: Bool = true) -> AlbumRef {
        AlbumRef(browseID: id, title: "Релиз \(id)", artist: "Radiohead", year: year, kind: kind,
                 thumbnailURL: cover ? URL(string: "https://lh3.googleusercontent.com/\(id)=w544-h544") : nil)
    }

    static func details(_ ref: AlbumRef, _ titles: [String]) -> AlbumDetails {
        AlbumDetails(ref: ref, artist: "Radiohead", year: ref.year, trackCount: titles.count, totalSeconds: nil,
                     coverURL: nil, tracks: titles.enumerated().map { index, title in
                         AlbumTrack(number: index + 1, title: title, durationSeconds: 200,
                                    candidate: Candidate(provider: .youtube, providerID: "\(ref.browseID)-\(index + 1)",
                                                         title: title, artist: "Radiohead", album: ref.title,
                                                         durationSeconds: 200, thumbnailURL: nil,
                                                         albumBrowseID: ref.browseID),
                                    matchedBySearch: false)
                     })
    }

    static let albums = (1...6).map { ref("A\($0)", .album, 1990 + $0) }
    static let singles = (1...5).map { ref("S\($0)", .single, 2000 + $0) }
    static let page = ArtistPage(browseID: "UCr", name: "Radiohead", audience: "207 млн слушателей в месяц",
                                 photoURL: nil, topTracks: [song("top1"), song("top2")], albums: albums, singles: singles)
    static var allDetails: [String: AlbumDetails] {
        var result: [String: AlbumDetails] = [:]
        for ref in albums { result[ref.browseID] = details(ref, ["Песня \(ref.browseID)", "Общая"]) }
        for ref in singles { result[ref.browseID] = details(ref, ["Общая", "Сингл \(ref.browseID)"]) }
        return result
    }

    @Test func loadsTheChannelByBrowseID() async {
        let source = FakeArtistSource(page: .success(Self.page))
        let model = ArtistModel(artists: source, albums: source, target: .browseID("UCr", name: "Radiohead"))
        #expect(model.state == .loading)
        #expect(model.title == "Radiohead")      // имя известно до загрузки
        await model.load()
        #expect(model.state == .loaded(Self.page))
        #expect(source.calls == ["artist:UCr"])
    }

    /// Из меню трека библиотеки канал неизвестен: сначала поиск по имени.
    @Test func byNameFindsTheChannelFirst() async {
        let source = FakeArtistSource(page: .success(Self.page),
                                      found: SuggestedArtist(name: "Radiohead", browseID: "UCr", thumbnailURL: nil))
        let model = ArtistModel(artists: source, albums: source, target: .name("Radiohead"))
        await model.load()
        #expect(model.state == .loaded(Self.page))
        #expect(source.calls == ["find:Radiohead", "artist:UCr"])
    }

    @Test func notFoundAndFailuresAreHonest() async {
        let none = FakeArtistSource(page: .success(Self.page))
        let missing = ArtistModel(artists: none, albums: none, target: .name("Нет такого"))
        await missing.load()
        #expect(missing.state == .notFound)

        let offline = FakeArtistSource(page: .failure(URLError(.notConnectedToInternet)))
        let model = ArtistModel(artists: offline, albums: offline, target: .browseID("UCr", name: nil))
        await model.load()
        #expect(model.state == .failed("Нет сети"))

        let cancelled = FakeArtistSource(page: .failure(CancellationError()))
        let quiet = ArtistModel(artists: cancelled, albums: cancelled, target: .browseID("UCr", name: nil))
        await quiet.load()
        #expect(quiet.state == .loading)
    }

    /// «Все треки»: все альбомы и синглы через album(browseID:), не больше 4 одновременно, без дублей,
    /// честный счётчик релизов.
    @Test func allTracksLoadEveryReleaseFourAtATimeWithoutDuplicates() async {
        let source = FakeArtistSource(page: .success(Self.page), albums: Self.allDetails)
        let model = ArtistModel(artists: source, albums: source, target: .browseID("UCr", name: nil))
        await model.load()
        #expect(model.tracksState == .idle)
        #expect(model.releasesTotal == 11)
        await model.loadTracks()
        #expect(model.tracksState == .loaded)
        #expect(model.releasesLoaded == 11)
        #expect(source.peak <= ArtistModel.releaseWidth && source.peak > 1)
        // 6 «Песня A…», одна «Общая» (с первого альбома), 5 «Сингл S…».
        #expect(model.tracks.count == 12)
        #expect(model.tracks.filter { $0.track.title == "Общая" }.map(\.release.browseID) == ["A1"])
        #expect(model.candidates.count == 12)
        // Повтор — без новых запросов.
        let before = source.calls.count
        await model.loadTracks()
        #expect(source.calls.count == before)
    }

    @Test func failedReleasesAreCountedAndRetried() async {
        let source = FakeArtistSource(page: .success(Self.page), albums: Self.allDetails, failing: ["A2", "S3"])
        let model = ArtistModel(artists: source, albums: source, target: .browseID("UCr", name: nil))
        await model.load()
        await model.loadTracks()
        #expect(model.tracksState == .failed("Не загрузились 2 релиза из 11: HTTP 500"))
        #expect(model.releasesLoaded == 9)
        #expect(!model.tracks.isEmpty)   // загруженное видно
        // «Повторить» запрашивает только несобравшиеся релизы.
        source.heal()
        let before = source.calls.count
        await model.loadTracks()
        #expect(model.tracksState == .loaded)
        #expect(model.releasesLoaded == 11)
        #expect(Set(source.calls.dropFirst(before)) == ["album:A2", "album:S3"])
        #expect(model.tracks.count == 12)
    }

    /// Коллаж: обложки альбомов, потом синглов, до 12, без повторов и пустых.
    @Test func collageTakesAlbumCoversFirst() async {
        var page = Self.page
        page.albums.append(Self.ref("A7", .album, 2010, cover: false))
        page.singles += (6...9).map { Self.ref("S\($0)", .single, 2010 + $0) }
        let source = FakeArtistSource(page: .success(page))
        let model = ArtistModel(artists: source, albums: source, target: .browseID("UCr", name: nil))
        #expect(model.collage.isEmpty)
        await model.load()
        #expect(model.collage.count == 12)
        #expect(model.collage.prefix(6).map(\.absoluteString).allSatisfy { $0.contains("/A") })
    }

    /// «Слушать»: скачанные треки исполнителя — сначала в порядке «Всех треков», потом остальные его треки из библиотеки.
    /// Счётчиков у релизов здесь нет — «Все треки» идут от новых релизов к старым: сингл 2001 раньше альбома 1993.
    @Test func libraryTracksOfTheArtist() async {
        let source = FakeArtistSource(page: .success(Self.page), albums: Self.allDetails)
        let model = ArtistModel(artists: source, albums: source, target: .browseID("UCr", name: nil))
        await model.load()
        await model.loadTracks()
        let library = [
            libraryTrack("other", title: "Glory Box", video: "p1", artist: "Portishead", album: nil, albumID: nil),
            libraryTrack("late", title: "Creep", video: "zzz", artist: "Radiohead & Thom Yorke", album: nil, albumID: nil),
            libraryTrack("s1", title: "Сингл S1", video: "S1-2", album: nil, albumID: nil),
            libraryTrack("a3", title: "Песня A3", video: "A3-1", album: nil, albumID: nil),
        ]
        #expect(model.libraryTracks(in: library).map(\.id) == ["s1", "a3", "late"])
    }
}
