import Foundation

/// Пометка версии строки «Скачать из другого источника…»: слышна ли там цензура.
public enum CensorBadge: String, Equatable, Hashable, Sendable {
    /// «без цензуры»: источник пометил трек explicit («E») или в скобках названия «Explicit», «Dirty», «Uncensored».
    case uncensored
    /// «цензура?»: источник пометил чистой версией или в скобках «Clean», «Censored», «Radio Edit», «Edited» —
    /// по названию это догадка, отсюда «?».
    case censored

    public var label: String {
        switch self {
        case .uncensored: "без цензуры"
        case .censored: "цензура?"
        }
    }
}

/// Пометки цензуры: флаг источника (`ContentMark`) и слова версии в скобках названия. Слова вне скобок не считаются:
/// песня может называться «Clean» или «Dirty» целиком.
public enum CensorMarks {
    /// Слова (как у `TrackMatcher.words`) версии без цензуры.
    static let uncensoredPhrases: [[String]] = [
        ["explicit"], ["dirty"], ["uncensored"], ["uncut"], ["без", "цензуры"], ["нецензурная"], ["нецензурная", "версия"],
    ]
    /// Слова цензурной версии. «radio edit» бывает и просто короче — поэтому «цензура?».
    static let censoredPhrases: [[String]] = [
        ["clean"], ["censored"], ["radio", "edit"], ["radio", "version"], ["edited"], ["edit", "clean"], ["цензура"],
        ["цензурная"], ["без", "мата"], ["чистая", "версия"],
    ]

    /// Пометка строки: флаг источника главнее названия; «explicit» в скобках — без цензуры, «clean» — цензура?
    public static func badge(title: String, mark: ContentMark?) -> CensorBadge? {
        switch mark {
        case .explicit?: return .uncensored
        case .clean?: return .censored
        case nil: break
        }
        let segments = versionSegments(title).map(TrackMatcher.words)
        if segments.contains(where: { contains($0, uncensoredPhrases) }) { return .uncensored }
        if segments.contains(where: { contains($0, censoredPhrases) }) { return .censored }
        return nil
    }

    /// Строка кандидата: флаг источника и его название.
    public static func badge(_ candidate: Candidate) -> CensorBadge? {
        badge(title: candidate.title, mark: candidate.contentMark)
    }

    /// Название без скобок с пометками цензуры: «Song (Clean)» → «Song», «Song [Explicit]» → «Song». Другие скобки
    /// («(Live)», «(Remix)») остаются: это другая версия, а не та же песня с цензурой или без.
    public static func stripped(_ title: String) -> String {
        var text = title
        for match in title.matches(of: bracketPattern).reversed() {
            let words = TrackMatcher.words(String(title[match.range]))
            if contains(words, uncensoredPhrases) || contains(words, censoredPhrases) {
                text.removeSubrange(match.range)
            }
        }
        return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Текст в круглых и квадратных скобках.
    static func versionSegments(_ title: String) -> [String] {
        title.matches(of: bracketPattern).map { String(title[$0.range]) }
    }

    static var bracketPattern: Regex<Substring> { #/[\(\[][^\)\]]*[\)\]]/# }

    /// Слова содержат одну из фраз подряд.
    static func contains(_ words: [String], _ phrases: [[String]]) -> Bool {
        phrases.contains { phrase in
            guard phrase.count <= words.count else { return false }
            return (0...(words.count - phrase.count)).contains { start in
                Array(words[start..<(start + phrase.count)]) == phrase
            }
        }
    }
}
