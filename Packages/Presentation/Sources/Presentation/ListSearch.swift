import Foundation
import Observation
import Library

/// Текст для поиска по списку («Мне нравится»): одна и та же форма у строк и у запроса, в двух видах.
///
/// `plain` — без регистра и диакритики (ё = е, й = и, é = e), кириллица латиницей по простой ГОСТ-подобной таблице
/// (ж → zh, х → h, ц → ts, ч → ch, ш → sh, щ → shch, ы → y, ю → yu, я → ya, ъ ь — ничего), пробелы схлопнуты,
/// остальные знаки выброшены («Don't» → «dont», «М.Л.Д.» → «mld»).
///
/// `skeleton` — тот же текст, сведённый так, чтобы обе записи одного имени сошлись: повтор буквы — одна (кроме цифр),
/// kh → h, dzh → j, c → k (но ch — ch), q → k, x → ks, y → i. «ЛСП» и «LSP» — «lsp», «Скриптонит» — «skriptonit»
/// (а «Scriptonite» — «skriptonite»), «Карти» и «Carti» — «karti», «Джиган» и «Jigan» — «jigan». Таблица побуквенная,
/// не фонетическая: «плейбой» (pleiboi) и «Playboi» (plaiboi) не сходятся.
///
/// Слово запроса подходит, если его `plain` — подстрока `plain` строки или его `skeleton` — подстрока `skeleton`:
/// первое держит недонабранное слово («д» ещё до «дж», «c» ещё до «ch»), второе — другую азбуку. Скелет, сжатый до
/// одной буквы («kh», «zzz»), не ищется — см. `ListSearchIndex.needles`.
public enum SearchFold {
    public static func plain(_ text: String) -> String {
        let folded = text.lowercased().folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil)
        var out = String.UnicodeScalarView()
        var space = true
        for scalar in folded.unicodeScalars {
            if let latin = cyrillic[scalar] {
                out.append(contentsOf: latin.unicodeScalars)
                space = false
            } else if scalar.properties.isAlphabetic || scalar.properties.numericType != nil {
                out.append(scalar)
                space = false
            } else if scalar.properties.isWhitespace {
                if !space { out.append(" ") }
                space = true
            }
            // Прочие знаки («'», «.», «-», «(») выброшены: «Jay-Z» — «jayz», «Don't» — «dont».
        }
        if out.last == " " { out.removeLast() }
        return String(out)
    }

    /// Скелет текста, уже приведённого `plain`.
    public static func skeleton(_ plain: String) -> String {
        // Сначала повторы входа («Oxxxymiron» — «oxymiron»), потом правила, потом повторы выхода («rock» — «rokk» — «rok»).
        var input: [Unicode.Scalar] = []
        input.reserveCapacity(plain.unicodeScalars.count)
        for scalar in plain.unicodeScalars where !repeats(scalar, after: input.last) {
            input.append(scalar)
        }
        var out = String.UnicodeScalarView()
        func emit(_ scalar: Unicode.Scalar) {
            if !repeats(scalar, after: out.last) { out.append(scalar) }
        }
        var index = 0
        while index < input.count {
            let scalar = input[index]
            let next = index + 1 < input.count ? input[index + 1] : nil
            let afterNext = index + 2 < input.count ? input[index + 2] : nil
            switch scalar {
            case "d" where next == "z" && afterNext == "h":
                emit("j")
                index += 3
                continue
            case "k" where next == "h":
                emit("h")
                index += 2
                continue
            case "c" where next == "h":
                emit("c")
                emit("h")
                index += 2
                continue
            case "c", "q":
                emit("k")
            case "x":
                emit("k")
                emit("s")
            case "y":
                emit("i")
            default:
                emit(scalar)
            }
            index += 1
        }
        return String(out)
    }

    /// Повтор буквы схлопывается; цифры («2000») и пробелы не трогаются (пробелы уже одиночные).
    private static func repeats(_ scalar: Unicode.Scalar, after last: Unicode.Scalar?) -> Bool {
        scalar == last && scalar.properties.isAlphabetic
    }

    /// Кириллица → латиница (после свёртки регистра и диакритики: ё уже е, й уже и, ї уже і, ў уже у).
    static let cyrillic: [Unicode.Scalar: String] = [
        "а": "a", "б": "b", "в": "v", "г": "g", "д": "d", "е": "e", "ж": "zh", "з": "z", "и": "i", "й": "i",
        "к": "k", "л": "l", "м": "m", "н": "n", "о": "o", "п": "p", "р": "r", "с": "s", "т": "t", "у": "u",
        "ф": "f", "х": "h", "ц": "ts", "ч": "ch", "ш": "sh", "щ": "shch", "ъ": "", "ы": "y", "ь": "", "э": "e",
        "ю": "yu", "я": "ya", "ё": "e", "і": "i", "ї": "i", "є": "ye", "ґ": "g", "ў": "u",
    ]
}

/// Индекс строк списка для поиска: название, исполнители (строкой и по одному, с «feat.»), альбом.
/// Использует единый `FuzzySearch.Index` (транслит, фонетика RU↔EN, опечатки, раскладка) и возвращает результаты
/// в порядке релевантности.
public struct ListSearchIndex: Sendable {
    struct Entry: Sendable {
        let id: String
        let plain: [UInt8]
        let skeleton: [UInt8]
    }

    struct Needle: Sendable, Equatable {
        let plain: [UInt8]
        let skeleton: [UInt8]
    }

    let index: FuzzySearch.Index

    public init(_ items: [ListedTrack]) {
        index = FuzzySearch.Index(items.map { item in
            let (title, artist, album) = Self.weightedFields(item)
            return FuzzySearch.Document(id: item.id, fields: [
                FuzzySearch.Field(text: title, weight: 1.0),
                FuzzySearch.Field(text: artist, weight: 0.94),
                FuzzySearch.Field(text: album, weight: 0.78),
            ])
        })
    }

    public var count: Int { index.count }

    /// Есть ли в тексте хоть одно слово для поиска (одни пробелы и знаки — нет: весь список).
    public static func isQuery(_ text: String) -> Bool {
        FuzzySearch.Index.isQuery(text)
    }

    /// id найденных строк по убыванию релевантности; nil — запроса нет, весь список.
    public func ranked(_ query: String) -> [String]? {
        index.ranked(query)
    }

    /// Множество id найденных строк; nil — запроса нет, весь список.
    public func matches(_ query: String) -> Set<String>? {
        ranked(query).map(Set.init)
    }

    static func needles(_ query: String) -> [Needle] {
        SearchFold.plain(query).split(separator: " ").map { word in
            let plain = String(word)
            let skeleton = SearchFold.skeleton(plain)
            let usable = skeleton.unicodeScalars.count >= min(2, plain.unicodeScalars.count)
            return Needle(plain: Array(plain.utf8), skeleton: usable ? Array(skeleton.utf8) : [])
        }
    }

    static func contains(_ entry: Entry, _ needle: Needle) -> Bool {
        contains(entry.plain, needle.plain) || (!needle.skeleton.isEmpty && contains(entry.skeleton, needle.skeleton))
    }

    /// Подстрока байтов: memchr по первому байту, memcmp по остальным (UTF-8 — совпадение байтов = совпадение текста).
    static func contains(_ haystack: [UInt8], _ needle: [UInt8]) -> Bool {
        guard !needle.isEmpty else { return true }
        guard needle.count <= haystack.count else { return false }
        return haystack.withUnsafeBufferPointer { hay in
            needle.withUnsafeBufferPointer { pin in
                guard let hayBase = hay.baseAddress, let pinBase = pin.baseAddress else { return false }
                let first = Int32(pinBase.pointee)
                let rest = pin.count - 1
                var start = hayBase
                let last = hayBase + (hay.count - pin.count)
                while start <= last {
                    let span = last - start + 1
                    guard let hit = memchr(start, first, span) else { return false }
                    let at = UnsafePointer(hit.assumingMemoryBound(to: UInt8.self))
                    if rest == 0 || memcmp(at + 1, pinBase + 1, rest) == 0 { return true }
                    start = at + 1
                }
                return false
            }
        }
    }

    private static func weightedFields(_ item: ListedTrack) -> (title: String, artist: String, album: String) {
        switch item.content {
        case .saved(let track):
            let artists = ([track.artistName ?? ""] + track.artists.map(\.name))
                .filter { !$0.isEmpty }.joined(separator: " ")
            return (track.title, artists, track.albumTitle ?? "")
        case .pending(let pending):
            let artists = ([pending.artistName ?? ""] + pending.artists.map(\.name))
                .filter { !$0.isEmpty }.joined(separator: " ")
            return (pending.title, artists, pending.albumTitle ?? "")
        }
    }
}

/// Поиск по списку на экране («Мне нравится»): ввод — через `debounce` после последней буквы (пустой — сразу весь
/// список), индекс и сам поиск — вне главного потока; ответ на устаревший запрос не показывается. При активном
/// запросе `narrow` отдаёт найденные строки в порядке похожести (`foundOrder`).
@MainActor
@Observable
public final class ListSearch {
    /// id найденных строк в порядке убывания релевантности; nil — запроса нет, весь список.
    public private(set) var foundOrder: [String]?
    /// Множество найденных id (для проверок и совместимости); nil — запроса нет.
    public var found: Set<String>? { foundOrder.map(Set.init) }

    @ObservationIgnored private(set) var query = ""
    @ObservationIgnored private var index: Task<ListSearchIndex, Never>?
    @ObservationIgnored private var indexed: [ListedTrack]?
    @ObservationIgnored private(set) var work: Task<Void, Never>?
    @ObservationIgnored private let debounce: Duration

    public init(debounce: Duration = .milliseconds(150)) {
        self.debounce = debounce
    }

    /// Строки списка (при открытии поиска и при каждом их изменении): индекс — заново, вне главного потока; идущий
    /// запрос — заново сразу, без ожидания (снятый ♥ уходит из найденного).
    public func index(_ items: [ListedTrack]) {
        guard items != indexed else { return }
        indexed = items
        index = Task.detached(priority: .userInitiated) { ListSearchIndex(items) }
        if ListSearchIndex.isQuery(query) { run(after: nil) }
    }

    /// Текст поля поиска.
    public func type(_ text: String) {
        query = text
        guard ListSearchIndex.isQuery(text) else {
            work?.cancel()
            work = nil
            foundOrder = nil
            return
        }
        run(after: debounce)
    }

    /// Поиск закрыт: весь список, индекс отпущен.
    public func close() {
        type("")
        index = nil
        indexed = nil
    }

    /// Найденные строки в порядке релевантности; без запроса — все в исходном порядке `items`.
    public func narrow(_ items: [ListedTrack]) -> [ListedTrack] {
        guard let foundOrder else { return items }
        let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return foundOrder.compactMap { byID[$0] }
    }

    private func run(after delay: Duration?) {
        work?.cancel()
        guard let index else { return }  // индекса ещё нет — запрос подхватит `index(_:)`
        let query = self.query
        work = Task { [weak self] in
            if let delay {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
            }
            let built = await index.value
            let ids = await Task.detached(priority: .userInitiated) { built.ranked(query) }.value
            guard !Task.isCancelled, let self, self.query == query else { return }
            self.foundOrder = ids
        }
    }
}
