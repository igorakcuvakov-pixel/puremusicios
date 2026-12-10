import Foundation
import Testing
import Core
@testable import Sourcing

/// «Скачать из другого источника…»: пометки цензуры, порядок строк, разница длительностей, поиск по всем источникам.
/// Сеть подделана: в YouTube, Яндекс и прочие тесты не ходят.
struct AltSourceTests {
    /// Трек библиотеки: «Song» исполнителя «Artist», 3:30, пришёл из Яндекса.
    static let target = AltTarget(title: "Song", artist: "Artist", durationSeconds: 210, currentKey: "yandex:100")

    static func offer(_ provider: Provider, _ id: String, _ title: String, artist: String? = "Artist",
                      seconds: Int? = 210, mark: ContentMark? = nil,
                      quality: SourceQuality? = .youtubeExpected) -> SourceOffer {
        var candidate = Candidate.make(provider, id, title, artist, seconds: seconds)
        candidate.contentMark = mark
        return SourceOffer(candidate: candidate, saveQuality: quality, streamQuality: quality)
    }

    // MARK: - Пометки цензуры

    @Test(arguments: [
        ("Song (Clean)", CensorBadge.censored), ("Song [Clean Version]", .censored), ("Song (Radio Edit)", .censored),
        ("Song (Edited)", .censored), ("Song (Censored)", .censored), ("Песня (цензурная версия)", .censored),
        ("Song [Explicit]", .uncensored), ("Song (Dirty)", .uncensored), ("Song (Uncensored)", .uncensored),
        ("Песня (без цензуры)", .uncensored),
    ])
    func titleMarksGiveBadge(title: String, badge: CensorBadge) {
        #expect(CensorMarks.badge(title: title, mark: nil) == badge)
    }

    /// Слова вне скобок — часть названия: песня может называться «Clean» или «Dirty Laundry».
    @Test(arguments: ["Clean", "Dirty Laundry", "Explicit Content", "Song (Live)", "Song"])
    func wordsOutsideBracketsAreNotMarks(title: String) {
        #expect(CensorMarks.badge(title: title, mark: nil) == nil)
    }

    /// Флаг источника главнее названия.
    @Test func sourceFlagWinsOverTitle() {
        #expect(CensorMarks.badge(title: "Song (Clean)", mark: .explicit) == .uncensored)
        #expect(CensorMarks.badge(title: "Song", mark: .clean) == .censored)
        #expect(CensorBadge.uncensored.label == "без цензуры")
        #expect(CensorBadge.censored.label == "цензура?")
    }

    @Test func strippedDropsOnlyCensorBrackets() {
        #expect(CensorMarks.stripped("Song (Clean)") == "Song")
        #expect(CensorMarks.stripped("Song (Live) [Explicit]") == "Song (Live)")
        #expect(CensorMarks.stripped("Song (Radio Edit) (feat. X)") == "Song (feat. X)")
    }

    // MARK: - Цель

    @Test func targetQueryDropsCensorMarks() {
        let target = AltTarget(title: "Song (Clean)", artist: "Artist", durationSeconds: 200, currentKey: "youtube:a")
        #expect(target.query == "Artist Song")
        #expect(target.prefersUncensored)                      // текущая — «цензура?»
        #expect(Self.target.prefersUncensored)                 // из Яндекса
        #expect(!AltTarget(title: "Song", artist: "A", durationSeconds: 1, currentKey: "youtube:a").prefersUncensored)
        #expect(AltTarget(title: "Song", artist: nil, durationSeconds: nil, currentKey: nil).query == "Song")
    }

    // MARK: - Порядок

    /// Текущая из Яндекса: без цензуры — первой, обычная — следом, «цензура?» — ниже обычной; чужая песня и концерт —
    /// в конце.
    @Test func uncensoredFirstWhenCurrentIsFromYandex() {
        let offers = [
            Self.offer(.youtube, "clean", "Song (Clean)"),
            Self.offer(.soundcloud, "other", "Another Song", seconds: 180),
            Self.offer(.youtube, "live", "Song (Live)"),
            Self.offer(.yandex, "200", "Song"),
            Self.offer(.youtube, "explicit", "Song", mark: .explicit),
        ]
        let ranked = AltRanking.rank(offers, target: Self.target)
        #expect(ranked.map(\.candidate.providerID) == ["explicit", "200", "clean", "live", "other"])
        #expect(ranked.map(\.badge) == [.uncensored, nil, .censored, nil, nil])
    }

    /// Текущая без пометок и не из Яндекса: «цензура?» не штрафуется — совпадение решает (длительность ближе).
    @Test func cleanIsNotPenalisedWhenCurrentIsPlain() {
        let target = AltTarget(title: "Song", artist: "Artist", durationSeconds: 210, currentKey: "youtube:cur")
        let offers = [
            Self.offer(.youtube, "far", "Song", seconds: 225),
            Self.offer(.youtube, "clean", "Song (Clean)", seconds: 210),
        ]
        #expect(AltRanking.rank(offers, target: target).map(\.candidate.providerID) == ["clean", "far"])
    }

    @Test func closerDurationAndMatchingArtistRankHigher() {
        let offers = [
            Self.offer(.youtube, "cover", "Song", artist: "Somebody Else"),
            Self.offer(.youtube, "late", "Song", seconds: 240),
            Self.offer(.youtube, "exact", "Song", seconds: 211),
        ]
        #expect(AltRanking.rank(offers, target: Self.target).map(\.candidate.providerID) == ["exact", "late", "cover"])
    }

    /// Счёт равен — лучше качество файла (FLAC Archive выше Opus YouTube), дальше — `tieBreakRank`.
    @Test func equalScoreFallsBackToQuality() {
        let offers = [
            Self.offer(.youtube, "yt", "Song"),
            Self.offer(.archive, "item/01.flac", "Song", quality: SourceQuality(codec: .flac, kbps: 900, lossless: true)),
        ]
        #expect(AltRanking.rank(offers, target: Self.target).map(\.candidate.provider) == [.archive, .youtube])
    }

    @Test func durationDeltaIsCandidateMinusCurrent() {
        let target = Self.target
        #expect(AltRanking.row(Self.offer(.youtube, "a", "Song", seconds: 213), target: target).durationDelta == 3)
        #expect(AltRanking.row(Self.offer(.youtube, "b", "Song", seconds: 198), target: target).durationDelta == -12)
        #expect(AltRanking.row(Self.offer(.youtube, "c", "Song", seconds: nil), target: target).durationDelta == nil)
        let unknown = AltTarget(title: "Song", artist: nil, durationSeconds: nil, currentKey: nil)
        #expect(AltRanking.row(Self.offer(.youtube, "d", "Song"), target: unknown).durationDelta == nil)
    }

    @Test func duplicatesAndCurrentAreMarked() {
        let offers = [Self.offer(.yandex, "100", "Song"), Self.offer(.youtube, "a", "Song"), Self.offer(.youtube, "a", "Song")]
        let ranked = AltRanking.rank(offers, target: Self.target)
        #expect(ranked.count == 2)
        #expect(ranked.first { $0.candidate.providerID == "100" }?.isCurrent == true)
        #expect(ranked.first { $0.candidate.providerID == "a" }?.isCurrent == false)
    }

    @Test func streamOnlyOfferCannotBeSaved() {
        let row = AltRanking.row(Self.offer(.jamendo, "j", "Song", quality: nil), target: Self.target)
        #expect(!row.canSave)
    }

    // MARK: - Поиск

    func search(_ sources: [any OfferSource], prefs: SourcePreferences = SourcePreferences(yandex: .ready),
                deadline: Double = 2) -> AltSourceSearch {
        AltSourceSearch(sources: sources, preferences: SourcePreferencesBox(prefs), deadline: deadline)
    }

    /// Все включённые источники — тем же запросом; выключенный и без ключа — в `skipped`; Bandcamp (только ссылки) —
    /// не спрашивается; текущий источник — отдельно.
    @Test func asksEveryActiveSourceAndSplitsCurrent() async throws {
        let youtube = FakeOfferSource(provider: .youtube, offers: [Self.offer(.youtube, "a", "Song", mark: .explicit)])
        let yandex = FakeOfferSource(provider: .yandex, offers: [Self.offer(.yandex, "100", "Song (Clean)"),
                                                                 Self.offer(.yandex, "200", "Song")])
        let archive = FakeOfferSource(provider: .archive, offers: [])
        let jamendo = FakeOfferSource(provider: .jamendo, offers: [Self.offer(.jamendo, "j", "Song")])
        let soundcloud = FakeOfferSource(provider: .soundcloud, offers: [Self.offer(.soundcloud, "s", "Song")])
        let bandcamp = FakeClaimingSource(offers: [])
        let prefs = SourcePreferences(disabled: [.soundcloud], yandex: .ready)
        let results = try await search([youtube, yandex, soundcloud, archive, jamendo, bandcamp], prefs: prefs)
            .search("Artist Song", target: Self.target)

        #expect(youtube.queries.all == ["Artist Song"])
        #expect(yandex.queries.all == ["Artist Song"])
        #expect(archive.queries.all == ["Artist Song"])
        #expect(jamendo.queries.all.isEmpty && soundcloud.queries.all.isEmpty && bandcamp.queries.all.isEmpty)
        #expect(results.skipped == [.soundcloud, .jamendo])
        #expect(results.current?.candidate.id == "yandex:100")
        #expect(results.current?.badge == .censored)
        #expect(results.rows.map(\.id) == ["youtube:a", "yandex:200"])
        #expect(results.failures.isEmpty)
    }

    /// Упал или не успел один — строки остальных и причина с именем источника.
    @Test func failedAndSlowSourcesAreReportedNotFatal() async throws {
        let youtube = FakeOfferSource(provider: .youtube, offers: [Self.offer(.youtube, "a", "Song")])
        let archive = FakeOfferSource(provider: .archive, error: URLError(.cannotConnectToHost))
        let soundcloud = FakeOfferSource(provider: .soundcloud, offers: [Self.offer(.soundcloud, "s", "Song")], delay: 5)
        let started = ContinuousClock.now
        let results = try await search([youtube, archive, soundcloud], deadline: 0.3).search("q", target: Self.target)
        #expect(ContinuousClock.now - started < .seconds(3))
        #expect(results.rows.map(\.id) == ["youtube:a"])
        #expect(results.failures.map(\.provider) == [.archive, .soundcloud])
        #expect(results.failures.first?.error as? SourceAccessError == .unreachable(.archive))
    }

    @Test func nothingActiveIsAllDisabled() async {
        let youtube = FakeOfferSource(provider: .youtube)
        await #expect(throws: SourceAccessError.allDisabled) {
            try await self.search([youtube], prefs: SourcePreferences(disabled: [.youtube])).search("q", target: Self.target)
        }
    }

    @Test func emptyQueryAsksNobody() async throws {
        let youtube = FakeOfferSource(provider: .youtube)
        let results = try await search([youtube]).search("  ", target: Self.target)
        #expect(results.rows.isEmpty)
        #expect(youtube.queries.all.isEmpty)
    }

    /// Отрывок — поток у самого источника строки.
    @Test func previewUsesTheRowsOwnSource() async throws {
        let stream = PlayableStream(url: URL(string: "https://example.invalid/a.mp3")!, durationSeconds: 210)
        let youtube = FakeOfferSource(provider: .youtube)
        let archive = FakeOfferSource(provider: .archive, stream: stream)
        let search = search([youtube, archive])
        let got = try await search.previewStream(Candidate.make(.archive, "item/01.mp3", "Song", "Artist"))
        #expect(got == stream)
        #expect(archive.streams.all == ["item/01.mp3"])
        #expect(youtube.streams.all.isEmpty)
        await #expect(throws: SourceAccessError.notStreamable(.jamendo)) {
            try await search.previewStream(Candidate.make(.jamendo, "j", "Song", "Artist"))
        }
    }

    @Test func previewStartsInTheMiddle() {
        #expect(PreviewWindow.start(duration: 200) == 92.5)
        #expect(PreviewWindow.start(duration: 10) == 0)
        #expect(PreviewWindow.start(duration: nil) == 0)
        #expect(PreviewWindow.start(duration: .nan) == 0)
    }

    // MARK: - Флаги источников

    /// YouTube Music: значок «E» строки песни.
    @Test func youtubeExplicitBadgeIsParsed() throws {
        var item = try #require(InnerTubeSearch.listItems(in: Fixture.json("songs-radiohead-let-down")).first)
        #expect(InnerTubeSearch.candidate(from: item)?.contentMark == nil)
        item["badges"] = [["musicInlineBadgeRenderer": ["icon": ["iconType": "MUSIC_EXPLICIT_BADGE"]]]]
        #expect(InnerTubeSearch.candidate(from: item)?.contentMark == .explicit)
    }

    /// Яндекс: `contentWarning` карточки в поиске.
    @Test func yandexContentWarningIsParsed() async throws {
        func track(_ id: String, _ warning: String?) -> [String: Any] {
            var item: [String: Any] = ["id": id, "title": "Song", "artists": [["name": "Artist"]], "durationMs": 210_000,
                                       "albums": [["id": 1, "title": "Album"]]]
            if let warning { item["contentWarning"] = warning }
            return item
        }
        let body: [String: Any] = ["result": ["tracks": ["results": [track("1", "explicit"), track("2", nil),
                                                                    track("3", "clean")]]]]
        let data = try JSONSerialization.data(withJSONObject: body)
        let server = YandexAudioServer { url in url.path() == "/search" ? (data, 200) : nil }
        let offers = try await YandexSource(token: { nil }, transport: server.transport).searchOffers("Artist Song")
        #expect(offers.map(\.candidate.contentMark) == [.explicit, nil, .clean])
    }

    /// SoundCloud: `publisher_metadata.explicit` у загрузок лейблов.
    @Test func soundcloudPublisherExplicitIsParsed() throws {
        let explicit = try #require(SoundCloudTrack.parse(["id": 1, "title": "Song", "duration": 210_000,
                                                           "publisher_metadata": ["artist": "Artist", "explicit": true]]))
        #expect(Candidate(soundcloud: explicit).contentMark == .explicit)
        let plain = try #require(SoundCloudTrack.parse(["id": 2, "title": "Song", "duration": 210_000,
                                                        "publisher_metadata": ["explicit": false]]))
        #expect(Candidate(soundcloud: plain).contentMark == nil)
    }

    // MARK: - Псевдонимы

    /// Трек сменил источник: прежний ключ и строки, что вели к нему, ведут к новому; новый — сам ключ трека.
    @Test func aliasesFollowTheNewSource() {
        let dir = FileManager.default.temporaryDirectory.appending(path: "aliases-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let aliases = SourceAliases(file: dir.appending(path: "source-aliases.json"))
        aliases.set("youtube:row", to: "yandex:100")
        aliases.set("youtube:new", to: "archive:old-alias")
        aliases.retarget(from: "yandex:100", to: "youtube:new")
        #expect(aliases.target(of: "youtube:row") == "youtube:new")
        #expect(aliases.target(of: "yandex:100") == "youtube:new")
        #expect(aliases.target(of: "youtube:new") == nil)
        aliases.retarget(from: "youtube:new", to: "youtube:new")
        #expect(aliases.target(of: "youtube:new") == nil)
    }
}
