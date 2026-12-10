import Foundation

/// Сравнение распознанного трека с кандидатом (§4.5 спеки).
public enum Matcher {
    public struct Verdict: Equatable, Sendable {
        public var titleSim: Double
        public var artistSim: Double
        /// |Δ длительности| в секундах; nil — сверить нечем.
        public var durationDelta: Int?
        /// §4.5: titleSim ≥ 0,90 ∧ artistSim ≥ 0,85 ∧ |Δ| ≤ 3 с.
        public var isConfident: Bool

        public init(titleSim: Double, artistSim: Double, durationDelta: Int?, isConfident: Bool) {
            self.titleSim = titleSim
            self.artistSim = artistSim
            self.durationDelta = durationDelta
            self.isConfident = isConfident
        }

        /// Название совпало уверенно (✓ у поля в шторке).
        public var titleConfident: Bool { titleSim >= Matcher.titleThreshold - Matcher.epsilon }
        /// Исполнитель совпал уверенно.
        public var artistConfident: Bool { artistSim >= Matcher.artistThreshold - Matcher.epsilon }
    }

    public static let titleThreshold = 0.90
    public static let artistThreshold = 0.85
    public static let maxDurationDelta = 3
    /// Запас на двоичное представление: 1 − 1/10 должно пройти порог 0,90.
    static let epsilon = 1e-9

    /// Нижний регистр, ё→е, всё кроме букв и цифр — пробел, пробелы схлопнуты.
    public static func normalize(_ s: String) -> String {
        let lowered = s.lowercased().replacingOccurrences(of: "ё", with: "е")
        let kept = lowered.map { $0.isLetter || $0.isNumber ? $0 : " " }
        return String(kept).split(separator: " ").joined(separator: " ")
    }

    /// 1 − Левенштейн / max(длина) после нормализации. Пустое против чего угодно — 0, а не 1:
    /// пустой артист не должен давать «уверенность». Кириллица и латиница одного имени («Кино» / «Kino» у iTunes)
    /// сравниваются ещё и в транслите — берётся лучшее из двух.
    public static func similarity(_ a: String, _ b: String) -> Double {
        let (na, nb) = (normalize(a), normalize(b))
        let direct = ratio(Array(na), Array(nb))
        guard direct < 1 else { return direct }
        return max(direct, ratio(Array(transliterate(na)), Array(transliterate(nb))))
    }

    static func ratio(_ x: [Character], _ y: [Character]) -> Double {
        guard !x.isEmpty, !y.isEmpty else { return 0 }
        return 1 - Double(levenshtein(x, y)) / Double(max(x.count, y.count))
    }

    /// Простая транслитерация русского (для уже нормализованной строки: нижний регистр, ё→е).
    static func transliterate(_ s: String) -> String {
        var out = ""
        for ch in s { out += latin[ch] ?? String(ch) }
        return out
    }

    static let latin: [Character: String] = [
        "а": "a", "б": "b", "в": "v", "г": "g", "д": "d", "е": "e", "ж": "zh", "з": "z", "и": "i", "й": "y",
        "к": "k", "л": "l", "м": "m", "н": "n", "о": "o", "п": "p", "р": "r", "с": "s", "т": "t", "у": "u",
        "ф": "f", "х": "kh", "ц": "ts", "ч": "ch", "ш": "sh", "щ": "shch", "ъ": "", "ы": "y", "ь": "", "э": "e",
        "ю": "yu", "я": "ya",
    ]

    /// `seconds` — длительность исходного видео; у кандидата без длительности авто-✓ невозможен (честно: сверить нечем).
    public static func score(title: String, artist: String?, seconds: Int?, against c: MetaCandidate) -> Verdict {
        let titleSim = similarity(title, c.title)
        let artistSim = artist.map { similarity($0, c.artist) } ?? 0
        var delta: Int?
        if let seconds, let theirs = c.durationSeconds { delta = abs(seconds - theirs) }
        let confident = titleSim >= titleThreshold - epsilon && artistSim >= artistThreshold - epsilon
            && delta.map { $0 <= maxDurationDelta } == true
        return Verdict(titleSim: titleSim, artistSim: artistSim, durationDelta: delta, isConfident: confident)
    }

    /// Лучший кандидат: см. `precedes`.
    public static func best(of candidates: [MetaCandidate], title: String, artist: String?,
                            seconds: Int?) -> (candidate: MetaCandidate, verdict: Verdict)? {
        scored(candidates, title: title, artist: artist, seconds: seconds).first
    }

    /// Кандидаты от лучшего к худшему — для списка в шторке.
    public static func ranked(_ candidates: [MetaCandidate], title: String, artist: String?,
                              seconds: Int?) -> [MetaCandidate] {
        scored(candidates, title: title, artist: artist, seconds: seconds).map(\.candidate)
    }

    static func scored(_ candidates: [MetaCandidate], title: String, artist: String?,
                       seconds: Int?) -> [(candidate: MetaCandidate, verdict: Verdict)] {
        candidates.enumerated()
            .map { (offset: $0.offset, candidate: $0.element,
                    verdict: score(title: title, artist: artist, seconds: seconds, against: $0.element),
                    sameScript: sameScriptArtist(artist, $0.element.artist)) }
            .sorted { a, b in
                precedes((a.verdict, a.sameScript), (b.verdict, b.sameScript)) ?? (a.offset < b.offset)
            }
            .map { (candidate: $0.candidate, verdict: $0.verdict) }
    }

    /// Порядок: уверенные (§4.5) раньше прочих; затем больше titleSim + artistSim; затем артист записан так же,
    /// как у видео (без транслита: «Кино», а не «Kino»); затем меньше |Δ| (без длительности — хуже всех).
    /// nil — равны.
    static func precedes(_ a: (Verdict, Bool), _ b: (Verdict, Bool)) -> Bool? {
        if a.0.isConfident != b.0.isConfident { return a.0.isConfident }
        let (l, r) = (a.0.titleSim + a.0.artistSim, b.0.titleSim + b.0.artistSim)
        if abs(l - r) > epsilon { return l > r }
        if a.1 != b.1 { return a.1 }
        let (dl, dr) = (a.0.durationDelta ?? .max, b.0.durationDelta ?? .max)
        if dl != dr { return dl < dr }
        return nil
    }

    /// Артист кандидата похож на распознанный без транслита.
    static func sameScriptArtist(_ ours: String?, _ theirs: String) -> Bool {
        guard let ours else { return false }
        return ratio(Array(normalize(ours)), Array(normalize(theirs))) >= artistThreshold - epsilon
    }

    static func levenshtein(_ a: [Character], _ b: [Character]) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var prev = Array(0...b.count)
        for i in 1...a.count {
            var cur = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            prev = cur
        }
        return prev[b.count]
    }
}
