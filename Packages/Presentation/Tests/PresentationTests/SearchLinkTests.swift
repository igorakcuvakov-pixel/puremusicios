import Foundation
import Synchronization
import Testing
import Core
import Sourcing
@testable import Presentation

/// Источник ссылок: ответы задают замыкания; журнал вызовов «track:<id>», «album:<плейлист>».
final class FakeLinkSource: LinkSource {
    typealias TrackAnswer = @Sendable (String) async throws -> Candidate?
    typealias AlbumAnswer = @Sendable (String) async throws -> String?
    let trackAnswer: TrackAnswer
    let albumAnswer: AlbumAnswer
    private let log = Mutex<[String]>([])

    init(track: @escaping TrackAnswer = { _ in nil }, album: @escaping AlbumAnswer = { _ in nil }) {
        trackAnswer = track
        albumAnswer = album
    }

    var calls: [String] { log.withLock { $0 } }

    func track(videoID: String) async throws -> Candidate? {
        log.withLock { $0.append("track:\(videoID)") }
        return try await trackAnswer(videoID)
    }

    func albumBrowseID(playlistID: String) async throws -> String? {
        log.withLock { $0.append("album:\(playlistID)") }
        return try await albumAnswer(playlistID)
    }
}

/// Ссылка YouTube в поле поиска: вместо поиска по тексту — трек или альбом по ссылке.
@MainActor
struct SearchLinkTests {
    nonisolated static let airbag = Candidate(provider: .youtube, providerID: "jNY_wLukVW0", title: "Airbag", artist: "Radiohead",
                                  album: "OK Computer", durationSeconds: 288, thumbnailURL: nil,
                                  albumBrowseID: "MPREb_yXhSI4FCUo6")
    static let airbagLink = "https://youtu.be/jNY_wLukVW0"
    static let okComputerList = "OLAK5uy_nc6afxSnmK8OFML8dF9q_0D1MBMXsGnL4"

    func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition() {
            guard ContinuousClock.now < deadline else { Issue.record("не дождались"); return }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    func model(_ links: FakeLinkSource, source: RecordingSource = RecordingSource(found: [kino]),
               suggester: RecordingSuggester = RecordingSuggester()) -> SearchModel {
        SearchModel(source: source, suggester: suggester, links: links, debounce: .milliseconds(20),
                    topDebounce: .milliseconds(10))
    }

    /// Ссылка на видео: трек по ссылке, ни поиска по тексту, ни подсказок.
    @Test func videoLinkOpensTheTrackInsteadOfSearching() async throws {
        let source = RecordingSource(found: [kino])
        let suggester = RecordingSuggester()
        let links = FakeLinkSource(track: { _ in Self.airbag })
        let model = model(links, source: source, suggester: suggester)
        model.query = "  \(Self.airbagLink)\n"
        #expect(model.link == .opening)
        try await waitUntil { model.link != .opening }
        #expect(model.link == .track(Self.airbag))
        try await Task.sleep(for: .milliseconds(100))   // дольше обеих задержек
        #expect(links.calls == ["track:jNY_wLukVW0"])
        #expect(source.queries.isEmpty)
        #expect(suggester.prefixes.isEmpty)
        #expect(model.top == .empty && model.results.isEmpty && model.message == nil && !model.isSearching)
    }

    @Test func unavailableVideoIsAnHonestError() async throws {
        let model = model(FakeLinkSource(track: { _ in nil }))
        model.query = Self.airbagLink
        try await waitUntil { model.link != .opening }
        #expect(model.link == .failed("Видео по ссылке недоступно"))
    }

    @Test func networkFailureIsAnHonestError() async throws {
        let model = model(FakeLinkSource(track: { _ in throw URLError(.notConnectedToInternet) }))
        model.query = Self.airbagLink
        try await waitUntil { model.link != .opening }
        #expect(model.link == .failed("Нет сети"))
        let other = self.model(FakeLinkSource(track: { _ in throw SourceError.searchFailed("HTTP 500") }))
        other.query = Self.airbagLink
        try await waitUntil { other.link != .opening }
        #expect(other.link == .failed("Ссылка не открылась: HTTP 500"))
    }

    /// Альбом YouTube Music по ссылке: browseID уже в ссылке, в сеть не ходим.
    @Test func albumLinkOpensTheAlbumAtOnce() async throws {
        let links = FakeLinkSource()
        let model = model(links)
        model.query = "https://music.youtube.com/browse/MPREb_yXhSI4FCUo6"
        #expect(model.link == .album(browseID: "MPREb_yXhSI4FCUo6"))
        #expect(links.calls.isEmpty)
    }

    /// Ссылка на канал исполнителя открывает его страницу сразу, без сети в поиске.
    @Test func artistLinkOpensTheArtistAtOnce() async throws {
        let links = FakeLinkSource()
        let model = model(links)
        model.query = "https://music.youtube.com/channel/UCr_iyUANcn9OX_yy9piYoLw"
        #expect(model.link == .artist(browseID: "UCr_iyUANcn9OX_yy9piYoLw"))
        try await Task.sleep(for: .milliseconds(100))
        #expect(links.calls.isEmpty)
    }

    /// Альбомный плейлист: сначала его альбом, потом страница альбома.
    @Test func albumPlaylistLinkFindsItsAlbum() async throws {
        let links = FakeLinkSource(album: { _ in "MPREb_yXhSI4FCUo6" })
        let model = model(links)
        model.query = "https://music.youtube.com/playlist?list=\(Self.okComputerList)"
        #expect(model.link == .opening)
        try await waitUntil { model.link != .opening }
        #expect(model.link == .album(browseID: "MPREb_yXhSI4FCUo6"))
        #expect(links.calls == ["album:\(Self.okComputerList)"])
    }

    @Test func albumPlaylistWithoutAlbumIsAnHonestError() async throws {
        let model = model(FakeLinkSource(album: { _ in nil }))
        model.query = "https://music.youtube.com/playlist?list=\(Self.okComputerList)"
        try await waitUntil { model.link != .opening }
        #expect(model.link == .failed("Альбом по ссылке не найден на YouTube Music"))
    }

    /// Ссылки, которые не открываем: честное сообщение сразу, без сети и без поиска.
    @Test(arguments: [
        ("https://music.youtube.com/playlist?list=PLx0sYbCqOb8TBPRdmBHs5Iftvv9TPboYG", "Плейлисты по ссылке появятся позже"),
        ("https://youtu.be/jNY_wLukV", "В ссылке нет id видео или альбома — скопируй её целиком"),
        ("https://www.youtube.com/@radiohead",
         "Такие ссылки YouTube пока не открываются — нужна ссылка на видео, альбом или исполнителя"),
        ("https://open.spotify.com/track/6rqhFgbbKwnb9MLmUQDhG6", "Открываются только ссылки YouTube и YouTube Music"),
    ])
    func linksWeDoNotOpen(_ text: String, _ message: String) async throws {
        let source = RecordingSource(found: [kino])
        let links = FakeLinkSource()
        let model = model(links, source: source)
        model.query = text
        #expect(model.link == .failed(message))
        try await Task.sleep(for: .milliseconds(100))
        #expect(links.calls.isEmpty)
        #expect(source.queries.isEmpty)
    }

    /// Вставили ссылку поверх результатов: старые результаты, «Лучшие совпадения» и спиннер уходят.
    @Test func linkReplacesTextResults() async throws {
        let model = model(FakeLinkSource(track: { _ in Self.airbag }))
        model.query = "radiohe"
        try await waitUntil { !model.results.isEmpty && model.top != .empty }
        model.query = Self.airbagLink
        #expect(model.top == .empty)
        #expect(model.results.isEmpty)
        #expect(model.message == nil && !model.isSearching)
        try await waitUntil { model.link != .opening }
        #expect(model.link == .track(Self.airbag))
    }

    /// Ссылку стёрли и снова набрали тот же текст — поиск идёт заново, ссылки нет.
    @Test func backToTextSearchesAgain() async throws {
        let source = RecordingSource(found: [kino])
        let model = model(FakeLinkSource(track: { _ in Self.airbag }), source: source)
        model.query = "radiohead"
        try await waitUntil { !model.results.isEmpty }
        model.query = Self.airbagLink
        try await waitUntil { model.link == .track(Self.airbag) }
        model.query = "radiohead"
        #expect(model.link == nil)
        try await waitUntil { !model.results.isEmpty }
        #expect(source.queries == ["radiohead", "radiohead"])
    }

    /// Медленный ответ на прежнюю ссылку не перетирает новую.
    @Test func staleLinkAnswerIsDropped() async throws {
        let creep = Candidate(provider: .youtube, providerID: "XFkzRNyygfk", title: "Creep", artist: "Radiohead",
                              album: nil, durationSeconds: 237, thumbnailURL: nil)
        let links = FakeLinkSource(track: { id in
            if id == "jNY_wLukVW0" {
                try? await Task.sleep(for: .milliseconds(200))   // глухой к отмене источник
                return Self.airbag
            }
            return creep
        })
        let model = model(links)
        model.query = Self.airbagLink
        model.query = "https://youtu.be/XFkzRNyygfk"
        try await waitUntil { model.link == .track(creep) }
        try await Task.sleep(for: .milliseconds(300))
        #expect(model.link == .track(creep))
    }

    /// Стёрли ссылку до ответа — ответ уже не пишется.
    @Test func answerAfterTheLinkWasErasedIsDropped() async throws {
        let links = FakeLinkSource(track: { _ in
            try? await Task.sleep(for: .milliseconds(100))
            return Self.airbag
        })
        let model = model(links)
        model.query = Self.airbagLink
        model.query = ""
        try await Task.sleep(for: .milliseconds(250))
        #expect(model.link == nil)
    }

    /// Та же ссылка с пробелом в конце — не открывается второй раз.
    @Test func sameLinkIsNotReopened() async throws {
        let links = FakeLinkSource(track: { _ in Self.airbag })
        let model = model(links)
        model.query = Self.airbagLink
        try await waitUntil { model.link == .track(Self.airbag) }
        model.query = Self.airbagLink + " "
        #expect(model.link == .track(Self.airbag))
        try await Task.sleep(for: .milliseconds(50))
        #expect(links.calls == ["track:jNY_wLukVW0"])
    }

    /// Return на ссылке не ищет текст, а открывает ссылку заново (повтор после сбоя сети).
    @Test func submitRetriesTheLinkInsteadOfSearching() async throws {
        let attempts = Attempts()
        let source = RecordingSource(found: [kino])
        let links = FakeLinkSource(track: { _ in
            if attempts.next() == 1 { throw URLError(.notConnectedToInternet) }
            return Self.airbag
        })
        let model = model(links, source: source)
        model.query = Self.airbagLink
        try await waitUntil { model.link == .failed("Нет сети") }
        await model.submit()
        #expect(model.link == .track(Self.airbag))
        #expect(source.queries.isEmpty)
        #expect(links.calls.count == 2)
    }
}

/// Счётчик попыток для замыкания источника.
final class Attempts: Sendable {
    private let count = Mutex(0)
    func next() -> Int {
        count.withLock { value in
            value += 1
            return value
        }
    }
}
