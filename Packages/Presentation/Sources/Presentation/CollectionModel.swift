import Foundation
import Core
import Library
import Sourcing

/// «Моё» по образцу «Коллекции»: подписи разделов, «Моя волна по коллекции», топ года строками, тренд исполнителей.
/// Всё — чистые функции над тем, что уже есть у приложения; ничего не выдумывается.
public enum CollectionText {
    /// 2435 → «2 435»: группы по три через неразрывный пробел (как пишут числа по-русски).
    public static func grouped(_ n: Int) -> String {
        let digits = String(n.magnitude)
        var groups: [Substring] = []
        var end = digits.endIndex
        while end > digits.startIndex {
            let start = digits.index(end, offsetBy: -3, limitedBy: digits.startIndex) ?? digits.startIndex
            groups.insert(digits[start..<end], at: 0)
            end = start
        }
        return (n < 0 ? "-" : "") + groups.joined(separator: "\u{00A0}")
    }

    /// «1 трек», «2 435 треков», «22 трека» — число с группами и слово по нему.
    public static func tracks(_ n: Int) -> String {
        count(n, "трек", "трека", "треков")
    }

    public static func projects(_ n: Int) -> String {
        count(n, "проект", "проекта", "проектов")
    }

    /// Слово по числу (`StatsText.count`), число — с группами.
    public static func count(_ n: Int, _ one: String, _ few: String, _ many: String) -> String {
        let word = StatsText.count(n, one, few, many).split(separator: " ", maxSplits: 1).last.map(String.init) ?? many
        return "\(grouped(n)) \(word)"
    }

    /// Сколько слушал исполнителя: «меньше минуты», «42 минуты», «1 час», «1,5 часа», «12 часов».
    /// От часа — с одним знаком после запятой; дробное число часов — всегда «часа» (1,5 часа, 10,5 часа).
    public static func listeningTime(_ seconds: Double) -> String {
        let minutes = Int(max(0, seconds) / 60)
        guard minutes > 0 else { return "меньше минуты" }
        guard minutes >= 60 else { return count(minutes, "минута", "минуты", "минут") }
        let tenths = Int((max(0, seconds) / 360).rounded())
        let (whole, fraction) = (tenths / 10, tenths % 10)
        guard fraction > 0 else { return count(whole, "час", "часа", "часов") }
        return "\(grouped(whole)),\(fraction) часа"
    }

    /// Подпись «Мой <год>»: сколько музыки в этом году — «12 ч музыки в этом году».
    public static func yearLine(_ report: StatsReport) -> String {
        "\(StatsText.headline(report.totalSeconds)) музыки в этом году"
    }
}

/// «Моя волна по коллекции»: только своё — скачанные треки библиотеки, без сети. Лайкнутые и остальные перемешаны
/// каждые отдельно и идут через один (лайк, свой, лайк…), как свои треки «Любимого» у «Моей волны»; кончился один
/// список — дальше другой. Подкасты — не волна. Дальше порядок правят переходы (`HarmonicOrder`), если включены.
public enum CollectionWave {
    public static func order<R: RandomNumberGenerator>(liked: [LibraryTrack], library: [LibraryTrack],
                                                       using rng: inout R) -> [LibraryTrack] {
        var seen = Set<String>()
        let favorites = liked.filter { !$0.isPodcast && seen.insert($0.id).inserted }.shuffled(using: &rng)
        let rest = library.filter { !$0.isPodcast && seen.insert($0.id).inserted }.shuffled(using: &rng)
        var result: [LibraryTrack] = []
        result.reserveCapacity(favorites.count + rest.count)
        for i in 0..<max(favorites.count, rest.count) {
            if i < favorites.count { result.append(favorites[i]) }
            if i < rest.count { result.append(rest[i]) }
        }
        return result
    }

    public static func order(liked: [LibraryTrack], library: [LibraryTrack]) -> [LibraryTrack] {
        var rng = SystemRandomNumberGenerator()
        return order(liked: liked, library: library, using: &rng)
    }
}

/// Строка топа года в «Моё»: трек библиотеки — файлом; поток — строкой источника (из снимка журнала).
public enum CollectionTopItem: Equatable, Identifiable, Sendable {
    case track(LibraryTrack, rank: StatsRank)
    case stream(Candidate, rank: StatsRank)

    public var id: String { rank.id }

    public var rank: StatsRank {
        switch self {
        case .track(_, rank: let rank): rank
        case .stream(_, rank: let rank): rank
        }
    }

    /// Топ треков «Итогов» → строки. Ключ источника есть в библиотеке (сам или через псевдоним `libraryKey`) — трек;
    /// иначе — поток; свой файл, которого больше нет, потоком не включить — строки нет.
    public static func items(_ ranks: [StatsRank], tracks: [LibraryTrack],
                             libraryKey: (Candidate) -> String) -> [CollectionTopItem] {
        var byKey: [String: LibraryTrack] = [:]
        for track in tracks where byKey[track.sourceKey] == nil { byKey[track.sourceKey] = track }
        return ranks.compactMap { rank in
            let stream = PlayedStream(id: rank.id, title: rank.title, artist: rank.subtitle, album: nil,
                                      artworkURL: rank.artworkURL, durationSeconds: nil)
            let candidate = JournalCandidates.candidate(for: stream)
            if let track = byKey[rank.id] ?? candidate.flatMap({ byKey[libraryKey($0)] }) {
                return .track(track, rank: rank)
            }
            return candidate.map { .stream($0, rank: rank) }
        }
    }
}

/// Место исполнителя против прошлого периода: выше, ниже, то же.
public enum ArtistTrend: Equatable, Sendable {
    case up, down, same

    /// Прошлого периода нет (не слушал совсем) — nil: тренду не от чего считаться. Не было в прошлом топе — выше.
    public static func of(_ rank: StatsRank, previous: [StatsRank]?) -> ArtistTrend? {
        guard let previous, !previous.isEmpty else { return nil }
        guard let before = previous.first(where: { $0.id == rank.id })?.rank else { return .up }
        if rank.rank < before { return .up }
        if rank.rank > before { return .down }
        return .same
    }
}
