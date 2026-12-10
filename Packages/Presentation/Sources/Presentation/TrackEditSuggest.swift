import Foundation
import Observation
import Core
import Library
import Sourcing

/// Имя в форме `SearchFold` (без регистра и диакритики, кириллица латиницей, скелет) — для подсказок правки трека.
struct FoldedName: Sendable, Equatable {
    let plain: String
    let skeleton: String

    init(_ text: String) {
        plain = SearchFold.plain(text)
        skeleton = SearchFold.skeleton(plain)
    }

    var isEmpty: Bool { plain.isEmpty }

    /// Тот же человек под другой записью: «Кино» = «KINO» = «kino» (буква в букву после свёртки и транслита).
    func sameName(as other: FoldedName) -> Bool {
        !plain.isEmpty && (plain == other.plain || skeleton == other.skeleton)
    }

    /// Насколько имя подходит под запрос; nil — не подходит, меньше — лучше: 0 — то же имя, 1 — начало имени,
    /// 2 — каждое слово запроса — начало слова имени, 3 — где-то внутри (как поиск «Мне нравится»).
    func rank(for query: FoldedName) -> Int? {
        let needles = ListSearchIndex.needles(query.plain)
        guard !needles.isEmpty else { return nil }
        let entry = ListSearchIndex.Entry(id: "", plain: Array(plain.utf8), skeleton: Array(skeleton.utf8))
        guard needles.allSatisfy({ ListSearchIndex.contains(entry, $0) }) else { return nil }
        if sameName(as: query) { return 0 }
        if plain.hasPrefix(query.plain) || (query.skeleton.count > 1 && skeleton.hasPrefix(query.skeleton)) { return 1 }
        let words = plain.split(separator: " ")
        let skeletonWords = skeleton.split(separator: " ")
        let starts = needles.allSatisfy { needle in
            let p = String(decoding: needle.plain, as: UTF8.self)
            let s = String(decoding: needle.skeleton, as: UTF8.self)
            return words.contains { $0.hasPrefix(p) } || (!s.isEmpty && skeletonWords.contains { $0.hasPrefix(s) })
        }
        return starts ? 2 : 3
    }
}

/// Подсказка поля «Исполнитель»: исполнитель библиотеки или каталога источника (YouTube Music, Яндекс, SoundCloud).
public struct ArtistSuggestion: Equatable, Identifiable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// Уже в библиотеке: сколько у него треков.
        case library(trackCount: Int)
        case catalog
    }

    public var name: String
    /// Канал YouTube Music: по нему страница исполнителя открывается сразу.
    public var browseID: String?
    /// Обложка последнего трека исполнителя в библиотеке.
    public var coverSHA256: String?
    /// Фото из каталога.
    public var pictureURL: URL?
    public var kind: Kind
    /// Каталоги, которые знают этого исполнителя (подпись строки).
    public var providers: [Provider]
    /// id каталога первого источника: различает тёзок.
    var catalogID: String?

    public init(name: String, browseID: String?, coverSHA256: String?, pictureURL: URL?, kind: Kind,
                providers: [Provider], catalogID: String? = nil) {
        self.name = name
        self.browseID = browseID
        self.coverSHA256 = coverSHA256
        self.pictureURL = pictureURL
        self.kind = kind
        self.providers = providers
        self.catalogID = catalogID
    }

    public var id: String {
        switch kind {
        case .library: "library:\(LibrarySearch.normalized(name))"
        case .catalog: "\(providers.first?.rawValue ?? "catalog"):\(catalogID ?? name)"
        }
    }

    /// Что ляжет в трек: имя и канал.
    public var credit: ArtistCredit { ArtistCredit(name: name, browseID: browseID) }

    public var isLibrary: Bool { if case .library = kind { true } else { false } }

    /// «В библиотеке · 12 треков · YouTube Music», «Яндекс Музыка · SoundCloud».
    public var caption: String {
        var parts: [String] = []
        if case .library(let count) = kind { parts.append("В библиотеке · " + Formatting.trackCount(count)) }
        parts += providers.map(\.displayName)
        return parts.joined(separator: " · ")
    }
}

/// Подсказки исполнителей: ранжирование библиотеки, склейка с каталогами без двойников. Чистые функции — для модели
/// и тестов.
public enum ArtistSuggest {
    /// Сколько показывать из библиотеки и из каталогов.
    public static let libraryLimit = 5
    public static let catalogLimit = 8

    /// Исполнители библиотеки в форме для поиска (строится вне главного потока).
    public struct Index: Sendable {
        struct Entry: Sendable {
            let artist: LibraryArtist
            let name: FoldedName
        }

        let entries: [Entry]
        let byBrowseID: [String: Int]
        /// `LibrarySearch.normalized` имени → первый исполнитель (для `exact`).
        let byNormalized: [String: Int]

        public init(_ artists: [LibraryArtist]) {
            entries = artists.map { Entry(artist: $0, name: FoldedName($0.name)) }
            var browse: [String: Int] = [:]
            var normalized: [String: Int] = [:]
            for (offset, entry) in entries.enumerated() {
                if let id = entry.artist.browseID, browse[id] == nil { browse[id] = offset }
                let key = LibrarySearch.normalized(entry.artist.name)
                if normalized[key] == nil { normalized[key] = offset }
            }
            byBrowseID = browse
            byNormalized = normalized
        }

        public var count: Int { entries.count }

        /// Подходящие под запрос: сначала то же имя, потом начало имени, начало слова, внутри; при равенстве — у кого
        /// больше треков, потом по алфавиту.
        public func ranked(_ query: String, limit: Int = ArtistSuggest.libraryLimit) -> [LibraryArtist] {
            let folded = FoldedName(query)
            guard !folded.isEmpty else { return [] }
            let hits = entries.compactMap { entry in entry.name.rank(for: folded).map { (entry.artist, $0) } }
            return hits.sorted { a, b in
                if a.1 != b.1 { return a.1 < b.1 }
                if a.0.trackCount != b.0.trackCount { return a.0.trackCount > b.0.trackCount }
                return a.0.name.localizedStandardCompare(b.0.name) == .orderedAscending
            }.prefix(limit).map(\.0)
        }

        /// Тот же исполнитель в библиотеке: по каналу; иначе по имени (`FoldedName.sameName`), если каналы не спорят.
        func match(_ artist: CatalogArtist) -> LibraryArtist? {
            if let browse = artist.browseID, let offset = byBrowseID[browse] { return entries[offset].artist }
            let name = FoldedName(artist.name)
            return entries.first { entry in
                guard entry.name.sameName(as: name) else { return false }
                if let mine = entry.artist.browseID, let theirs = artist.browseID, mine != theirs { return false }
                return true
            }?.artist
        }

        /// Свободный текст, который ровно имя исполнителя библиотеки (регистр, ё, диакритика не важны): он и есть.
        public func exact(_ name: String) -> LibraryArtist? {
            let key = LibrarySearch.normalized(name.trimmingCharacters(in: .whitespacesAndNewlines))
            guard !key.isEmpty, let offset = byNormalized[key] else { return nil }
            return entries[offset].artist
        }
    }

    /// Строка библиотеки.
    static func suggestion(_ artist: LibraryArtist) -> ArtistSuggestion {
        ArtistSuggestion(name: artist.name, browseID: artist.browseID, coverSHA256: artist.coverSHA256, pictureURL: nil,
                         kind: .library(trackCount: artist.trackCount), providers: [])
    }

    /// Библиотека сверху, потом каталоги. Исполнитель каталога, который уже есть в библиотеке (канал или то же имя), —
    /// не вторая строка: библиотечной достаются его фото, канал (если своего нет) и подпись источника. Тёзки из разных
    /// каталогов — одна строка с несколькими подписями; канал YouTube Music остаётся. Каталог — по качеству совпадения
    /// с запросом, при равенстве — в порядке источников и их ответа; не совпавшие с запросом — в конце.
    public static func merge(query: String, library: [LibraryArtist], catalog: [CatalogArtist],
                             index: Index) -> [ArtistSuggestion] {
        var rows = library.map(suggestion)
        var extra: [(row: ArtistSuggestion, rank: Int, order: Int)] = []
        let folded = FoldedName(query)
        for (order, artist) in catalog.enumerated() {
            if let mine = index.match(artist) {
                let key = LibrarySearch.normalized(mine.name)
                var at = rows.firstIndex { $0.isLibrary && LibrarySearch.normalized($0.name) == key }
                if at == nil {
                    rows.append(suggestion(mine))
                    at = rows.count - 1
                }
                enrich(&rows[at!], with: artist)
                continue
            }
            let name = FoldedName(artist.name)
            if let same = extra.firstIndex(where: { entry in
                guard FoldedName(entry.row.name).sameName(as: name) else { return false }
                if let mine = entry.row.browseID, let theirs = artist.browseID, mine != theirs { return false }
                return true
            }) {
                enrich(&extra[same].row, with: artist)
                continue
            }
            let row = ArtistSuggestion(name: artist.name, browseID: artist.browseID, coverSHA256: nil,
                                       pictureURL: artist.pictureURL, kind: .catalog, providers: [artist.provider],
                                       catalogID: artist.id)
            extra.append((row, name.rank(for: folded) ?? 4, order))
        }
        let sorted = extra.sorted { ($0.rank, $0.order) < ($1.rank, $1.order) }.prefix(catalogLimit).map(\.row)
        return rows + sorted
    }

    private static func enrich(_ row: inout ArtistSuggestion, with artist: CatalogArtist) {
        if !row.providers.contains(artist.provider) { row.providers.append(artist.provider) }
        row.browseID = row.browseID ?? artist.browseID
        row.pictureURL = row.pictureURL ?? artist.pictureURL
    }

    /// Честная строка под подсказками; nil — каталоги ответили.
    public static func note(_ result: ArtistCatalogResult) -> String? {
        if result.asked.isEmpty { return "Каталоги выключены в «Источниках» — показываю только библиотеку" }
        if result.allFailed {
            return result.offline ? "Нет сети — показываю только библиотеку" : "Каталог недоступен — показываю только библиотеку"
        }
        guard !result.failed.isEmpty else { return nil }
        let names = result.failed.map(\.displayName).joined(separator: ", ")
        return (result.failed.count == 1 ? "Не ответил: " : "Не ответили: ") + names
    }
}

/// Подсказки поля «Исполнитель», пока пользователь печатает: библиотека — сразу (вне главного потока), каталоги —
/// через `debounce` после последней буквы; устаревший запрос отменяется, его ответ не показывается. Подсказки
/// каталога от прежнего запроса остаются, пока подходят под новый (нет мигания при наборе). Без сети библиотека
/// работает как обычно, под подсказками — честная строка.
@MainActor
@Observable
public final class ArtistSuggestions {
    public private(set) var items: [ArtistSuggestion] = []
    /// «Каталог недоступен — показываю только библиотеку», «Не ответил: YouTube Music»; nil — всё хорошо.
    public private(set) var note: String?
    /// Каталоги спрашиваются.
    public private(set) var isSearchingCatalog = false

    @ObservationIgnored private(set) var query = ""
    @ObservationIgnored private var library: [LibraryArtist] = []
    @ObservationIgnored private var catalogArtists: [CatalogArtist] = []
    @ObservationIgnored private var index: Task<ArtistSuggest.Index, Never>
    @ObservationIgnored private(set) var work: Task<Void, Never>?
    @ObservationIgnored private let catalog: @Sendable (String) async -> ArtistCatalogResult
    @ObservationIgnored private let debounce: Duration

    /// artists — исполнители библиотеки (`AppModel.artists`); catalog — каталоги источников (`ArtistCatalog.search`).
    public init(artists: [LibraryArtist], debounce: Duration = .milliseconds(350),
                catalog: @escaping @Sendable (String) async -> ArtistCatalogResult) {
        self.catalog = catalog
        self.debounce = debounce
        index = Task.detached(priority: .userInitiated) { ArtistSuggest.Index(artists) }
    }

    /// Индекс библиотеки (для свободного текста, `TrackEditModel`).
    public func libraryIndex() async -> ArtistSuggest.Index { await index.value }

    /// Текст поля (каждая буква).
    public func type(_ text: String) {
        query = text
        work?.cancel()
        guard !FoldedName(text).isEmpty else {
            work = nil
            items = []
            note = nil
            isSearchingCatalog = false
            catalogArtists = []
            return
        }
        let index = self.index
        let debounce = self.debounce
        let catalog = self.catalog
        work = Task { [weak self] in
            let built = await index.value
            let found = await Task.detached(priority: .userInitiated) { built.ranked(text) }.value
            guard !Task.isCancelled, let self, self.query == text else { return }
            self.library = found
            // Подсказки прежнего запроса — пока подходят под новый.
            let folded = FoldedName(text)
            self.catalogArtists = self.catalogArtists.filter { FoldedName($0.name).rank(for: folded) != nil }
            self.items = ArtistSuggest.merge(query: text, library: found, catalog: self.catalogArtists, index: built)
            self.isSearchingCatalog = true
            try? await Task.sleep(for: debounce)
            guard !Task.isCancelled else { return }
            let result = await catalog(text)
            guard !Task.isCancelled, self.query == text else { return }
            self.isSearchingCatalog = false
            self.catalogArtists = result.artists
            self.note = ArtistSuggest.note(result)
            self.items = ArtistSuggest.merge(query: text, library: self.library, catalog: result.artists, index: built)
        }
    }

    /// Поле ушло из фокуса или выбрана подсказка: подсказки убраны, запрос в каталоги отменён.
    public func clear() {
        type("")
    }
}

/// Подсказки поля «Альбом»: альбомы библиотеки. Без текста — альбомы выбранного исполнителя; с текстом — подходящие
/// по названию, альбомы этого исполнителя первыми. Альбомов в библиотеке немного — считается сразу.
public enum AlbumSuggest {
    public static let limit = 5

    public struct Index: Sendable {
        struct Entry: Sendable {
            let album: LibraryAlbum
            let title: FoldedName
            let artist: FoldedName
        }

        let entries: [Entry]

        public init(_ albums: [LibraryAlbum]) {
            entries = albums.map { Entry(album: $0, title: FoldedName($0.title), artist: FoldedName($0.artistName ?? "")) }
        }

        public func ranked(_ query: String, artists: [String], limit: Int = AlbumSuggest.limit) -> [LibraryAlbum] {
            let wanted = artists.map(FoldedName.init).filter { !$0.isEmpty }
            func byArtist(_ entry: Entry) -> Bool { wanted.contains { entry.artist.sameName(as: $0) } }
            let folded = FoldedName(query)
            if folded.isEmpty {
                return Array(entries.filter(byArtist).map(\.album).prefix(limit))
            }
            let hits = entries.enumerated().compactMap { offset, entry in
                entry.title.rank(for: folded).map { (entry: entry, rank: $0, offset: offset, mine: byArtist(entry)) }
            }
            return hits.sorted { a, b in
                if a.mine != b.mine { return a.mine }
                return (a.rank, a.offset) < (b.rank, b.offset)
            }.prefix(limit).map(\.entry.album)
        }
    }
}

/// Подсказки поля «Альбом», пока пользователь печатает: ранжирование — вне главного потока, устаревший запрос
/// отменяется (как у исполнителей, без ожидания ввода: всё локально).
@MainActor
@Observable
public final class AlbumSuggestions {
    public private(set) var items: [LibraryAlbum] = []

    @ObservationIgnored private var index: Task<AlbumSuggest.Index, Never>
    @ObservationIgnored private(set) var work: Task<Void, Never>?

    /// albums — альбомы библиотеки (`AppModel.albums`); индекс строится вне главного потока.
    public init(albums: [LibraryAlbum]) {
        index = Task.detached(priority: .userInitiated) { AlbumSuggest.Index(albums) }
    }

    /// Текст поля, исполнители формы и альбом, с которым поле уже связано (его не подсказываем).
    public func update(_ query: String, artists: [String], excluding albumID: String?) {
        work?.cancel()
        let index = self.index
        work = Task { [weak self] in
            let built = await index.value
            let found = await Task.detached(priority: .userInitiated) { built.ranked(query, artists: artists) }.value
            guard !Task.isCancelled, let self else { return }
            self.items = found.filter { $0.id != albumID }
        }
    }

    /// Поле ушло из фокуса или выбран альбом.
    public func clear() {
        work?.cancel()
        work = nil
        items = []
    }
}
