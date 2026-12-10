import Foundation
import Testing
import Core
import Library
@testable import Presentation

/// Поиск в «Мне нравится»: регистр и диакритика, ё = е, транслит в обе стороны, слова в любом порядке и полях,
/// исполнители из «feat.», честное «ничего», ожидание ввода и порядок сортировки экрана.
struct ListSearchTests {
    static func saved(_ id: String, _ title: String, _ artist: String?, album: String? = nil, credits: [String] = [],
                      liked: String, ms: Int = 200_000) -> ListedTrack {
        var track = libraryTrack(id, title: title, video: id, artist: artist, album: album, albumID: nil)
        track.artists = credits.map { ArtistCredit(name: $0) }
        track.durationMs = ms
        return ListedTrack(id: id, content: .saved(track), likedAt: liked)
    }

    static func pending(_ id: String, _ title: String, _ artist: String?, liked: String) -> ListedTrack {
        ListedTrack(id: id, content: .pending(PendingTrack(provider: .youtube, providerID: id, title: title,
                                                           artistName: artist, albumTitle: nil, durationMs: 180_000,
                                                           thumbnailURL: nil)), likedAt: liked)
    }

    static let items: [ListedTrack] = [
        saved("lsp-ru", "Плевок в вечность", "ЛСП", liked: "2026-12-08T10:00:00.000Z", ms: 210_000),
        saved("lsp-en", "Baby (Remix)", "LSP", liked: "2026-12-07T10:00:00.000Z", ms: 190_000),
        saved("neon", "New N3on", "Playboi Carti", album: "Whole Lotta Red", liked: "2026-12-06T10:00:00.000Z",
              ms: 120_000),
        saved("party", "Вечеринка", "Скриптонит", liked: "2026-12-05T10:00:00.000Z", ms: 230_000),
        saved("moscow", "Москва слезам не верит", "Скриптонит, qurt, Индаблэк",
              credits: ["Скриптонит", "qurt", "Индаблэк"], liked: "2026-12-04T10:00:00.000Z", ms: 250_000),
        saved("roll", "Roll in Peace (feat. XXXTentacion)", "Kodak Black", liked: "2026-12-03T10:00:00.000Z"),
        saved("halo", "Halo", "Beyoncé", album: "I Am... Sasha Fierce", liked: "2026-12-02T10:00:00.000Z"),
        saved("green", "Зелёный свет", "Сойка", liked: "2026-12-01T10:00:00.000Z", ms: 41_000),
        saved("jigan", "Нас не догонят", "Джиган", liked: "2026-11-30T10:00:00.000Z"),
        saved("khalib", "Медина", "Jah Khalib", liked: "2026-11-29T10:00:00.000Z"),
        pending("numbers", "Номера", "ЛСП", liked: "2026-11-28T10:00:00.000Z"),
    ]

    static let index = ListSearchIndex(items)

    static func found(_ query: String) -> Set<String>? {
        index.matches(query)
    }

    // MARK: - Свёртка

    @Test func plainFoldsCaseDiacriticsAndCyrillic() {
        #expect(SearchFold.plain("Плевок в вечность") == "plevok v vechnost")
        #expect(SearchFold.plain("  BEYONCÉ  —  Halo ") == "beyonce halo")
        #expect(SearchFold.plain("Ёжик, Мой") == "ezhik moi")  // ё = е, й = и
        #expect(SearchFold.plain("Щука Жук Цой Чай Шум Хор Юла Яма Сын Съел Тень")
                == "shchuka zhuk tsoi chai shum hor yula yama syn sel ten")
        #expect(SearchFold.plain("Don't Stop · М.Л.Д.") == "dont stop mld")
        #expect(SearchFold.plain("...") == "")
    }

    @Test func skeletonJoinsBothSpellings() {
        func skeleton(_ text: String) -> String { SearchFold.skeleton(SearchFold.plain(text)) }
        #expect(skeleton("ЛСП") == skeleton("LSP"))
        #expect(skeleton("Скриптонит") == "skriptonit")
        #expect(skeleton("Scriptonite") == "skriptonite")
        #expect(skeleton("Карти") == skeleton("Carti"))
        #expect(skeleton("Джиган") == skeleton("Jigan"))
        #expect(skeleton("Халиб") == skeleton("Khalib"))
        #expect(skeleton("Оксимирон") == skeleton("Oxxxymiron"))
        #expect(skeleton("Цой") == skeleton("Tsoy"))
        #expect(skeleton("Rock") == skeleton("Рок"))
        #expect(skeleton("Chicherina") == skeleton("Чичерина"))
        #expect(skeleton("2000") == "2000")  // цифры не схлопываются
        // Побуквенно, не фонетически: «плейбой» — не «Playboi».
        #expect(skeleton("Плейбой") == "pleiboi")
        #expect(skeleton("Playboi") == "plaiboi")
    }

    // MARK: - Поиск

    @Test func caseAndDiacritics() {
        #expect(Self.found("beyonce") == ["halo"])
        #expect(Self.found("BEYONCÉ") == ["halo"])
        #expect(Self.found("HALO") == ["halo"])
        #expect(Self.found("new n3on") == ["neon"])
        #expect(Self.found("ПЛЕВОК") == ["lsp-ru"])
    }

    @Test func yoIsYe() {
        #expect(Self.found("зеленый") == ["green"])
        #expect(Self.found("Зелёный") == ["green"])
        #expect(Self.found("ЗЕЛЁНЫЙ СВЕТ") == ["green"])
    }

    @Test func translitBothWays() {
        let lsp: Set<String> = ["lsp-ru", "lsp-en", "numbers"]
        #expect(Self.found("lsp") == lsp)
        #expect(Self.found("лсп") == lsp)
        #expect(Self.found("LSP") == lsp)
        #expect(Self.found("skriptonit") == ["party", "moscow"])
        #expect(Self.found("скриптонит") == ["party", "moscow"])
        #expect(Self.found("scriptonit") == ["party", "moscow"])
        #expect(Self.found("карти") == ["neon"])
        #expect(Self.found("Carti") == ["neon"])
        #expect(Self.found("jigan") == ["jigan"])
        #expect(Self.found("халиб") == ["khalib"])
        #expect(Self.found("plevok") == ["lsp-ru"])
        // Фонетическое сопоставление RU↔EN: «плейбой карти» находит «Playboi Carti».
        #expect(Self.found("плейбой карти") == ["neon"])
    }

    @Test func halfTypedWordStillMatches() {
        // «д» ещё до «дж», «k» ещё до «kh»: недонабранное слово не теряет строку.
        #expect(Self.found("д")?.contains("jigan") == true)
        #expect(Self.found("дж") == ["jigan"])  // скелет «j» — одна буква, не ищется; «dzh» — как есть
        #expect(Self.found("джа") == ["khalib"])  // «ja»: «Jah Khalib» — «Джа Халиб»
        #expect(Self.found("k")?.contains("khalib") == true)
        #expect(Self.found("kh")?.contains("khalib") == true)
        #expect(Self.found("khalib") == ["khalib"])
        #expect(Self.found("скр")?.contains("party") == true)
        #expect(Self.found("sc")?.contains("party") == true)  // «Sc…riptonite» на полпути: c — k
    }

    @Test func multiWordAnyOrderAnyField() {
        #expect(Self.found("карти new") == ["neon"])
        #expect(Self.found("new карти") == ["neon"])
        #expect(Self.found("carti lotta") == ["neon"])  // исполнитель + альбом
        #expect(Self.found("лсп вечность") == ["lsp-ru"])
        #expect(Self.found("  вечность   лсп  ") == ["lsp-ru"])
    }

    @Test func featuredArtists() {
        #expect(Self.found("qurt") == ["moscow"])
        #expect(Self.found("индаблэк") == ["moscow"])
        #expect(Self.found("indablek") == ["moscow"])
        #expect(Self.found("xxxtentacion") == ["roll"])  // «feat.» в названии
        #expect(Self.found("тентасион") == ["roll"])     // фонетически: c перед i → s
    }

    @Test func noMatchIsEmptyNotEverything() {
        #expect(Self.found("zzzz") == [])   // скелет «z» — одна буква: не «всё, где есть z»
        #expect(Self.found("qwerty") == [])
        #expect(Self.found("лсп zzzz") == [])
        #expect(Self.found("") == nil)
        #expect(Self.found("   ") == nil)
        #expect(Self.found(" … — ") == nil)
        #expect(!ListSearchIndex.isQuery(" … "))
        #expect(ListSearchIndex.isQuery("a"))
    }

    @Test func pendingRowsAreSearchedToo() {
        #expect(Self.found("номера") == ["numbers"])
        #expect(Self.found("nomera") == ["numbers"])
    }

    /// 2500 строк: один запрос — с запасом меньше кадра (16 мс) даже в отладочной сборке на Mac.
    @Test func twoAndAHalfThousandRowsUnderAFrame() {
        let names = ["Скриптонит", "LSP", "Playboi Carti", "Земфира", "Кино", "Radiohead", "Тринадцать карат",
                     "Масло чёрного тмина", "Don Toliver", "Nirvana"]
        let rows = (0..<2500).map { number in
            Self.saved("t\(number)", "Песня номер \(number) (feat. \(names[(number + 3) % names.count]))",
                       names[number % names.count], album: "Альбом \(number / 12)",
                       credits: [names[number % names.count], names[(number + 3) % names.count]],
                       liked: "2026-12-01T10:00:00.000Z")
        }
        let index = ListSearchIndex(rows)
        #expect(index.count == 2500)
        let queries = ["л", "лс", "лсп", "карти new", "скрипт", "zzz", "песня 24", "тмин", "kino", "nirvana альбом 3"]
        let clock = ContinuousClock()
        var hits = 0
        let elapsed = clock.measure {
            for _ in 0..<5 {
                for query in queries { hits += index.matches(query)?.count ?? 0 }
            }
        }
        let perQuery = elapsed / (5 * queries.count)
        print("ListSearchIndex: 2500 строк, \(perQuery) на запрос")
        #expect(hits > 0)
        #expect(perQuery < .milliseconds(16))
    }
}

/// Модель поиска: ожидание ввода, свежий запрос побеждает, порядок экрана не трогается.
@MainActor
struct ListSearchModelTests {
    let items = ListSearchTests.items

    @Test func waitsForTypingAndEmptyIsImmediate() async {
        let search = ListSearch(debounce: .seconds(30))
        search.index(items)
        search.type("lsp")
        #expect(search.found == nil)  // ещё ждёт конца ввода
        search.type("")
        #expect(search.found == nil)
        #expect(search.work == nil)   // ожидание снято, не висит 30 с
    }

    @Test func latestQueryWins() async {
        let search = ListSearch(debounce: .milliseconds(20))
        search.index(items)
        search.type("карти")
        let stale = search.work
        search.type("лсп")
        await stale?.value
        await search.work?.value
        #expect(search.found == ["lsp-ru", "lsp-en", "numbers"])

        search.type("")  // очистка — весь список сразу
        #expect(search.found == nil)
        #expect(search.narrow(items).map(\.id) == items.map(\.id))
    }

    @Test func changedRowsRerunTheQuery() async {
        let search = ListSearch(debounce: .milliseconds(20))
        search.index(items)
        search.type("lsp")
        await search.work?.value
        #expect(search.found == ["lsp-ru", "lsp-en", "numbers"])
        // Сняли ♥ с «Baby (Remix)» — найденное пересчитано без ожидания ввода.
        search.index(items.filter { $0.id != "lsp-en" })
        await search.work?.value
        #expect(search.found == ["lsp-ru", "numbers"])

        search.close()
        #expect(search.found == nil)
    }

    @Test func queryBeforeIndexWaitsForIt() async {
        let search = ListSearch(debounce: .milliseconds(5))
        search.type("скриптонит")
        #expect(search.work == nil)  // индекса нет — искать не в чем
        search.index(items)
        await search.work?.value
        #expect(search.found == ["party", "moscow"])
    }

    @Test func resultsAreRankedByRelevanceAndClearRestoresOrder() async throws {
        let rankedItems: [ListedTrack] = [
            ListSearchTests.saved("fuzzy", "Земфира — Искала", "Земфира", liked: "2026-12-08T10:00:00.000Z"),
            ListSearchTests.saved("sub", "Мой свет в окне", "Артист", liked: "2026-12-07T10:00:00.000Z"),
            ListSearchTests.saved("prefix", "Светлый день", "Артист", liked: "2026-12-06T10:00:00.000Z"),
            ListSearchTests.saved("exact", "Свет", "Артист", liked: "2026-12-05T10:00:00.000Z"),
        ]
        let search = ListSearch(debounce: .milliseconds(5))
        search.index(rankedItems)
        search.type("свет")
        await search.work?.value
        let shown = search.narrow(rankedItems)
        // Точное совпадение названия выше префикса, префикс выше вхождения в длинное название.
        #expect(shown.first?.id == "exact")
        #expect(Set(shown.map(\.id)) == ["exact", "prefix", "sub"])

        search.type("")
        #expect(search.foundOrder == nil)
        #expect(search.narrow(rankedItems).map(\.id) == rankedItems.map(\.id))
    }
}
