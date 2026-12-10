import Foundation
import Core

/// Трек библиотеки, для которого ищут другой источник: что сравнивать и что сейчас лежит на iPhone.
public struct AltTarget: Equatable, Sendable {
    public var title: String
    public var artist: String?
    /// Длительность текущей версии, с; nil — неизвестна (ожидающий трек без длительности).
    public var durationSeconds: Int?
    /// Ключ текущего источника («yandex:123»): такая строка — «сейчас», скачивать её незачем.
    public var currentKey: String?
    /// Пометка текущей версии (флаг её источника неизвестен — только название).
    public var currentMark: ContentMark?

    public init(title: String, artist: String?, durationSeconds: Int?, currentKey: String?,
                currentMark: ContentMark? = nil) {
        self.title = title
        self.artist = artist
        self.durationSeconds = durationSeconds
        self.currentKey = currentKey
        self.currentMark = currentMark
    }

    public var provider: Provider? {
        currentKey.flatMap { $0.split(separator: ":", maxSplits: 1).first }.flatMap { Provider(rawValue: String($0)) }
    }

    /// Текущая версия похожа на цензурную (пометка) или пришла из Яндекса (там часто два выпуска — с цензурой и без):
    /// тогда версии без цензуры выше, а «цензура?» ниже.
    public var prefersUncensored: Bool {
        provider == .yandex || CensorMarks.badge(title: title, mark: currentMark) == .censored
    }

    /// Поиск по умолчанию: «исполнитель название» без пометок цензуры — так находятся обе версии.
    public var query: String {
        [artist, CensorMarks.stripped(title)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
    }
}

/// Строка листа «Скачать из другого источника…»: предложение источника и всё, что про него показать.
public struct AltCandidate: Equatable, Sendable, Identifiable {
    public var offer: SourceOffer
    public var badge: CensorBadge?
    /// Длительность кандидата минус текущей, с; nil — одна из них неизвестна.
    public var durationDelta: Int?
    /// 0…1 с поправкой за цензуру: чем выше, тем раньше в списке.
    public var score: Double
    /// Это и есть текущий источник трека.
    public var isCurrent: Bool

    public init(offer: SourceOffer, badge: CensorBadge?, durationDelta: Int?, score: Double, isCurrent: Bool) {
        self.offer = offer
        self.badge = badge
        self.durationDelta = durationDelta
        self.score = score
        self.isCurrent = isCurrent
    }

    public var id: String { offer.candidate.id }
    public var candidate: Candidate { offer.candidate }
    /// Скачать отсюда можно (Jamendo с запретом автора — нельзя).
    public var canSave: Bool { offer.saveQuality != nil }
}

/// Порядок строк: лучшее совпадение первым — название (без пометок цензуры), исполнитель (или кто залил),
/// близость длительности; другая версия записи (ремикс, концерт, кавер) — ниже. Когда текущая версия цензурная
/// или из Яндекса (`AltTarget.prefersUncensored`), «без цензуры» поднимается, «цензура?» опускается. При равном
/// счёте — качество файла, затем `Provider.tieBreakRank`, затем порядок ответа.
public enum AltRanking {
    static let titleWeight = 0.45
    static let artistWeight = 0.3
    static let durationWeight = 0.25
    /// Длительности расходятся на столько секунд и больше — за длительность ноль.
    static let durationSpan = 30.0
    /// Длительность неизвестна у одной из сторон.
    static let unknownDuration = 0.3
    static let censorBonus = 0.15
    static let versionPenalty = 0.2

    public static func rank(_ offers: [SourceOffer], target: AltTarget) -> [AltCandidate] {
        var seen = Set<String>()
        let unique = offers.filter { seen.insert($0.candidate.id).inserted }
        let rows = unique.map { row($0, target: target) }
        let keys = rows.enumerated().map { index, row in
            (row.score, row.offer.saveQuality?.tier ?? -1, -row.offer.provider.tieBreakRank, -index)
        }
        return rows.indices.sorted { keys[$0] > keys[$1] }.map { rows[$0] }
    }

    public static func row(_ offer: SourceOffer, target: AltTarget) -> AltCandidate {
        let candidate = offer.candidate
        let badge = CensorMarks.badge(candidate)
        var delta: Int?
        if let mine = target.durationSeconds, let theirs = candidate.durationSeconds { delta = theirs - mine }
        var score = titleWeight * titleScore(target.title, candidate.title)
            + artistWeight * artistScore(target.artist, offer)
            + durationWeight * durationScore(delta)
        // Пометки цензуры («Radio Edit», «Clean Edit») — не другая запись: их скобки не считаются.
        if !versionMarks(candidate.title, candidate.artist).subtracting(versionMarks(target.title, target.artist)).isEmpty {
            score -= versionPenalty
        }
        if target.prefersUncensored {
            switch badge {
            case .uncensored?: score += censorBonus
            case .censored?: score -= censorBonus
            case nil: break
            }
        }
        return AltCandidate(offer: offer, badge: badge, durationDelta: delta, score: score,
                            isCurrent: candidate.id == target.currentKey)
    }

    /// 1 — названия без пометок цензуры равны (нормализация альбомов); иначе доля общих значимых слов (до 0.8).
    static func titleScore(_ wanted: String, _ found: String) -> Double {
        let a = CensorMarks.stripped(wanted), b = CensorMarks.stripped(found)
        if AlbumMatching.normalized(a) == AlbumMatching.normalized(b) { return 1 }
        return 0.8 * overlap(a, b)
    }

    /// 1 — исполнитель совпал (или совпал тот, кто залил — SoundCloud); неизвестен — 0.5; иначе доля общих слов (до 0.5).
    static func artistScore(_ wanted: String?, _ offer: SourceOffer) -> Double {
        guard let wanted, !wanted.trimmingCharacters(in: .whitespaces).isEmpty else { return 0.5 }
        if AlbumMatching.artistsMatch(wanted, offer.candidate.artist)
            || AlbumMatching.artistsMatch(wanted, offer.uploader) { return 1 }
        // Исполнитель в названии видео («Artist - Song»): тоже совпадение, но слабее.
        let words = Set(TrackMatcher.words(offer.candidate.title))
        let artistWords = TrackMatcher.significantWords(wanted)
        if !artistWords.isEmpty, artistWords.allSatisfy(words.contains) { return 0.8 }
        return 0.5 * overlap(wanted, offer.candidate.artist ?? "")
    }

    /// Ровно та же длительность — 1, дальше линейно до нуля на 30 с; неизвестна — 0.3.
    static func durationScore(_ delta: Int?) -> Double {
        guard let delta else { return unknownDuration }
        return max(0, 1 - Double(abs(delta)) / durationSpan)
    }

    /// Доля общих значимых слов (Жаккар).
    static func overlap(_ a: String, _ b: String) -> Double {
        let x = Set(TrackMatcher.significantWords(a)), y = Set(TrackMatcher.significantWords(b))
        guard !x.isEmpty || !y.isEmpty else { return 0 }
        return Double(x.intersection(y).count) / Double(x.union(y).count)
    }

    /// Пометки другой версии записи (`TrackMatcher.versionMarks`) в названии без скобок цензуры и в исполнителе.
    static func versionMarks(_ title: String, _ artist: String?) -> Set<String> {
        TrackMatcher.versionMarks(Candidate(provider: .fileImport, providerID: "", title: CensorMarks.stripped(title),
                                            artist: artist, album: nil, durationSeconds: nil, thumbnailURL: nil))
    }
}
