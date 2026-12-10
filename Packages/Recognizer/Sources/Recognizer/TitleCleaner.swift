import Foundation

/// Чистка заголовка видео YouTube (§3.6 спеки): убрать скобки и хвосты из слов-шума, разделить «артист — название»,
/// канал «X - Topic» → артист X. Чистая функция, без сети.
public enum TitleCleaner {
    public struct Result: Equatable, Sendable {
        public var artist: String?
        public var title: String

        public init(artist: String?, title: String) {
            self.artist = artist
            self.title = title
        }
    }

    /// Слова-шум (без учёта регистра). Скобка или хвост удаляются, только если ВСЕ их слова отсюда (§3.6 спеки).
    static let noise: Set<String> = [
        "official", "video", "audio", "music", "lyric", "lyrics", "visualizer", "hd", "hq", "4k", "1080p", "720p",
        "клип", "премьера", "live", "session", "remastered",
        // русские формы тех же слов: «(Официальное видео)», «[Премьера клипа]»
        "официальный", "официальное", "официальная", "видео", "аудио", "клипа", "премьеры", "mv",
    ]
    /// Порядок важен: длинные тире — осознанный разделитель, дефис бывает внутри названия.
    static let separators = [" – ", " — ", " - ", " | "]
    static let topicSuffix = " - Topic"

    public static func clean(_ raw: String, channel: String? = nil) -> Result {
        let original = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var s = stripNoiseBrackets(original)
        s = stripNoiseTails(s).trimmingCharacters(in: .whitespaces)
        // из одних слов-шума: пустое название хуже шумного — оставляем как было
        if s.isEmpty { s = original }

        // авто-видео канала «X - Topic» — это ровно название трека: дефисы в нём не делим
        if let channel, channel.hasSuffix(topicSuffix) {
            let artist = String(channel.dropLast(topicSuffix.count)).trimmingCharacters(in: .whitespaces)
            if !artist.isEmpty { return Result(artist: artist, title: s) }
        }
        for sep in separators {
            if let r = s.range(of: sep) {
                let a = s[..<r.lowerBound].trimmingCharacters(in: .whitespaces)
                let t = s[r.upperBound...].trimmingCharacters(in: .whitespaces)
                if !a.isEmpty && !t.isEmpty { return Result(artist: a, title: t) }
            }
        }
        return Result(artist: nil, title: s)
    }

    private static let bracketRegex = try! NSRegularExpression(pattern: #"\s*[\(\[]([^\)\]]*)[\)\]]"#)

    /// Убирает (...) и [...], если внутри только слова-шум и разрешения («1080p», «4K»); остальные скобки остаются.
    static func stripNoiseBrackets(_ s: String) -> String {
        var out = s
        // с конца: замена не сдвигает индексы ещё не обработанных совпадений
        for m in bracketRegex.matches(in: s, range: NSRange(s.startIndex..., in: s)).reversed() {
            guard let inner = Range(m.range(at: 1), in: s), let whole = Range(m.range, in: out) else { continue }
            if isAllNoise(String(s[inner])) { out.replaceSubrange(whole, with: "") }
        }
        return out
    }

    /// Хвосты « | Official Lyric Video», « - Official Video»: отрезаются, пока последний кусок — целиком шум.
    static func stripNoiseTails(_ s: String) -> String {
        var out = s
        var changed = true
        while changed {
            changed = false
            for sep in separators {
                if let r = out.range(of: sep, options: .backwards), isAllNoise(String(out[r.upperBound...])) {
                    out = String(out[..<r.lowerBound])
                    changed = true
                }
            }
        }
        return out
    }

    static func isAllNoise(_ s: String) -> Bool {
        let words = s.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        return !words.isEmpty && words.allSatisfy { noise.contains($0) || isResolution($0) }
    }

    /// «2160p», «8k», «60fps» — технические пометки качества.
    static func isResolution(_ word: String) -> Bool {
        for suffix in ["p", "k", "fps"] where word.hasSuffix(suffix) {
            let digits = word.dropLast(suffix.count)
            if !digits.isEmpty && digits.allSatisfy(\.isNumber) { return true }
        }
        return false
    }
}
