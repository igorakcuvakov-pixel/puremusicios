import Foundation

/// Страница исполнителя: только «подтверждённые» данные — из канала исполнителя YouTube Music (browse UC…),
/// не из текстового поиска. Альбомы и синглы — полностью (по «Ещё»).
public struct ArtistPage: Equatable, Sendable {
    /// Канал YouTube Music (UC…).
    public var browseID: String
    public var name: String
    /// «207 млн слушателей в месяц» (или «5,5 млн подписчиков», если слушателей YouTube не показывает).
    public var audience: String?
    /// Фото исполнителя (широкий баннер шапки), самое крупное.
    public var photoURL: URL?
    /// «Популярное»: топ треков канала — в порядке YouTube Music (это его собственное место, не сортировка по счётчику).
    public var topTracks: [Candidate]
    /// Прослушивания строк «Популярного» по `Candidate.id` («2,4 млрд прослушиваний» → 2 400 000 000); строки, где
    /// YouTube их не назвал, здесь нет.
    public var topPlays: [String: Int]
    public var albums: [AlbumRef]
    /// «Синглы и EP».
    public var singles: [AlbumRef]
    /// Плейлист-волна «Радио» исполнителя (RDEM…) из кнопки шапки; nil — кнопки нет (план 14: тогда радио —
    /// от первого трека «Популярного»).
    public var radioPlaylistID: String?

    public init(browseID: String, name: String, audience: String?, photoURL: URL?, topTracks: [Candidate],
                albums: [AlbumRef], singles: [AlbumRef], radioPlaylistID: String? = nil, topPlays: [String: Int] = [:]) {
        self.browseID = browseID
        self.name = name
        self.audience = audience
        self.photoURL = photoURL
        self.topTracks = topTracks
        self.albums = albums
        self.singles = singles
        self.radioPlaylistID = radioPlaylistID
        self.topPlays = topPlays
    }
}

/// Кнопка «Ещё» у карусели: отдельный browse с params (дискография MPAD…).
public struct ArtistMore: Equatable, Hashable, Sendable {
    public var browseID: String
    public var params: String

    public init(browseID: String, params: String) {
        self.browseID = browseID
        self.params = params
    }
}

/// Трек из «Все треки»: релиз, с которого он взят, и трек его треклиста (кандидат, номер, длительность) — и
/// популярность песни по всем её версиям.
public struct ArtistTrack: Equatable, Sendable, Identifiable {
    public var release: AlbumRef
    public var track: AlbumTrack
    /// Ключ песни — нормализованное название: по нему склеиваются версии с разных релизов и ведётся история мест.
    public var key: String
    /// Прослушивания песни: наибольшее у её версий (альбом, сингл, делюкс) и у её строки «Популярного»; nil — никто
    /// не назвал.
    public var plays: Int?
    /// Место песни в «Популярном» канала (с 1); nil — её там нет.
    public var topRank: Int?

    public var id: String { "\(release.browseID)#\(track.number)" }
    /// Есть сигнал популярности: счётчик или место в «Популярном».
    public var isRanked: Bool { plays != nil || topRank != nil }

    public init(release: AlbumRef, track: AlbumTrack, plays: Int? = nil, topRank: Int? = nil) {
        self.release = release
        self.track = track
        self.key = TitleMatching.normalized(track.title)
        self.plays = plays ?? track.plays
        self.topRank = topRank
    }
}

/// Исполнители источника.
public protocol ArtistSource: Sendable {
    /// Исполнитель по имени (поиск с фильтром «Исполнители»): нормализованное имя совпадает целиком; у «A, B» —
    /// или по первому имени. Нет совпадения → nil («Исполнитель не найден на YouTube Music»).
    func findArtist(name: String) async throws -> SuggestedArtist?
    /// Канал исполнителя: шапка, «Популярное», альбомы и синглы полностью (по «Ещё»).
    func artist(browseID: String) async throws -> ArtistPage
}

/// «Все треки» исполнителя из треклистов его релизов.
public enum ArtistDiscography {
    /// В каком порядке собирать и показывать релизы: альбомы от старых к новым (без года — в конце), потом EP,
    /// потом синглы, тоже от старых к новым. Так у одинаковых песен первой встречается версия с исходного альбома,
    /// а не с поздних сборников и не с сингла.
    public static func order(_ releases: [AlbumRef]) -> [AlbumRef] {
        releases.enumerated().sorted { a, b in
            let keyA = (rank(a.element.kind), a.element.year ?? Int.max, a.offset)
            let keyB = (rank(b.element.kind), b.element.year ?? Int.max, b.offset)
            return keyA < keyB
        }.map(\.element)
    }

    /// Треклисты релизов без дублей, в порядке `order`. Дубль — одинаковое нормализованное название
    /// (регистр, ё/е, «Remastered»): остаётся первая версия (альбомная, не сингл), но играбельная важнее серой.
    /// Прослушивания песни — наибольшие из всех её версий.
    public static func tracks(of releases: [AlbumDetails]) -> [ArtistTrack] {
        let byID = Dictionary(releases.map { ($0.ref.browseID, $0) }, uniquingKeysWith: { first, _ in first })
        var result: [ArtistTrack] = []
        var index: [String: Int] = [:]
        for ref in order(releases.map(\.ref)) {
            guard let details = byID[ref.browseID] else { continue }
            for track in details.tracks {
                let key = TitleMatching.normalized(track.title)
                if let existing = index[key] {
                    let plays = [result[existing].plays, track.plays].compactMap { $0 }.max()
                    if result[existing].track.candidate == nil, track.candidate != nil {
                        result[existing] = ArtistTrack(release: details.ref, track: track)
                    }
                    result[existing].plays = plays
                    continue
                }
                index[key] = result.count
                result.append(ArtistTrack(release: details.ref, track: track))
            }
        }
        return result
    }

    /// «Все треки» по популярности (решение пользователя 2026-12-08). Сначала песни со счётчиком прослушиваний —
    /// больше вперёд (равные — YouTube округляет — по месту в «Популярном», дальше как в дискографии); потом песни без
    /// счётчика, но с местом в «Популярном» — по месту; в конце песни без сигнала — от новых релизов к старым (без
    /// года — последними), внутри релиза — по треклисту. Строка «Популярного» узнаётся по videoId версии или по
    /// названию; её место и счётчик (если больше) достаются песне.
    public static func byPopularity(_ tracks: [ArtistTrack], top: [Candidate] = [],
                                    topPlays: [String: Int] = [:]) -> [ArtistTrack] {
        var rankByID: [String: Int] = [:]
        var rankByKey: [String: Int] = [:]
        for (offset, candidate) in top.enumerated() {
            rankByID[candidate.id] = rankByID[candidate.id] ?? offset + 1
            let key = TitleMatching.normalized(candidate.title)
            rankByKey[key] = rankByKey[key] ?? offset + 1
        }
        let ranked = tracks.enumerated().map { offset, item -> (item: ArtistTrack, offset: Int) in
            var item = item
            if let rank = item.track.candidate.flatMap({ rankByID[$0.id] }) ?? rankByKey[item.key] {
                item.topRank = rank
                if let plays = topPlays[top[rank - 1].id] { item.plays = max(item.plays ?? 0, plays) }
            }
            return (item, offset)
        }
        return ranked.sorted { a, b in
            let (x, y) = (a.item, b.item)
            let tierX = x.plays != nil ? 0 : x.topRank != nil ? 1 : 2
            let tierY = y.plays != nil ? 0 : y.topRank != nil ? 1 : 2
            if tierX != tierY { return tierX < tierY }
            switch tierX {
            case 0:
                if x.plays != y.plays { return (x.plays ?? 0) > (y.plays ?? 0) }
                if x.topRank != y.topRank { return (x.topRank ?? Int.max) < (y.topRank ?? Int.max) }
            case 1:
                if x.topRank != y.topRank { return (x.topRank ?? Int.max) < (y.topRank ?? Int.max) }
            default:
                if x.release.year != y.release.year {
                    return (x.release.year ?? Int.min) > (y.release.year ?? Int.min)
                }
            }
            return a.offset < b.offset
        }.map(\.item)
    }

    static func rank(_ kind: AlbumKind) -> Int {
        switch kind {
        case .album: 0
        case .ep: 1
        case .single: 2
        }
    }
}

/// Сравнение названий и имён (те же правила, что у альбомов, раунд 3): для экранов и библиотеки.
public enum TitleMatching {
    /// Регистр, ё/е, лишние пробелы; «(Remastered 2009)» и «- 2017 Remaster» отброшены.
    public static func normalized(_ title: String) -> String {
        AlbumMatching.normalized(title)
    }

    /// Одно имя целиком или общее имя из списка («Radiohead» и «Radiohead & Thom Yorke»). nil — не совпадает.
    public static func sameArtist(_ a: String?, _ b: String?) -> Bool {
        AlbumMatching.artistsMatch(a, b)
    }
}
