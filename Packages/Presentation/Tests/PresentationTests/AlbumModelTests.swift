import Foundation
import Synchronization
import Testing
import Core
import Sourcing
@testable import Presentation

/// Источник альбомов: заданные ответы и журнал вызовов («find:<артист>|<название>», «album:<browseID>»).
/// Ответы страницы идут по очереди, последний повторяется.
final class FakeAlbumSource: AlbumSource {
    let found: AlbumRef?
    private let albums: Mutex<[Result<AlbumDetails, Error>]>
    private let log = Mutex<[String]>([])

    init(found: AlbumRef? = nil, album: Result<AlbumDetails, Error>, then later: [Result<AlbumDetails, Error>] = []) {
        self.found = found
        self.albums = Mutex([album] + later)
    }

    var calls: [String] { log.withLock { $0 } }

    func findAlbum(artist: String?, title: String) async throws -> AlbumRef? {
        log.withLock { $0.append("find:\(artist ?? "—")|\(title)") }
        return found
    }

    func album(browseID: String) async throws -> AlbumDetails {
        log.withLock { $0.append("album:\(browseID)") }
        return try albums.withLock { $0.count > 1 ? $0.removeFirst() : $0[0] }.get()
    }
}

@MainActor
struct AlbumModelTests {
    static let ref = AlbumRef(browseID: "MPREb_yXhSI4FCUo6", title: "OK Computer", artist: "Radiohead", year: 1997,
                              kind: .album, thumbnailURL: nil)

    static func candidate(_ id: String, _ title: String) -> Candidate {
        Candidate(provider: .youtube, providerID: id, title: title, artist: "Radiohead", album: "OK Computer",
                  durationSeconds: 200, thumbnailURL: nil, albumBrowseID: ref.browseID)
    }

    static let airbag = candidate("jNY_wLukVW0", "Airbag")
    static let paranoid = candidate("fHiGbolFFGw", "Paranoid Android")
    static let letDown = candidate("ZVgHPSyEIqk", "Let Down")

    /// 1 — есть, 2 — есть, 3 — нет на YouTube, 4 — найден поиском.
    static let details = AlbumDetails(
        ref: ref, artist: "Radiohead", year: 1997, trackCount: 12, totalSeconds: 3_228, coverURL: nil,
        tracks: [
            AlbumTrack(number: 1, title: "Airbag", durationSeconds: 288, candidate: airbag, matchedBySearch: false),
            AlbumTrack(number: 2, title: "Paranoid Android", durationSeconds: 388, candidate: paranoid, matchedBySearch: false),
            AlbumTrack(number: 3, title: "Subterranean Homesick Alien", durationSeconds: 268, candidate: nil,
                       matchedBySearch: false),
            AlbumTrack(number: 4, title: "Let Down", durationSeconds: 300, candidate: letDown, matchedBySearch: true),
        ])

    @Test func refLoadsTheAlbumPage() async {
        let source = FakeAlbumSource(album: .success(Self.details))
        let model = AlbumModel(source: source, target: .ref(Self.ref))
        #expect(model.state == .loading)
        await model.load()
        #expect(model.state == .loaded(Self.details))
        #expect(source.calls == ["album:MPREb_yXhSI4FCUo6"])
    }

    /// Правило 3: известный browseID (из строки песни) — сразу страница, без поиска альбома.
    @Test func lookupWithBrowseIDSkipsTheSearch() async {
        let source = FakeAlbumSource(album: .success(Self.details))
        let model = AlbumModel(source: source,
                               target: .lookup(artist: "Radiohead", title: "OK Computer", browseID: "MPREb_yXhSI4FCUo6"))
        await model.load()
        #expect(model.state == .loaded(Self.details))
        #expect(source.calls == ["album:MPREb_yXhSI4FCUo6"])
    }

    /// Ссылка на альбом (browse/MPREb_…): только browseID — сразу страница.
    @Test func browseIDLoadsThePageDirectly() async {
        let source = FakeAlbumSource(album: .success(Self.details))
        let model = AlbumModel(source: source, target: .browseID("MPREb_yXhSI4FCUo6"))
        await model.load()
        #expect(model.state == .loaded(Self.details))
        #expect(source.calls == ["album:MPREb_yXhSI4FCUo6"])
    }

    @Test func lookupWithoutBrowseIDFindsTheAlbumFirst() async {
        let source = FakeAlbumSource(found: Self.ref, album: .success(Self.details))
        let model = AlbumModel(source: source, target: .lookup(artist: "Radiohead", title: "OK Computer", browseID: nil))
        await model.load()
        #expect(model.state == .loaded(Self.details))
        #expect(source.calls == ["find:Radiohead|OK Computer", "album:MPREb_yXhSI4FCUo6"])
    }

    @Test func albumNotOnYouTubeMusic() async {
        let source = FakeAlbumSource(found: nil, album: .success(Self.details))
        let model = AlbumModel(source: source, target: .lookup(artist: nil, title: "Неизвестный", browseID: nil))
        await model.load()
        #expect(model.state == .notFound)
        #expect(source.calls == ["find:—|Неизвестный"])
    }

    @Test func failuresAreHonestRussian() async {
        let cases: [(Error, String)] = [
            (URLError(.notConnectedToInternet), "Нет сети"),
            (URLError(.timedOut), "YouTube не отвечает — проверь сеть или VPN"),
            (SourceError.searchFailed("HTTP 500"), "Альбом не загрузился: HTTP 500"),
        ]
        for (error, message) in cases {
            let model = AlbumModel(source: FakeAlbumSource(album: .failure(error)), target: .ref(Self.ref))
            await model.load()
            #expect(model.state == .failed(message))
        }
    }

    /// Нет связи (сеть или YouTube не отвечает) — «Моё» покажет скачанные треки с «Нет связи»; иной сбой — нет.
    @Test func offlineIsKnownForNetworkFailuresOnly() async {
        let offline = AlbumModel(source: FakeAlbumSource(album: .failure(URLError(.notConnectedToInternet)),
                                                         then: [.success(Self.details)]),
                                 target: .ref(Self.ref))
        #expect(!offline.isOffline)
        await offline.load()
        #expect(offline.isOffline)
        await offline.load()
        #expect(!offline.isOffline)   // связь вернулась

        let timedOut = AlbumModel(source: FakeAlbumSource(album: .failure(URLError(.timedOut))), target: .ref(Self.ref))
        await timedOut.load()
        #expect(timedOut.isOffline)

        let broken = AlbumModel(source: FakeAlbumSource(album: .failure(SourceError.searchFailed("HTTP 500"))),
                                target: .ref(Self.ref))
        await broken.load()
        #expect(!broken.isOffline)
    }

    /// «Повторить» после сбоя: снова «загружаю», потом альбом.
    @Test func reloadAfterFailure() async {
        let source = FakeAlbumSource(album: .failure(URLError(.timedOut)), then: [.success(Self.details)])
        let model = AlbumModel(source: source, target: .ref(Self.ref))
        await model.load()
        #expect(model.state == .failed("YouTube не отвечает — проверь сеть или VPN"))
        await model.load()
        #expect(model.state == .loaded(Self.details))
        #expect(source.calls == ["album:MPREb_yXhSI4FCUo6", "album:MPREb_yXhSI4FCUo6"])
    }

    /// Отмена (ушли со страницы) — не ошибка.
    @Test func cancellationIsNotAnError() async {
        let model = AlbumModel(source: FakeAlbumSource(album: .failure(CancellationError())), target: .ref(Self.ref))
        await model.load()
        #expect(model.state == .loading)
    }

    @Test func missingKeepsTracklistOrderAndSkipsSavedAndAbsent() async {
        let model = AlbumModel(source: FakeAlbumSource(album: .success(Self.details)), target: .ref(Self.ref))
        #expect(model.missing(saved: []).isEmpty)   // ещё не загружен
        await model.load()
        #expect(model.missing(saved: []) == [Self.airbag, Self.paranoid, Self.letDown])
        #expect(model.missing(saved: [Self.airbag.id]) == [Self.paranoid, Self.letDown])
        #expect(model.missing(saved: [Self.airbag.id, Self.paranoid.id, Self.letDown.id]).isEmpty)
    }

    @Test func subtitle() async {
        let model = AlbumModel(source: FakeAlbumSource(album: .success(Self.details)), target: .ref(Self.ref))
        #expect(model.subtitle == "")
        await model.load()
        #expect(model.subtitle == "Альбом · 1997 · 12 треков · 53 мин")
    }

    @Test func subtitleWording() {
        func details(_ kind: AlbumKind, year: Int?, count: Int, seconds: Int?) -> AlbumDetails {
            AlbumDetails(ref: AlbumRef(browseID: "MPREb_x", title: "x", artist: nil, year: year, kind: kind, thumbnailURL: nil),
                         artist: "x", year: year, trackCount: count, totalSeconds: seconds, coverURL: nil, tracks: [])
        }
        #expect(Formatting.albumSubtitle(details(.single, year: 2021, count: 1, seconds: 239)) == "Сингл · 2021 · 1 трек · 3 мин")
        #expect(Formatting.albumSubtitle(details(.ep, year: nil, count: 4, seconds: nil)) == "EP · 4 трека")
        #expect(Formatting.albumSubtitle(details(.album, year: 2007, count: 21, seconds: 3_723)) == "Альбом · 2007 · 21 трек · 1 ч 2 мин")
        #expect(Formatting.albumSubtitle(details(.album, year: nil, count: 11, seconds: 3_600)) == "Альбом · 11 треков · 1 ч")
        #expect(Formatting.albumSubtitle(details(.single, year: nil, count: 1, seconds: 45)) == "Сингл · 1 трек · 1 мин")
        #expect(Formatting.trackCount(2) == "2 трека")
        #expect(Formatting.trackCount(5) == "5 треков")
        #expect(Formatting.trackCount(12) == "12 треков")
        #expect(Formatting.trackCount(22) == "22 трека")
        #expect(Formatting.trackCount(111) == "111 треков")
    }
}
