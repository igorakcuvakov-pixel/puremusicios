import Foundation
import Observation
import Core
import Library

/// Единый нечёткий поиск по библиотеке: фонетика RU↔EN, транслит, опечатки (префиксный и полный Damerau-Levenshtein),
/// автоисправление раскладки QWERTY↔ЙЦУКЕН, склейка без пробелов и ранжирование по релевантности.
public enum FuzzySearch {
    /// Расширенный фонетический скелет для сопоставления RU↔EN и близких написаний:
    /// «плейбой» ↔ «Playboi», «миаги» ↔ «Miyagi», «тентасион» ↔ «Tentacion», «оксимирон» ↔ «Oxxxymiron»,
    /// «викенд» ↔ «Weeknd», «снуп» ↔ «Snoop», «крид» ↔ «Kreed».
    public static func phonetic(_ plain: String) -> String {
        let raw = Array(plain.unicodeScalars)
        // Сначала долгие гласные («ee» → «i», «oo» → «u») до схлопывания повторов, потом схлопывание повторов букв.
        var input: [Unicode.Scalar] = []
        input.reserveCapacity(raw.count)
        var r = 0
        while r < raw.count {
            let s = raw[r]
            if r + 1 < raw.count && raw[r + 1] == s {
                if s == "e" {
                    if input.last != "i" { input.append("i") }
                    while r < raw.count && raw[r] == "e" { r += 1 }
                    continue
                } else if s == "o" {
                    if input.last != "u" { input.append("u") }
                    while r < raw.count && raw[r] == "o" { r += 1 }
                    continue
                }
            }
            if !(s == input.last && s.properties.isAlphabetic) {
                input.append(s)
            }
            r += 1
        }
        var out = String.UnicodeScalarView()
        func emit(_ s: Unicode.Scalar) {
            if !(s == out.last && s.properties.isAlphabetic) { out.append(s) }
        }
        var i = 0
        while i < input.count {
            let s = input[i]
            let n1 = i + 1 < input.count ? input[i + 1] : nil
            let n2 = i + 2 < input.count ? input[i + 2] : nil
            let n3 = i + 3 < input.count ? input[i + 3] : nil
            switch s {
            case "s" where n1 == "h" && n2 == "c" && n3 == "h":
                emit("s"); emit("h"); i += 4; continue
            case "d" where n1 == "z" && n2 == "h":
                emit("j"); i += 3; continue
            case "z" where n1 == "h":
                emit("j"); i += 2; continue
            case "k" where n1 == "h":
                emit("h"); i += 2; continue
            case "p" where n1 == "h":
                emit("f"); i += 2; continue
            case "t" where n1 == "h":
                emit("t"); i += 2; continue
            case "c" where n1 == "h":
                emit("c"); emit("h"); i += 2; continue
            case "c" where n1 == "k":
                emit("k"); i += 2; continue
            case "c" where n1 == "i" || n1 == "e" || n1 == "y":
                emit("s"); i += 1; continue
            case "c", "q":
                emit("k")
            case "x":
                emit("k"); emit("s")
            case "w":
                emit("v")
            case "y":
                emit("i")
            case "e" where n1 == "i" || n1 == "y":
                emit("a"); emit("i"); i += 2; continue
            case "a" where n1 == "y":
                emit("a"); emit("i"); i += 2; continue
            case "e" where n1 == "a":
                emit("i"); i += 2; continue
            case "o" where n1 == "u":
                emit("u"); i += 2; continue
            case "a" where n1 == "u":
                emit("o"); i += 2; continue
            default:
                emit(s)
            }
            i += 1
        }
        return String(out)
    }

    /// Переключение раскладки клавиатуры QWERTY ↔ ЙЦУКЕН (`rbyj` → `кино`, `crhbgnjybn` → `скриптонит`).
    /// Возвращает nil, если в строке мало символов или раскладка не меняется.
    public static func switchLayout(_ text: String) -> String? {
        let lower = text.lowercased()
        var cyrCount = 0
        var latCount = 0
        for s in lower.unicodeScalars {
            if ruToEn[s] != nil { cyrCount += 1 }
            else if enToRu[s] != nil { latCount += 1 }
        }
        guard cyrCount > 0 || latCount > 0 else { return nil }
        let table = latCount >= cyrCount ? enToRu : ruToEn
        var out = String.UnicodeScalarView()
        out.reserveCapacity(lower.unicodeScalars.count)
        var changed = 0
        var mappedAlpha = 0
        for s in lower.unicodeScalars {
            if let mapped = table[s] {
                out.append(mapped)
                changed += 1
                if mapped.properties.isAlphabetic { mappedAlpha += 1 }
            } else {
                out.append(s)
                if s.properties.isAlphabetic || s.properties.numericType != nil { mappedAlpha += 1 }
            }
        }
        guard changed >= 3, mappedAlpha >= 3 else { return nil }
        return String(out)
    }

    private static let enToRu: [Unicode.Scalar: Unicode.Scalar] = [
        "q": "й", "w": "ц", "e": "у", "r": "к", "t": "е", "y": "н", "u": "г", "i": "ш", "o": "щ", "p": "з",
        "[": "х", "]": "ъ", "a": "ф", "s": "ы", "d": "в", "f": "а", "g": "п", "h": "р", "j": "о", "k": "л",
        "l": "д", ";": "ж", "'": "э", "z": "я", "x": "ч", "c": "с", "v": "м", "b": "и", "n": "т", "m": "ь",
        ",": "б", ".": "ю", "`": "ё",
    ]

    private static let ruToEn: [Unicode.Scalar: Unicode.Scalar] = [
        "й": "q", "ц": "w", "у": "e", "к": "r", "е": "t", "н": "y", "г": "u", "ш": "i", "щ": "o", "з": "p",
        "х": "[", "ъ": "]", "ф": "a", "ы": "s", "в": "d", "а": "f", "п": "g", "р": "h", "о": "j", "л": "k",
        "д": "l", "ж": ";", "э": "'", "я": "z", "ч": "x", "с": "c", "м": "v", "и": "b", "т": "n", "ь": "m",
        "б": ",", "ю": ".", "ё": "`",
    ]

    // MARK: - Индекс и токены

    public struct Token: Sendable {
        public let bytes: [UInt8]
        public let mask: UInt32

        public init(_ bytes: [UInt8]) {
            self.bytes = bytes
            self.mask = FuzzySearch.letterMask(bytes)
        }

        public init(_ string: String) {
            self.init(Array(string.utf8))
        }
    }

    public struct Field: Sendable {
        public let weight: Double
        public let plain: [UInt8]
        public let skeleton: [UInt8]
        public let phonetic: [UInt8]
        public let joinedPhonetic: [UInt8]
        public let plainMask: UInt32
        public let skeletonMask: UInt32
        public let phoneticMask: UInt32

        public init(text: String, weight: Double) {
            self.weight = weight
            let p = SearchFold.plain(text)
            let sk = SearchFold.skeleton(p)
            let ph = FuzzySearch.phonetic(p)
            let pBytes = Array(p.utf8)
            let skBytes = Array(sk.utf8)
            let phBytes = Array(ph.utf8)
            self.plain = pBytes
            self.skeleton = skBytes
            self.phonetic = phBytes
            self.joinedPhonetic = phBytes.filter { $0 != 0x20 }
            self.plainMask = FuzzySearch.letterMask(pBytes)
            self.skeletonMask = FuzzySearch.letterMask(skBytes)
            self.phoneticMask = FuzzySearch.letterMask(phBytes)
        }
    }

    public struct Document: Sendable {
        public let id: String
        public let fields: [Field]
        public let plainMask: UInt32
        public let skeletonMask: UInt32
        public let phoneticMask: UInt32

        public init(id: String, fields: [Field]) {
            self.id = id
            let nonEmpty = fields.filter { !$0.plain.isEmpty }
            self.fields = nonEmpty
            var pm: UInt32 = 0
            var sm: UInt32 = 0
            var phm: UInt32 = 0
            for f in nonEmpty {
                pm |= f.plainMask
                sm |= f.skeletonMask
                phm |= f.phoneticMask
            }
            self.plainMask = pm
            self.skeletonMask = sm
            self.phoneticMask = phm
        }
    }

    /// Уникальное фонетическое слово словаря и список документов, в которых оно встречается (для O(|vocab|) fuzzy).
    struct VocabEntry: Sendable {
        let token: Token
        let postings: [(docIndex: Int, weight: Double)]
    }

    struct QueryToken: Sendable {
        let plain: Token
        let skeleton: Token?
        let phonetic: Token?
        let maxEdits: Int
    }

    struct ParsedQuery: Sendable {
        let phrasePlain: [UInt8]
        let phrasePhonetic: [UInt8]
        let joinedPhonetic: [UInt8]
        let joinedMask: UInt32
        let tokens: [QueryToken]
        let minRequired: Int
        let weight: Double
    }

    /// Быстрый индекс документов для ранжированного нечёткого поиска.
    public struct Index: Sendable {
        public let documents: [Document]
        let vocab: [VocabEntry]

        public init(_ documents: [Document]) {
            self.documents = documents
            // Строим словарь уникальных фонетических слов длины ≥ 4 (с буквами):
            // Damerau-Levenshtein на запросе бежит один раз по уникальным словам, а не по каждому из тысяч треков.
            var map: [[UInt8]: Int] = [:]
            var tokens: [Token] = []
            var postings: [[(docIndex: Int, weight: Double)]] = []
            for (docIdx, doc) in documents.enumerated() {
                var seenInDoc: [Int: Int] = [:]
                for field in doc.fields {
                    let bytes = field.phonetic
                    var start = 0
                    let count = bytes.count
                    while start < count {
                        while start < count && bytes[start] == 0x20 { start += 1 }
                        var end = start
                        while end < count && bytes[end] != 0x20 { end += 1 }
                        let len = end - start
                        if len >= 4 {
                            let word = Array(bytes[start..<end])
                            let mask = FuzzySearch.letterMask(word)
                            // Чисто цифровые слова (годы, номера треков) в нечёткий словарь не кладём.
                            if (mask & 0x03FF_FFFF) != 0 {
                                let vIdx: Int
                                if let existing = map[word] {
                                    vIdx = existing
                                } else {
                                    vIdx = tokens.count
                                    map[word] = vIdx
                                    tokens.append(Token(word))
                                    postings.append([])
                                }
                                if let pos = seenInDoc[vIdx] {
                                    if field.weight > postings[vIdx][pos].weight {
                                        postings[vIdx][pos].weight = field.weight
                                    }
                                } else {
                                    seenInDoc[vIdx] = postings[vIdx].count
                                    postings[vIdx].append((docIdx, field.weight))
                                }
                            }
                        }
                        start = end + 1
                    }
                }
            }
            var built: [VocabEntry] = []
            built.reserveCapacity(tokens.count)
            for i in 0..<tokens.count {
                built.append(VocabEntry(token: tokens[i], postings: postings[i]))
            }
            self.vocab = built
        }

        public var count: Int { documents.count }

        public static func isQuery(_ text: String) -> Bool {
            if !SearchFold.plain(text).isEmpty { return true }
            if let switched = FuzzySearch.switchLayout(text), !SearchFold.plain(switched).isEmpty { return true }
            return false
        }

        /// Идентификаторы совпавших документов по убыванию релевантности; nil — пустой запрос.
        public func ranked(_ query: String, limit: Int? = nil) -> [String]? {
            let primary = FuzzySearch.parseSingle(query, weight: 1.0, allowFuzzy: true)
            let fallback: ParsedQuery? = FuzzySearch.switchLayout(query).flatMap { switched in
                let parsed = FuzzySearch.parseSingle(switched, weight: 0.92, allowFuzzy: true)
                return parsed?.phrasePlain == primary?.phrasePlain ? nil : parsed
            }
            guard primary != nil || fallback != nil else { return nil }

            var strict: [(index: Int, id: String, score: Double)] = []
            var soft: [(index: Int, id: String, score: Double)] = []
            if let primary {
                evaluate(primary, strict: &strict, soft: &soft)
            }
            // Исправление раскладки подключаем только если основной запрос не дал строгих совпадений —
            // так обычные слова («baby», «halo») не дают ложных совпадений в другой раскладке.
            if strict.isEmpty, let fallback {
                evaluate(fallback, strict: &strict, soft: &soft)
            }

            var chosen: [(index: Int, id: String, score: Double)]
            if !strict.isEmpty {
                chosen = strict
                if strict.count < 3, !soft.isEmpty {
                    chosen.append(contentsOf: soft)
                }
            } else {
                chosen = soft
            }
            chosen.sort { a, b in
                if a.score != b.score { return a.score > b.score }
                return a.index < b.index
            }
            if let limit, chosen.count > limit {
                return chosen.prefix(limit).map(\.id)
            }
            return chosen.map(\.id)
        }

        private func evaluate(_ parsed: ParsedQuery,
                              strict: inout [(index: Int, id: String, score: Double)],
                              soft: inout [(index: Int, id: String, score: Double)]) {
            // Считаем нечёткие совпадения один раз по словарю уникальных слов (O(|vocab|)).
            let fuzzyMaps: [[Int: Double]] = parsed.tokens.map { q in
                guard q.maxEdits > 0, let target = q.phonetic, (target.mask & 0x03FF_FFFF) != 0 else { return [:] }
                return FuzzySearch.fuzzyLookup(target, maxEdits: q.maxEdits, vocab: vocab)
            }
            for (idx, doc) in documents.enumerated() {
                let (s, isStrict) = FuzzySearch.score(docIndex: idx, doc: doc, query: parsed, fuzzyMaps: fuzzyMaps)
                if isStrict {
                    if s > 0 { strict.append((idx, doc.id, s)) }
                } else if s > 0 {
                    soft.append((idx, doc.id, s))
                }
            }
        }
    }

    // MARK: - Разбор запроса и оценка

    private static func parseSingle(_ text: String, weight: Double, allowFuzzy: Bool) -> ParsedQuery? {
        let plain = SearchFold.plain(text)
        guard !plain.isEmpty else { return nil }
        let ph = phonetic(plain)
        let words = plain.split(separator: " ")
        guard !words.isEmpty else { return nil }
        let tokens: [QueryToken] = words.map { w in
            let pStr = String(w)
            let skStr = SearchFold.skeleton(pStr)
            let phStr = phonetic(pStr)
            let pCount = pStr.unicodeScalars.count
            let skUsable = skStr.unicodeScalars.count >= min(2, pCount)
            let phUsable = phStr.unicodeScalars.count >= min(2, pCount)
            let pTok = Token(pStr)
            let skTok = skUsable ? Token(skStr) : nil
            let phTok = phUsable ? Token(phStr) : nil
            let maxEdits: Int
            if !allowFuzzy || phTok == nil {
                maxEdits = 0
            } else {
                let len = phTok!.bytes.count
                if len < 4 {
                    maxEdits = 0
                } else if len <= 6 {
                    maxEdits = 1
                } else if len <= 9 {
                    maxEdits = 2
                } else {
                    maxEdits = min(3, len / 3)
                }
            }
            return QueryToken(plain: pTok, skeleton: skTok, phonetic: phTok, maxEdits: maxEdits)
        }
        let joined = ph.utf8.filter { $0 != 0x20 }
        let minReq = tokens.count == 1 ? 1 : Int(ceil(0.6 * Double(tokens.count)))
        return ParsedQuery(
            phrasePlain: Array(plain.utf8),
            phrasePhonetic: Array(ph.utf8),
            joinedPhonetic: joined,
            joinedMask: letterMask(joined),
            tokens: tokens,
            minRequired: minReq,
            weight: weight
        )
    }

    /// Один проход по словарю уникальных слов: возвращает `docIndex -> лучший нечёткий балл` (уже с весом поля).
    private static func fuzzyLookup(_ q: Token, maxEdits: Int, vocab: [VocabEntry]) -> [Int: Double] {
        let qLen = q.bytes.count
        guard qLen >= 4 else { return [:] }
        var hits: [Int: Double] = [:]
        for entry in vocab {
            let tok = entry.token
            let wLen = tok.bytes.count
            if (q.mask & ~tok.mask).nonzeroBitCount > maxEdits { continue }
            let wantFull = abs(qLen - wLen) <= maxEdits
            let wantPrefix = wLen > qLen && qLen >= 5
            guard wantFull || wantPrefix else { continue }

            let (fullDist, prefixDist, prefixLen) = editDistances(q.bytes, tok.bytes, limit: maxEdits,
                                                                  computePrefix: wantPrefix)
            let baseScore: Double
            if wantFull && fullDist <= maxEdits {
                let ratio = 1.0 - Double(fullDist) / Double(max(qLen, wLen))
                baseScore = 0.56 + 0.16 * ratio
            } else if wantPrefix && prefixDist <= maxEdits {
                let ratio = 1.0 - Double(prefixDist) / Double(max(prefixLen, 1))
                baseScore = 0.50 + 0.14 * ratio
            } else {
                continue
            }
            for posting in entry.postings {
                let weighted = baseScore * posting.weight
                if let prev = hits[posting.docIndex] {
                    if weighted > prev { hits[posting.docIndex] = weighted }
                } else {
                    hits[posting.docIndex] = weighted
                }
            }
        }
        return hits
    }

    /// Быстрая проверка, может ли документ совпасть точно/префиксом/подстрокой с токеном `q`.
    @inline(__always)
    private static func docMayMatchExact(_ doc: Document, _ q: QueryToken) -> Bool {
        if (q.plain.mask & ~doc.plainMask) == 0 { return true }
        if let sk = q.skeleton, (sk.mask & ~doc.skeletonMask) == 0 { return true }
        if let ph = q.phonetic, (ph.mask & ~doc.phoneticMask) == 0 { return true }
        return false
    }

    /// Возвращает (балл, всеЛиСловаСовпали).
    static func score(docIndex: Int, doc: Document, query: ParsedQuery,
                      fuzzyMaps: [[Int: Double]]) -> (Double, Bool) {
        let tokenCount = query.tokens.count
        var sum = 0.0
        var matched = 0
        var strongMatched = 0
        for i in 0..<tokenCount {
            let q = query.tokens[i]
            var best = 0.0
            if docMayMatchExact(doc, q) {
                for field in doc.fields {
                    let s = scoreTokenExact(q, in: field) * field.weight
                    if s > best { best = s }
                    if best >= field.weight { break }
                }
            }
            if best < 0.72, let fuzzy = fuzzyMaps[i][docIndex], fuzzy > best {
                best = fuzzy
            }
            if best > 0 {
                matched += 1
                sum += best
                if best >= 0.65 { strongMatched += 1 }
            } else {
                let remaining = tokenCount - 1 - i
                if matched + remaining < query.minRequired {
                    if query.joinedPhonetic.count >= 4, (query.joinedMask & ~doc.phoneticMask) == 0 {
                        return scoreJoined(doc: doc, query: query)
                    }
                    return (0, false)
                }
            }
        }
        if matched < tokenCount, query.joinedPhonetic.count >= 4, (query.joinedMask & ~doc.phoneticMask) == 0 {
            let joined = scoreJoined(doc: doc, query: query)
            if joined.0 > 0 { return joined }
        }
        if matched == tokenCount {
            var total = sum / Double(tokenCount)
            for field in doc.fields {
                if field.plain == query.phrasePlain || field.phonetic == query.phrasePhonetic {
                    total += 0.18 * field.weight
                    break
                } else if startsWith(field.plain, query.phrasePlain)
                            || (!query.phrasePhonetic.isEmpty && startsWith(field.phonetic, query.phrasePhonetic)) {
                    total += 0.10 * field.weight
                    break
                } else if tokenCount >= 2,
                          (ListSearchIndex.contains(field.plain, query.phrasePlain)
                           || (!query.phrasePhonetic.isEmpty && ListSearchIndex.contains(field.phonetic, query.phrasePhonetic))) {
                    total += 0.06 * field.weight
                    break
                }
            }
            return (total * query.weight, true)
        }
        if tokenCount >= 2, strongMatched > 0, matched >= query.minRequired {
            let coverage = Double(matched) / Double(tokenCount)
            return ((sum / Double(tokenCount)) * coverage * 0.45 * query.weight, false)
        }
        return (0, false)
    }

    private static func scoreJoined(doc: Document, query: ParsedQuery) -> (Double, Bool) {
        var bestJoined = 0.0
        for field in doc.fields where (query.joinedMask & ~field.phoneticMask) == 0 {
            if ListSearchIndex.contains(field.joinedPhonetic, query.joinedPhonetic) {
                let ratio = Double(query.joinedPhonetic.count) / Double(max(field.joinedPhonetic.count, 1))
                let s = (0.80 + 0.14 * ratio) * field.weight
                if s > bestJoined { bestJoined = s }
            }
        }
        return bestJoined > 0 ? (bestJoined * query.weight, true) : (0, false)
    }

    private static func scoreTokenExact(_ q: QueryToken, in field: Field) -> Double {
        var best = 0.0
        if (q.plain.mask & ~field.plainMask) == 0 {
            let s = matchBytes(field.plain, needle: q.plain.bytes)
            if s > best { best = s }
            if best >= 0.99 { return best }
        }
        if let sk = q.skeleton, (sk.mask & ~field.skeletonMask) == 0 {
            let s = matchBytes(field.skeleton, needle: sk.bytes) * 0.98
            if s > best { best = s }
            if best >= 0.97 { return best }
        }
        if let ph = q.phonetic, (ph.mask & ~field.phoneticMask) == 0 {
            let s = matchBytes(field.phonetic, needle: ph.bytes) * 0.96
            if s > best { best = s }
        }
        return best
    }

    /// Быстрый поиск `needle` в пробельно-разделённом `haystack` через C `memchr/memcmp`:
    /// точное слово (1.0 / 0.985), префикс слова (0.86–0.96), подстрока (0.78), нет (0.0).
    private static func matchBytes(_ haystack: [UInt8], needle: [UInt8]) -> Double {
        let nLen = needle.count
        let hLen = haystack.count
        guard nLen > 0, nLen <= hLen else { return 0 }
        return haystack.withUnsafeBufferPointer { hay in
            needle.withUnsafeBufferPointer { pin in
                guard let hayBase = hay.baseAddress, let pinBase = pin.baseAddress else { return 0 }
                let first = Int32(pinBase.pointee)
                let rest = nLen - 1
                var start = hayBase
                let last = hayBase + (hLen - nLen)
                var best = 0.0
                while start <= last {
                    let span = last - start + 1
                    guard let hit = memchr(start, first, span) else { break }
                    let at = UnsafePointer(hit.assumingMemoryBound(to: UInt8.self))
                    if rest == 0 || memcmp(at + 1, pinBase + 1, rest) == 0 {
                        let offset = at - hayBase
                        let atWordStart = offset == 0 || hayBase[offset - 1] == 0x20
                        let endOffset = offset + nLen
                        let atWordEnd = endOffset == hLen || hayBase[endOffset] == 0x20
                        if atWordStart && atWordEnd {
                            if offset == 0 { return 1.0 }
                            if 0.985 > best { best = 0.985 }
                        } else if atWordStart {
                            var wEnd = endOffset
                            while wEnd < hLen && hayBase[wEnd] != 0x20 { wEnd += 1 }
                            let wLen = wEnd - offset
                            let score = (offset == 0 ? 0.87 : 0.85) + 0.10 * (Double(nLen) / Double(wLen))
                            if score > best { best = score }
                        } else if 0.78 > best {
                            best = 0.78
                        }
                    }
                    start = at + 1
                }
                return best
            }
        }
    }

    @inline(__always)
    private static func startsWith(_ haystack: [UInt8], _ prefix: [UInt8]) -> Bool {
        let n = prefix.count
        guard n > 0, haystack.count >= n else { return false }
        return haystack.withUnsafeBufferPointer { hay in
            prefix.withUnsafeBufferPointer { pre in
                guard let h = hay.baseAddress, let p = pre.baseAddress else { return false }
                return memcmp(h, p, n) == 0
            }
        }
    }

    /// Битовая маска ASCII-букв и цифр (0…31) для мгновенной отсечки до edit distance и memchr.
    static func letterMask(_ bytes: [UInt8]) -> UInt32 {
        var mask: UInt32 = 0
        for b in bytes {
            if b >= 97 && b <= 122 {          // 'a'...'z'
                mask |= 1 &<< UInt32(b - 97)
            } else if b >= 48 && b <= 57 {    // '0'...'9'
                mask |= 1 &<< UInt32(26 + (b - 48) % 6)
            }
        }
        return mask
    }

    /// Один без-аллокационный проход Optimal String Alignment / Damerau-Levenshtein:
    /// считает и полное расстояние (`full`), и лучшее расстояние до префикса `b` (`prefix`, `prefixLen`).
    static func editDistances(_ a: [UInt8], _ b: [UInt8], limit: Int,
                              computePrefix: Bool) -> (full: Int, prefix: Int, prefixLen: Int) {
        let n = a.count
        let m = min(b.count, computePrefix ? n + limit : b.count)
        let fail = limit + 1
        if !computePrefix && abs(n - b.count) > limit { return (fail, fail, 0) }
        if n == 0 { return (b.count, 0, 0) }
        if m == 0 { return (n, n, 0) }

        let stride = m + 1
        return withUnsafeTemporaryAllocation(of: Int.self, capacity: stride * 3) { buf in
            let p2 = buf.baseAddress!
            let p1 = p2 + stride
            let cur = p1 + stride
            var r2 = p2
            var r1 = p1
            var rc = cur
            for j in 0...m { r1[j] = j }
            for i in 1...n {
                rc[0] = i
                var rowMin = i
                let ai = a[i - 1]
                for j in 1...m {
                    let cost = ai == b[j - 1] ? 0 : 1
                    var v = min(r1[j] + 1, min(rc[j - 1] + 1, r1[j - 1] + cost))
                    if i > 1 && j > 1 && ai == b[j - 2] && a[i - 2] == b[j - 1] {
                        let trans = r2[j - 2] + 1
                        if trans < v { v = trans }
                    }
                    rc[j] = v
                    if v < rowMin { rowMin = v }
                }
                if rowMin > limit { return (fail, fail, 0) }
                let tmp = r2
                r2 = r1
                r1 = rc
                rc = tmp
            }
            let full = b.count <= m ? r1[b.count] : fail
            var bestPref = fail
            var bestLen = 0
            if computePrefix {
                let lo = max(1, n - limit)
                let hi = min(m, n + limit)
                if lo <= hi {
                    for j in lo...hi where r1[j] < bestPref {
                        bestPref = r1[j]
                        bestLen = j
                    }
                }
            }
            return (full, bestPref, bestLen)
        }
    }

    /// Ограниченный Damerau-Levenshtein (для тестов и внешних вызовов).
    public static func damerauLevenshtein(_ a: [UInt8], _ b: [UInt8], limit: Int) -> Int {
        editDistances(a, b, limit: limit, computePrefix: false).full
    }
}

/// Единый нечёткий поиск по всей библиотеке («Моё» → лупа): треки, альбомы, исполнители, плейлисты — все ранжируются
/// по похожести (транслит, фонетика RU↔EN, опечатки, раскладка).
public struct LibraryFuzzyIndex: Sendable {
    let tracks: FuzzySearch.Index
    let albums: FuzzySearch.Index
    let artists: FuzzySearch.Index
    let playlists: FuzzySearch.Index

    public init(tracks: [LibraryTrack], albums: [LibraryAlbum], artists: [LibraryArtist],
                playlists: [PlaylistSummary]) {
        self.tracks = FuzzySearch.Index(tracks.map { track in
            let artistText = ([track.artistName ?? ""] + track.artists.map(\.name))
                .filter { !$0.isEmpty }.joined(separator: " ")
            return FuzzySearch.Document(id: track.id, fields: [
                FuzzySearch.Field(text: track.title, weight: 1.0),
                FuzzySearch.Field(text: artistText, weight: 0.94),
                FuzzySearch.Field(text: track.albumTitle ?? "", weight: 0.78),
            ])
        })
        self.albums = FuzzySearch.Index(albums.map { album in
            FuzzySearch.Document(id: album.id, fields: [
                FuzzySearch.Field(text: album.title, weight: 1.0),
                FuzzySearch.Field(text: album.artistName ?? "", weight: 0.85),
            ])
        })
        self.artists = FuzzySearch.Index(artists.map { artist in
            FuzzySearch.Document(id: artist.id, fields: [
                FuzzySearch.Field(text: artist.name, weight: 1.0),
            ])
        })
        self.playlists = FuzzySearch.Index(playlists.map { playlist in
            FuzzySearch.Document(id: playlist.id, fields: [
                FuzzySearch.Field(text: playlist.name, weight: 1.0),
            ])
        })
    }

    public func search(_ query: String, tracks allTracks: [LibraryTrack], albums allAlbums: [LibraryAlbum],
                       artists allArtists: [LibraryArtist], playlists allPlaylists: [PlaylistSummary],
                       trackLimit: Int = 100) -> LibrarySearchResults {
        guard FuzzySearch.Index.isQuery(query) else { return .empty }
        let trackIDs = tracks.ranked(query, limit: trackLimit) ?? []
        let albumIDs = albums.ranked(query, limit: 40) ?? []
        let artistIDs = artists.ranked(query, limit: 40) ?? []
        let playlistIDs = playlists.ranked(query, limit: 40) ?? []

        let trackByID = Dictionary(allTracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let albumByID = Dictionary(allAlbums.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let artistByID = Dictionary(allArtists.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let playlistByID = Dictionary(allPlaylists.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        return LibrarySearchResults(
            tracks: trackIDs.compactMap { trackByID[$0] },
            albums: albumIDs.compactMap { albumByID[$0] },
            artists: artistIDs.compactMap { artistByID[$0] },
            playlists: playlistIDs.compactMap { playlistByID[$0] }
        )
    }
}

/// Модель нечёткого поиска для экрана «Треки» (`MineTracks`): кэширует `FuzzySearch.Index` вне главного потока,
/// дебаунсит ввод (~0,15 с) и отдаёт найденные строки в порядке релевантности.
@MainActor
@Observable
public final class SortedTrackSearch {
    public private(set) var foundOrder: [String]?

    @ObservationIgnored private var query = ""
    @ObservationIgnored private var indexTask: Task<FuzzySearch.Index, Never>?
    @ObservationIgnored private var indexedIDs: [String] = []
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private let debounce: Duration

    public init(debounce: Duration = .milliseconds(150)) {
        self.debounce = debounce
    }

    public var isActive: Bool { FuzzySearch.Index.isQuery(query) }

    public func index(_ rows: [SortedTrack]) {
        let ids = rows.map(\.id)
        guard ids != indexedIDs else { return }
        indexedIDs = ids
        let snapshot = rows.map(\.track)
        indexTask = Task.detached(priority: .userInitiated) {
            FuzzySearch.Index(snapshot.map { track in
                let artistText = ([track.artistName ?? ""] + track.artists.map(\.name))
                    .filter { !$0.isEmpty }.joined(separator: " ")
                return FuzzySearch.Document(id: track.id, fields: [
                    FuzzySearch.Field(text: track.title, weight: 1.0),
                    FuzzySearch.Field(text: artistText, weight: 0.94),
                    FuzzySearch.Field(text: track.albumTitle ?? "", weight: 0.78),
                ])
            })
        }
        if FuzzySearch.Index.isQuery(query) { run(after: nil) }
    }

    public func type(_ text: String) {
        query = text
        guard FuzzySearch.Index.isQuery(text) else {
            work?.cancel()
            work = nil
            foundOrder = nil
            return
        }
        run(after: debounce)
    }

    public func narrow(_ rows: [SortedTrack]) -> [SortedTrack] {
        guard let foundOrder else { return rows }
        let byID = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return foundOrder.compactMap { byID[$0] }
    }

    private func run(after delay: Duration?) {
        work?.cancel()
        guard let indexTask else { return }
        let query = self.query
        work = Task { [weak self] in
            if let delay {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
            }
            let built = await indexTask.value
            let ids = await Task.detached(priority: .userInitiated) { built.ranked(query) }.value
            guard !Task.isCancelled, let self, self.query == query else { return }
            self.foundOrder = ids
        }
    }
}

/// Модель нечёткого поиска по всей библиотеке («Моё» → лупа): кэширует `LibraryFuzzyIndex` вне главного потока,
/// перестраивает только при изменении библиотеки и ищет с дебаунсом (~0,15 с).
@MainActor
@Observable
public final class LibrarySearchController {
    public private(set) var results: LibrarySearchResults = .empty
    public private(set) var hasSearched = false

    @ObservationIgnored private var query = ""
    @ObservationIgnored private var indexTask: Task<LibraryFuzzyIndex, Never>?
    @ObservationIgnored private var tracks: [LibraryTrack] = []
    @ObservationIgnored private var albums: [LibraryAlbum] = []
    @ObservationIgnored private var artists: [LibraryArtist] = []
    @ObservationIgnored private var playlists: [PlaylistSummary] = []
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private let debounce: Duration

    public init(debounce: Duration = .milliseconds(150)) {
        self.debounce = debounce
    }

    public func updateLibrary(tracks: [LibraryTrack], albums: [LibraryAlbum], artists: [LibraryArtist],
                              playlists: [PlaylistSummary]) {
        guard tracks != self.tracks || albums != self.albums || artists != self.artists || playlists != self.playlists
        else { return }
        self.tracks = tracks
        self.albums = albums
        self.artists = artists
        self.playlists = playlists
        indexTask = Task.detached(priority: .userInitiated) {
            LibraryFuzzyIndex(tracks: tracks, albums: albums, artists: artists, playlists: playlists)
        }
        if FuzzySearch.Index.isQuery(query) { run(after: nil) }
    }

    public func type(_ text: String) {
        query = text
        guard FuzzySearch.Index.isQuery(text) else {
            work?.cancel()
            work = nil
            results = .empty
            hasSearched = false
            return
        }
        run(after: debounce)
    }

    private func run(after delay: Duration?) {
        work?.cancel()
        guard let indexTask else { return }
        let query = self.query
        let tracks = self.tracks
        let albums = self.albums
        let artists = self.artists
        let playlists = self.playlists
        work = Task { [weak self] in
            if let delay {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
            }
            let built = await indexTask.value
            let found = await Task.detached(priority: .userInitiated) {
                built.search(query, tracks: tracks, albums: albums, artists: artists, playlists: playlists)
            }.value
            guard !Task.isCancelled, let self, self.query == query else { return }
            self.results = found
            self.hasSearched = true
        }
    }
}
