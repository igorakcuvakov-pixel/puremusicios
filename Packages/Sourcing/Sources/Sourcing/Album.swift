import Foundation

/// Вид релиза YouTube Music: «Альбом», «Сингл», «EP».
public enum AlbumKind: String, Sendable {
    case album, single, ep

    /// По подписи из ответа (hl=ru; английская — на всякий случай). Незнакомая подпись → nil.
    init?(label: String) {
        switch label.lowercased() {
        case "альбом", "album": self = .album
        case "сингл", "single": self = .single
        case "ep", "мини-альбом": self = .ep
        default: return nil
        }
    }
}

/// Ссылка на альбом YouTube Music (из поиска, подсказок или страницы альбома).
public struct AlbumRef: Equatable, Hashable, Sendable, Identifiable {
    /// MPREb_…
    public var browseID: String
    public var title: String
    public var artist: String?
    public var year: Int?
    public var kind: AlbumKind
    /// Миниатюра 544 px.
    public var thumbnailURL: URL?

    public var id: String { browseID }

    public init(browseID: String, title: String, artist: String?, year: Int?, kind: AlbumKind, thumbnailURL: URL?) {
        self.browseID = browseID
        self.title = title
        self.artist = artist
        self.year = year
        self.kind = kind
        self.thumbnailURL = thumbnailURL
    }
}

/// Трек треклиста альбома.
public struct AlbumTrack: Equatable, Sendable, Identifiable {
    /// Номер в треклисте, с 1.
    public var number: Int
    public var title: String
    /// Свой артист трека (сборники: колонка артиста у строки треклиста); nil — артист альбома.
    public var artist: String?
    public var durationSeconds: Int?
    /// Что качать. nil — «нет на YouTube».
    public var candidate: Candidate?
    /// true — трека у альбома нет (серый), кандидат найден поиском (правило 2).
    public var matchedBySearch: Bool
    /// Прослушивания на YouTube Music — колонка строки треклиста («20 млн прослушиваний»), с тем же округлением,
    /// что в ответе; nil — источник не сказал.
    public var plays: Int?

    public var id: Int { number }

    public init(number: Int, title: String, artist: String? = nil, durationSeconds: Int?, candidate: Candidate?,
                matchedBySearch: Bool, plays: Int? = nil) {
        self.number = number
        self.title = title
        self.artist = artist
        self.durationSeconds = durationSeconds
        self.candidate = candidate
        self.matchedBySearch = matchedBySearch
        self.plays = plays
    }
}

/// Страница альбома. Кандидаты треков: альбом, обложка 1200 px и albumBrowseID — от альбома, чтобы скачанные треки
/// легли одним альбомом с одной обложкой; артист — свой у трека сборника, иначе артист альбома.
public struct AlbumDetails: Equatable, Sendable {
    public var ref: AlbumRef
    /// nil — YouTube Music артиста не назвал.
    public var artist: String?
    public var year: Int?
    public var trackCount: Int
    /// Сумма длительностей треклиста; nil, если хоть у одного трека её нет.
    public var totalSeconds: Int?
    /// Обложка 1200 px.
    public var coverURL: URL?
    public var tracks: [AlbumTrack]
    /// Канал исполнителя (UC…) из шапки альбома, если есть: имя исполнителя ведёт на его страницу.
    public var artistBrowseID: String?

    public init(ref: AlbumRef, artist: String?, year: Int?, trackCount: Int, totalSeconds: Int?, coverURL: URL?,
                tracks: [AlbumTrack], artistBrowseID: String? = nil) {
        self.ref = ref
        self.artist = artist
        self.year = year
        self.trackCount = trackCount
        self.totalSeconds = totalSeconds
        self.coverURL = coverURL
        self.tracks = tracks
        self.artistBrowseID = artistBrowseID
    }
}

/// Альбомы источника.
public protocol AlbumSource: Sendable {
    /// Альбом по артисту и названию: совпадают нормализованные название и артист, при равенстве «Альбом» раньше
    /// «Сингла»/«EP». Нет совпадения или артист неизвестен → nil («Альбом не найден на YouTube Music»).
    func findAlbum(artist: String?, title: String) async throws -> AlbumRef?
    /// Страница альбома с кандидатом под каждый трек (серые треки ищутся поиском «Песни», правило 2).
    func album(browseID: String) async throws -> AlbumDetails
}
