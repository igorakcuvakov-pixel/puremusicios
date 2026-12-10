import Foundation

/// Строка синхронного текста: с какой секунды звучит и слова. Пустые слова — проигрыш.
public struct LyricLine: Equatable, Hashable, Sendable {
    public var time: Double
    public var text: String

    public init(time: Double, text: String) {
        self.time = time
        self.text = text
    }
}

/// Что показать на «Сейчас играет» (план 13).
public enum LyricsContent: Equatable, Sendable {
    /// Строки со временем по возрастанию; хотя бы одна со словами.
    case synced([LyricLine])
    /// Текст без времени по строкам; пустая строка — граница куплетов (не больше одной подряд).
    case plain([String])
    /// LRCLIB знает песню и говорит, что слов нет.
    case instrumental
    /// В LRCLIB нет текста этой песни.
    case notFound
}

/// Ответ LRCLIB в том виде, как он хранится у трека (`track_lyrics`) и в кэше сессии.
/// Ни текста, ни отметки «инструментал» — «нет текста» (`notFound`): его тоже хранят, чтобы не спрашивать снова.
public struct LyricsRecord: Equatable, Sendable {
    public var lrclibID: Int?
    public var synced: String?
    public var plain: String?
    public var instrumental: Bool

    public init(lrclibID: Int?, synced: String?, plain: String?, instrumental: Bool) {
        self.lrclibID = lrclibID
        self.synced = synced
        self.plain = plain
        self.instrumental = instrumental
    }

    public static let notFound = LyricsRecord(lrclibID: nil, synced: nil, plain: nil, instrumental: false)

    /// Синхронный текст, если в нём есть строка со словами; иначе простой; иначе «инструментал»; иначе «нет».
    public var content: LyricsContent {
        let lines = synced.map(LRC.parse) ?? []
        if lines.contains(where: { !$0.text.isEmpty }) { return .synced(lines) }
        let plainLines = self.plainLines
        if !plainLines.isEmpty { return .plain(plainLines) }
        return instrumental ? .instrumental : .notFound
    }

    /// Строки со словами — для поиска по строчке: без проигрышей и пустых строк.
    public var textLines: [String] {
        switch content {
        case .synced(let lines): lines.map(\.text).filter { !$0.isEmpty }
        case .plain(let lines): lines.filter { !$0.isEmpty }
        case .instrumental, .notFound: []
        }
    }

    /// Текст для поиска по строчке (`lyrics_fts`): строки со словами через перевод строки.
    public var searchText: String { textLines.joined(separator: "\n") }

    /// Простой текст по строкам: пробелы схлопнуты, пустые строки по краям убраны, подряд идущие — одна.
    var plainLines: [String] {
        var lines: [String] = []
        for raw in (plain ?? "").split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if line.isEmpty && (lines.last?.isEmpty ?? true) { continue }
            lines.append(line)
        }
        if lines.last?.isEmpty == true { lines.removeLast() }
        return lines
    }
}

/// Разбор LRC (поле LRCLIB `syncedLyrics`).
/// - Метка строки — `[мм:сс]`, `[мм:сс.д]`…`[мм:сс.ддд]` или `[мм:сс:сс]`; меток у строки может быть несколько (припев).
/// - Строки без метки времени (`[ar:…]`, `[offset:…]`, просто текст) пропускаются: смещение LRCLIB не использует.
/// - Пословные метки `<мм:сс.сс>` вырезаются, пробелы схлопываются; пустой текст — проигрыш.
/// - Время — целые миллисекунды / 1000: `[01:02.3]` даёт ровно 62.3.
public enum LRC {
    public static func parse(_ text: String) -> [LyricLine] {
        var found: [(line: LyricLine, order: Int)] = []
        for (order, raw) in text.split(whereSeparator: \.isNewline).enumerated() {
            var rest = Substring(raw)
            var times: [Double] = []
            while let stamp = rest.prefixMatch(of: #/\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\]/#) {
                let minutes = Int(stamp.1) ?? 0
                let seconds = Int(stamp.2) ?? 0
                // «.5» — полсекунды, «.05» — пять сотых: дробь дополняется нулями справа до миллисекунд.
                let millis = stamp.3.flatMap { Int(String($0).padding(toLength: 3, withPad: "0", startingAt: 0)) } ?? 0
                times.append(Double(minutes * 60_000 + seconds * 1_000 + millis) / 1_000)
                rest = rest[stamp.range.upperBound...]
            }
            guard !times.isEmpty else { continue }
            let words = rest.replacing(#/<\d{1,3}:\d{2}(?:[.:]\d{1,3})?>/#, with: "")
            let line = words.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            for time in times { found.append((LyricLine(time: time, text: line), order)) }
        }
        return found.sorted { ($0.line.time, $0.order) < ($1.line.time, $1.order) }.map(\.line)
    }
}

extension Array where Element == LyricLine {
    /// Строка, которая звучит в момент seconds: последняя с `time ≤ seconds`; до первой — nil.
    /// Строки — по возрастанию времени (`LRC.parse`), поиск двоичный.
    public func lineIndex(at seconds: Double) -> Int? {
        var low = 0
        var high = count
        while low < high {
            let mid = (low + high) / 2
            if self[mid].time <= seconds { low = mid + 1 } else { high = mid }
        }
        return low == 0 ? nil : low - 1
    }
}

/// Слова для поиска по строчке — те же, что видит FTS5 `unicode61` над `LibraryStore.searchText`.
public enum LyricsText {
    /// Нижний регистр, ё → е, только буквы и цифры: «Don't stop» → «don», «t», «stop».
    public static func words(_ text: String) -> [String] {
        text.lowercased().replacingOccurrences(of: "ё", with: "е")
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
    }

    /// Строка, с которой начинается фраза запроса: слова подряд (в том числе через границу строк),
    /// последнее — как начало слова. Нет такой — nil.
    public static func line(in lines: [String], matching query: String) -> String? {
        let wanted = words(query)
        guard let last = wanted.last else { return nil }
        let head = wanted.dropLast()
        let tokens = lines.enumerated().flatMap { index, line in words(line).map { (index, $0) } }
        guard tokens.count >= wanted.count else { return nil }
        for start in 0...(tokens.count - wanted.count) {
            let window = tokens[start..<(start + wanted.count)]
            if zip(window.dropLast(), head).allSatisfy({ $0.1 == $1 }), window.last?.1.hasPrefix(last) == true {
                return lines[tokens[start].0]
            }
        }
        return nil
    }
}
