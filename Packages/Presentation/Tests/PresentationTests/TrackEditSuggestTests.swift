import Foundation
import Synchronization
import Testing
import Core
import Library
import Sourcing
@testable import Presentation

/// Подсказки правки трека: совпадение с транслитом и ё, ранжирование, склейка библиотеки и каталогов без двойников,
/// честные строки сбоя, ожидание ввода и отмена устаревшего запроса. Каталоги — подделки, в сеть тесты не ходят.
struct TrackEditSuggestTests {
    static func artist(_ name: String, browseID: String? = nil, tracks: Int = 1, cover: String? = nil) -> LibraryArtist {
        LibraryArtist(name: name, browseID: browseID, trackCount: tracks, coverSHA256: cover)
    }

    static func catalog(_ provider: Provider, _ id: String, _ name: String, picture: String? = nil) -> CatalogArtist {
        CatalogArtist(provider: provider, id: id, name: name, pictureURL: picture.flatMap(URL.init(string:)))
    }

    static let library = [
        artist("Kino", tracks: 12, cover: "c-kino"),
        artist("Кино в цвете", tracks: 1),
        artist("Виктор Цой", browseID: "UCtsoi", tracks: 3),
        artist("Scriptonite", tracks: 7),
        artist("Порнофильмы", tracks: 2),
        artist("Кинокефир", tracks: 4),
    ]

    // MARK: - Совпадение

    @Test func cyrillicFindsLatinAndBack() {
        let index = ArtistSuggest.Index(Self.library)
        #expect(index.ranked("кино").first?.name == "Kino")
        #expect(index.ranked("KINO").first?.name == "Kino")
        #expect(index.ranked("скриптонит").map(\.name) == ["Scriptonite"])
        #expect(index.ranked("viktor").map(\.name) == ["Виктор Цой"])
        #expect(index.ranked("цой").map(\.name) == ["Виктор Цой"])          // начало слова, не имени
        #expect(index.ranked("   ").isEmpty)
        #expect(index.ranked("zzzz").isEmpty)
    }

    /// Тот же — первым, начало имени — потом (больше треков — выше), слово внутри — ниже.
    @Test func rankingPutsTheSameNameFirst() {
        let index = ArtistSuggest.Index(Self.library)
        #expect(index.ranked("кино").map(\.name) == ["Kino", "Кинокефир", "Кино в цвете"])
        #expect(index.ranked("кин", limit: 2).map(\.name) == ["Kino", "Кинокефир"])
        let folded = FoldedName("Порнофильмы")
        #expect(folded.rank(for: FoldedName("порнофильмы")) == 0)
        #expect(folded.rank(for: FoldedName("порно")) == 1)
        #expect(folded.rank(for: FoldedName("фильмы")) == 3)
        #expect(FoldedName("Зелёный").sameName(as: FoldedName("зеленый")))
    }

    @Test func exactFreeTextIsTheLibraryArtist() {
        let index = ArtistSuggest.Index(Self.library)
        #expect(index.exact(" kino ")?.name == "Kino")
        #expect(index.exact("виктор цой")?.browseID == "UCtsoi")
        #expect(index.exact("Кино") == nil)               // другая азбука — не «ровно то же»: свой текст уважаем
    }

    // MARK: - Склейка

    /// Каталог знает «Кино» библиотеки: строка одна — библиотечная, с подписью и фото каталога.
    @Test func catalogArtistAlreadyInTheLibraryIsNotADuplicate() {
        let index = ArtistSuggest.Index(Self.library)
        let rows = ArtistSuggest.merge(query: "кино", library: index.ranked("кино"), catalog: [
            Self.catalog(.youtube, "UCkino", "КИНО", picture: "https://example.invalid/kino.jpg"),
            Self.catalog(.yandex, "2006", "Кино"),
            Self.catalog(.yandex, "41155", "Кино в цвете"),
            Self.catalog(.soundcloud, "77", "Кинолента"),
        ], index: index)
        #expect(rows.map(\.name) == ["Kino", "Кинокефир", "Кино в цвете", "Кинолента"])
        let kino = rows[0]
        #expect(kino.isLibrary && kino.browseID == "UCkino" && kino.providers == [.youtube, .yandex])
        #expect(kino.coverSHA256 == "c-kino" && kino.pictureURL?.absoluteString == "https://example.invalid/kino.jpg")
        #expect(kino.caption == "В библиотеке · 12 треков · YouTube Music · Яндекс Музыка")
        #expect(kino.credit == ArtistCredit(name: "Kino", browseID: "UCkino"))
        #expect(rows[2].providers == [.yandex] && rows[2].isLibrary)
        #expect(rows[3].caption == "SoundCloud" && !rows[3].isLibrary)
        #expect(Set(rows.map(\.id)).count == rows.count)
    }

    /// По каналу — тот же исполнитель, даже если имя записано иначе; канал, который спорит, — другой человек.
    @Test func channelDecidesSameness() {
        let library = [Self.artist("Viktor Tsoi", browseID: "UCtsoi"), Self.artist("Nirvana", browseID: "UCgrunge")]
        let index = ArtistSuggest.Index(library)
        let rows = ArtistSuggest.merge(query: "nirvana", library: index.ranked("nirvana"), catalog: [
            Self.catalog(.youtube, "UCtsoi", "Цой"),
            Self.catalog(.youtube, "UCother", "Nirvana"),
        ], index: index)
        #expect(rows.map(\.name) == ["Nirvana", "Viktor Tsoi", "Nirvana"])
        #expect(rows[1].isLibrary && rows[1].providers == [.youtube])
        #expect(!rows[2].isLibrary && rows[2].browseID == "UCother")
    }

    /// Тёзки из разных каталогов — одна строка; канал YouTube Music переходит к ней. Каталог — по качеству
    /// совпадения, при равенстве — в порядке источников.
    @Test func catalogNamesakesMergeAndRank() {
        let index = ArtistSuggest.Index([])
        let rows = ArtistSuggest.merge(query: "daft punk", library: [], catalog: [
            Self.catalog(.soundcloud, "1202", "daft punk fans"),
            Self.catalog(.yandex, "9", "Daft Punk", picture: "https://example.invalid/y.jpg"),
            Self.catalog(.youtube, "UCdaft", "Daft Punk"),
            Self.catalog(.youtube, "UCnoise", "Thomas Bangalter"),
        ], index: index)
        #expect(rows.map(\.name) == ["Daft Punk", "daft punk fans", "Thomas Bangalter"])
        #expect(rows[0].providers == [.yandex, .youtube] && rows[0].browseID == "UCdaft")
        #expect(rows[0].pictureURL?.absoluteString == "https://example.invalid/y.jpg")
    }

    @Test func notesAreHonestAndShort() {
        #expect(ArtistSuggest.note(ArtistCatalogResult(artists: [], asked: [.youtube], failed: [], offline: false)) == nil)
        #expect(ArtistSuggest.note(ArtistCatalogResult(artists: [], asked: [.youtube, .yandex], failed: [.youtube, .yandex],
                                                       offline: false))
                == "Каталог недоступен — показываю только библиотеку")
        #expect(ArtistSuggest.note(ArtistCatalogResult(artists: [], asked: [.youtube], failed: [.youtube], offline: true))
                == "Нет сети — показываю только библиотеку")
        #expect(ArtistSuggest.note(ArtistCatalogResult(artists: [], asked: [.youtube, .soundcloud], failed: [.youtube],
                                                       offline: false))
                == "Не ответил: YouTube Music")
        #expect(ArtistSuggest.note(.empty) == "Каталоги выключены в «Источниках» — показываю только библиотеку")
    }

    // MARK: - Альбомы

    @Test func albumsOfTheChosenArtistComeFirst() {
        func album(_ id: String, _ title: String, _ artist: String) -> LibraryAlbum {
            LibraryAlbum(id: id, title: title, artistName: artist, year: nil, browseID: nil, coverSHA256: nil,
                         coverTintHex: nil, trackCount: 1, totalDurationMs: 1, lastAddedAt: "")
        }
        let index = AlbumSuggest.Index([album("a1", "Группа крови", "Кино"), album("a2", "Кровь", "Другие"),
                                        album("a3", "Звезда по имени Солнце", "KINO"), album("a4", "Gruppa", "X")])
        #expect(index.ranked("", artists: ["Кино"]).map(\.id) == ["a1", "a3"])
        #expect(index.ranked("", artists: []).isEmpty)
        #expect(index.ranked("кров", artists: ["Кино"]).map(\.id) == ["a1", "a2"])
        #expect(index.ranked("gruppa", artists: ["Кино"]).map(\.id) == ["a1", "a4"])
    }
}

/// Модель подсказок: библиотека — сразу, каталоги — после паузы ввода; устаревшее не показывается.
@MainActor
struct ArtistSuggestionsModelTests {
    final class Calls: Sendable {
        private let queries = Mutex<[String]>([])
        func add(_ query: String) { queries.withLock { $0.append(query) } }
        var all: [String] { queries.withLock { $0 } }
    }

    static func model(calls: Calls = Calls(), debounce: Duration = .milliseconds(40),
                      answer: @escaping @Sendable (String) async -> ArtistCatalogResult) -> ArtistSuggestions {
        ArtistSuggestions(artists: TrackEditSuggestTests.library, debounce: debounce) { query in
            calls.add(query)
            return await answer(query)
        }
    }

    final class Gate: Sendable {
        private let slot = Mutex<CheckedContinuation<Void, Never>?>(nil)
        func wait() async { await withCheckedContinuation { continuation in slot.withLock { $0 = continuation } } }
        var isWaiting: Bool { slot.withLock { $0 != nil } }
        func open() { slot.withLock { $0?.resume(); $0 = nil } }
    }

    @Test func libraryFirstThenCatalog() async {
        let gate = Gate()
        let model = Self.model { _ in
            await gate.wait()
            return ArtistCatalogResult(artists: [TrackEditSuggestTests.catalog(.yandex, "41", "Кинолента")],
                                       asked: [.yandex], failed: [], offline: false)
        }
        model.type("кино")
        // Библиотека пришла, каталог ещё думает.
        while model.items.isEmpty { await Task.yield() }
        #expect(model.items.map(\.name) == ["Kino", "Кинокефир", "Кино в цвете"])
        #expect(model.isSearchingCatalog)
        while !gate.isWaiting { try? await Task.sleep(for: .milliseconds(5)) }
        gate.open()
        await model.work?.value
        #expect(model.items.map(\.name) == ["Kino", "Кинокефир", "Кино в цвете", "Кинолента"])
        #expect(!model.isSearchingCatalog && model.note == nil)
    }

    /// Быстрый ввод: каталог спрашивается один раз — по последнему тексту.
    @Test func typingFastAsksTheCatalogOnceForTheLastText() async {
        let calls = Calls()
        let model = Self.model(calls: calls, debounce: .milliseconds(80)) { _ in .empty }
        for text in ["к", "ки", "кин", "кино"] {
            model.type(text)
            try? await Task.sleep(for: .milliseconds(10))
        }
        await model.work?.value
        #expect(calls.all == ["кино"])
        #expect(model.items.first?.name == "Kino")
    }

    /// Каталог недоступен — библиотека на месте, под ней честная строка.
    @Test func catalogDownKeepsTheLibrary() async {
        let model = Self.model { _ in
            ArtistCatalogResult(artists: [], asked: [.youtube, .yandex], failed: [.youtube, .yandex], offline: false)
        }
        model.type("цой")
        await model.work?.value
        #expect(model.items.map(\.name) == ["Виктор Цой"])
        #expect(model.note == "Каталог недоступен — показываю только библиотеку")
    }

    /// Подсказки каталога прежнего запроса остаются, пока подходят под новый; пустой текст убирает всё.
    @Test func previousCatalogRowsStayWhileTheyStillFit() async {
        let model = Self.model { query in
            guard query == "кино" else {
                try? await Task.sleep(for: .seconds(30))
                return .empty
            }
            return ArtistCatalogResult(artists: [TrackEditSuggestTests.catalog(.yandex, "1", "Кинолента"),
                                                 TrackEditSuggestTests.catalog(.yandex, "2", "Кинопоиск")],
                                       asked: [.yandex], failed: [], offline: false)
        }
        model.type("кино")
        await model.work?.value
        #expect(model.items.map(\.name).suffix(2) == ["Кинолента", "Кинопоиск"])
        model.type("киноле")
        while model.items.contains(where: { $0.name == "Кинопоиск" }) { await Task.yield() }
        #expect(model.items.map(\.name) == ["Кинолента"])
        #expect(model.isSearchingCatalog)
        model.clear()
        #expect(model.items.isEmpty && model.note == nil && !model.isSearchingCatalog)
    }
}

/// M4: подсказки альбомов — ранжирование вне главного потока, побеждает последний запрос, связанный альбом не
/// подсказывается.
@MainActor
struct AlbumSuggestionsModelTests {
    static func album(_ id: String, _ title: String, _ artist: String) -> LibraryAlbum {
        LibraryAlbum(id: id, title: title, artistName: artist, year: nil, browseID: nil, coverSHA256: nil,
                     coverTintHex: nil, trackCount: 1, totalDurationMs: 1, lastAddedAt: "")
    }

    @Test func lastQueryWinsAndTheLinkedAlbumIsLeftOut() async {
        let model = AlbumSuggestions(albums: [Self.album("a1", "Группа крови", "Кино"), Self.album("a2", "Кровь", "Другие"),
                                              Self.album("a3", "Звезда по имени Солнце", "KINO")])
        model.update("кров", artists: ["Кино"], excluding: nil)
        model.update("", artists: ["Кино"], excluding: "a1")
        await model.work?.value
        #expect(model.items.map(\.id) == ["a3"])
        model.update("кров", artists: ["Кино"], excluding: nil)
        await model.work?.value
        #expect(model.items.map(\.id) == ["a1", "a2"])
        model.clear()
        #expect(model.items.isEmpty)
    }
}

/// Форма правки: что сохраняется из полей.
@MainActor
struct TrackEditModelTests {
    final class Saved: Sendable {
        let value = Mutex<(TrackIdentity, String?)?>(nil)
        let respelling = Mutex<[String]>([])
        let restored = Mutex(0)
    }

    static func state(artist: String? = "Кино feat. Цой", credits: [ArtistCredit] = [], album: String? = "Группа крови",
                      albumID: String? = "al-1", year: Int? = 1988, albumYear: Int? = nil) -> TrackEditState {
        TrackEditState(trackID: "t1", current: TrackIdentity(title: "Группа крови", artist: artist, artists: credits,
                                                             album: album, year: year),
                       albumID: albumID, albumYear: albumYear, source: nil)
    }

    static func model(_ state: TrackEditState = state(), library: [LibraryArtist] = TrackEditSuggestTests.library,
                      saved: Saved = Saved(), fail: Bool = false) -> TrackEditModel {
        TrackEditModel(state: state, artists: library, dependencies: .init(
            save: { request in
                if fail { throw LibraryError.trackNotFound("t1") }
                saved.value.withLock { $0 = (request.identity, request.albumID) }
                saved.respelling.withLock { $0 = request.respelling }
            },
            restore: { saved.restored.withLock { $0 += 1 } }))
    }

    @Test func untouchedFormHasNoChangesAndKeepsTheArtistLine() async {
        let saved = Saved()
        let model = Self.model(saved: saved)
        #expect(model.artists.map(\.text) == ["Кино", "Цой"])
        #expect(!model.hasChanges && !model.canSave)
        model.title = "Группа крови (ремастер)"
        #expect(model.canSave)
        #expect(await model.save())
        let (identity, album) = try! #require(saved.value.withLock { $0 })
        #expect(identity == TrackIdentity(title: "Группа крови (ремастер)", artist: "Кино feat. Цой", artists: [],
                                          album: "Группа крови", year: 1988))
        #expect(album == "al-1")                         // трек остаётся в своём альбоме
    }

    @Test func pickedSuggestionLinksTheArtistWithItsChannel() async {
        let saved = Saved()
        let model = Self.model(saved: saved)
        let pick = ArtistSuggestion(name: "КИНО", browseID: "UCkino", coverSHA256: nil, pictureURL: nil, kind: .catalog,
                                    providers: [.youtube], catalogID: "UCkino")
        model.pick(pick, at: 0)
        #expect(model.artists[0].caption == "YouTube Music")
        model.removeArtist(at: 1)
        #expect(await model.save())
        let identity = try! #require(saved.value.withLock { $0 }).0
        #expect(identity.artist == "КИНО" && identity.artists == [ArtistCredit(name: "КИНО", browseID: "UCkino")])
    }

    /// Свободный текст, ровно имя исполнителя библиотеки, — он (и его канал); правка текста снимает связь.
    /// (Только регистр или «ё» иначе — переименование, `caseOnlyFixRespellsTheLibraryArtist`.)
    @Test func freeTextResolvesToTheLibraryArtistAndEditingUnlinks() async {
        let saved = Saved()
        let model = Self.model(saved: saved)
        model.setArtistText(" Виктор Цой", at: 0)
        #expect(model.artists[0].linked == nil)
        model.setArtistText("Новый человек", at: 1)
        model.addArtist()
        model.setArtistText("  ", at: 2)
        #expect(await model.save())
        let identity = try! #require(saved.value.withLock { $0 }).0
        #expect(identity.artists == [ArtistCredit(name: "Виктор Цой", browseID: "UCtsoi"), ArtistCredit(name: "Новый человек")])
        #expect(identity.artist == "Виктор Цой, Новый человек")
        #expect(saved.respelling.withLock { $0 }.isEmpty)
    }

    @Test func libraryAlbumPickIsKeptUntilTheTitleChanges() async {
        let saved = Saved()
        let model = Self.model(saved: saved)
        let album = LibraryAlbum(id: "al-9", title: "Чёрный альбом", artistName: "Кино", year: 1990, browseID: nil,
                                 coverSHA256: nil, coverTintHex: nil, trackCount: 9, totalDurationMs: 1, lastAddedAt: "")
        model.pickAlbum(album)
        #expect(model.albumID == "al-9" && model.album == "Чёрный альбом" && model.canSave)
        model.album = "Чёрный альбом (переиздание)"
        #expect(model.albumID == nil)
        model.pickAlbum(album)
        #expect(await model.save())
        #expect(saved.value.withLock { $0 }?.1 == "al-9")
    }

    @Test func badYearAndEmptyTitleBlockSaving() async {
        let model = Self.model()
        model.year = "восемьдесят"
        #expect(model.yearProblem == "Год — число, например 1988" && !model.canSave)
        model.year = ""
        #expect(model.yearProblem == nil && model.canSave)
        model.title = "  "
        #expect(model.titleProblem == "Без названия нельзя" && !model.canSave)
        #expect(await model.save() == false)
    }

    @Test func noArtistStartsWithOneEmptyField() {
        let model = Self.model(Self.state(artist: nil))
        #expect(model.artists.map(\.text) == [""])
        #expect(!model.hasChanges)
        model.removeArtist(at: 0)
        #expect(model.artists.count == 1 && !model.hasChanges)
    }

    @Test func sourceLineSaysWhatTheSourceHad() {
        #expect(TrackEditModel.sourceLine(TrackIdentity(title: "Группа крови", artist: "Кино", album: "Группа крови",
                                                        year: 1988))
                == "«Группа крови» — Кино · альбом «Группа крови» · 1988")
        #expect(TrackEditModel.sourceLine(TrackIdentity(title: "Track 01", artist: nil, album: nil, year: nil))
                == "«Track 01»")
    }

    // MARK: - Волна исправлений 1

    /// I1: исполнитель сменился, альбом не тронут — трек остаётся в своём альбоме (albumID трека уходит в запрос);
    /// другое название снимает связь, то же — возвращает.
    @Test func untouchedAlbumKeepsTheTrackInItsAlbum() async {
        let saved = Saved()
        let model = Self.model(saved: saved)
        #expect(model.albumID == "al-1" && !model.hasChanges)
        model.addArtist()
        model.setArtistText("Аквариум", at: 2)
        #expect(await model.save())
        #expect(saved.value.withLock { $0 }?.1 == "al-1")
        model.album = "Группа крови (сингл)"
        #expect(model.albumID == nil)
        model.album = "Группа крови"
        #expect(model.albumID == "al-1")
    }

    /// M1: свой текст, отличный от исполнителя библиотеки только регистром или «ё», — новое написание и переименование;
    /// выбранная подсказка — её написание без переименования; другая диакритика — написание библиотеки.
    @Test func caseOnlyFixRespellsTheLibraryArtist() async throws {
        let library = [TrackEditSuggestTests.artist("KINO", tracks: 3), TrackEditSuggestTests.artist("Зеленый", tracks: 1),
                       TrackEditSuggestTests.artist("Beyoncé", browseID: "UCbey", tracks: 2)]
        let saved = Saved()
        let model = Self.model(Self.state(artist: "KINO"), library: library, saved: saved)
        model.setArtistText("Kino", at: 0)
        #expect(await model.save())
        var (identity, _) = try #require(saved.value.withLock { $0 })
        #expect(identity.artist == "Kino" && identity.artists == [ArtistCredit(name: "Kino")])
        #expect(saved.respelling.withLock { $0 } == ["Kino"])

        let other = Self.model(Self.state(artist: "Кино"), library: library, saved: saved)
        other.setArtistText("Зелёный", at: 0)
        other.addArtist()
        other.setArtistText("beyonce", at: 1)
        #expect(await other.save())
        identity = try #require(saved.value.withLock { $0 }).0
        #expect(identity.artists == [ArtistCredit(name: "Зелёный"), ArtistCredit(name: "Beyoncé", browseID: "UCbey")])
        #expect(saved.respelling.withLock { $0 } == ["Зелёный"])

        let picked = Self.model(Self.state(artist: "KINO"), library: library, saved: saved)
        picked.pick(ArtistSuggestion(name: "Kino", browseID: "UCkino", coverSHA256: nil, pictureURL: nil, kind: .catalog,
                                     providers: [.youtube], catalogID: "UCkino"), at: 0)
        #expect(await picked.save())
        #expect(saved.value.withLock { $0 }?.0.artists == [ArtistCredit(name: "Kino", browseID: "UCkino")])
        #expect(saved.respelling.withLock { $0 }.isEmpty)
    }

    /// M1, страховка: набрано целиком строчными — не переименование. Трек связан с исполнителем библиотеки в его
    /// написании (канал — как был у строки), правки нет; «ё», набранная нарочно, — переименование с регистром
    /// библиотеки.
    @Test func lowercaseTypingKeepsTheLibrarySpelling() async throws {
        let library = [TrackEditSuggestTests.artist("Виктор Цой", browseID: "UCtsoi", tracks: 3),
                       TrackEditSuggestTests.artist("Зеленый Огонь", tracks: 1)]
        let saved = Saved()
        let model = Self.model(Self.state(artist: "Виктор Цой"), library: library, saved: saved)
        model.setArtistText("виктор цой", at: 0)
        #expect(await model.save())
        let identity = try #require(saved.value.withLock { $0 }).0
        #expect(identity.artist == "Виктор Цой" && identity.artists == [ArtistCredit(name: "Виктор Цой")])
        #expect(saved.respelling.withLock { $0 }.isEmpty)
        #expect(identity.sameAs(model.initial.current))                 // ничего не изменилось — не правка

        let other = Self.model(Self.state(artist: "Кино"), library: library, saved: saved)
        other.setArtistText("виктор цой", at: 0)
        #expect(await other.save())
        #expect(saved.value.withLock { $0 }?.0.artists == [ArtistCredit(name: "Виктор Цой", browseID: "UCtsoi")])

        let yo = Self.model(Self.state(artist: "Кино"), library: library, saved: saved)
        yo.setArtistText("зелёный огонь", at: 0)
        #expect(await yo.save())
        #expect(saved.value.withLock { $0 }?.0.artist == "Зелёный Огонь")
        #expect(saved.respelling.withLock { $0 } == ["Зелёный Огонь"])
        #expect(TrackEditModel.spelling(typed: "kino", library: "KINO") == "KINO")
        #expect(TrackEditModel.spelling(typed: "Kino", library: "KINO") == "Kino")
        #expect(TrackEditModel.spelling(typed: "bbno$", library: "bbno$") == "bbno$")
    }

    /// N3: пока «Сохранить» переименует исполнителя во всей библиотеке, под строкой — подпись с числом его треков.
    @Test func pendingRenameIsShownUnderTheArtistRow() async {
        let library = [TrackEditSuggestTests.artist("Shaman", tracks: 30), TrackEditSuggestTests.artist("Кино", tracks: 1)]
        let model = Self.model(Self.state(artist: "Shaman"), library: library)
        await model.loadIndex()
        #expect(model.renameNote(at: 0) == nil)
        model.setArtistText("SHAMAN", at: 0)
        #expect(model.renameNote(at: 0) == "Переименует «Shaman» → «SHAMAN» во всей библиотеке · 30 треков")
        model.setArtistText("shaman", at: 0)                       // строчными — не переименование
        #expect(model.renameNote(at: 0) == nil)
        model.addArtist()
        model.setArtistText("КИНО", at: 1)
        #expect(model.renameNote(at: 1) == "Переименует «Кино» → «КИНО» во всей библиотеке · 1 трек")
        model.pick(ArtistSuggestion(name: "SHAMAN", browseID: "UCsh", coverSHA256: nil, pictureURL: nil, kind: .catalog,
                                    providers: [.youtube], catalogID: "UCsh"), at: 0)
        #expect(model.renameNote(at: 0) == nil)                    // выбранная подсказка не переименовывает
        #expect(model.renameNote(at: 7) == nil)
    }

    /// M2: пустой «Год» — год альбома: подсказкой в поле, не изменение; свой год стёрли — станет годом альбома.
    @Test func emptyYearIsTheAlbumYear() async throws {
        let same = Self.model(Self.state(year: 1988, albumYear: 1988))
        #expect(same.year == "" && same.yearPlaceholder == "1988 — год альбома" && !same.hasChanges)

        let saved = Saved()
        let own = Self.model(Self.state(year: 1990, albumYear: 1988), saved: saved)
        #expect(own.year == "1990")
        own.year = ""
        #expect(own.hasChanges)
        #expect(await own.save())
        #expect(saved.value.withLock { $0 }?.0.year == 1988)

        let moved = Self.model(Self.state(year: 1988, albumYear: 1988), saved: saved)
        moved.pickAlbum(LibraryAlbum(id: "al-9", title: "Чёрный альбом", artistName: "Кино", year: 1990, browseID: nil,
                                     coverSHA256: nil, coverTintHex: nil, trackCount: 9, totalDurationMs: 1,
                                     lastAddedAt: ""))
        #expect(moved.yearPlaceholder == "1990 — год альбома")
        moved.album = "Новый"
        #expect(moved.yearPlaceholder == "Год")
        #expect(await moved.save())
        #expect(saved.value.withLock { $0 }?.0.year == nil)
    }

    @Test func failureIsShownAndRestoreCalls() async {
        let saved = Saved()
        let failing = Self.model(saved: saved, fail: true)
        failing.title = "Другое"
        #expect(await failing.save() == false)
        #expect(failing.failure == "Не сохранилось: этого трека уже нет в библиотеке")
        let model = Self.model(saved: saved)
        #expect(await model.restoreSource())
        #expect(saved.restored.withLock { $0 } == 1)
    }
}
