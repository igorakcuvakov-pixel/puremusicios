import Foundation
import Core

/// Новый трек: всё, кроме файла версии.
public struct NewTrack: Equatable, Sendable {
    public var title: String
    public var artistName: String?
    public var albumTitle: String?
    public var durationMs: Int
    public var passport: Passport
    public var cover: CoverRecord?
    /// Альбом YouTube Music (MPREb_…) и год альбома, если известны: пишутся в альбом, если там их ещё нет.
    public var albumBrowseID: String?
    public var albumYear: Int?
    /// Исполнители по отдельности (план 16); пусто — неизвестно, в базе NULL.
    public var artists: [ArtistCredit]
    /// План 26: вид по авто-правилу при сохранении (`PodcastRule`); ручного выбора у нового трека нет.
    public var kind: TrackKind

    public init(title: String, artistName: String?, albumTitle: String?, durationMs: Int, passport: Passport,
                cover: CoverRecord?, albumBrowseID: String? = nil, albumYear: Int? = nil,
                artists: [ArtistCredit] = [], kind: TrackKind = .music) {
        self.title = title
        self.artistName = artistName
        self.albumTitle = albumTitle
        self.durationMs = durationMs
        self.passport = passport
        self.cover = cover
        self.albumBrowseID = albumBrowseID
        self.albumYear = albumYear
        self.artists = artists
        self.kind = kind
    }
}

/// Упакованный файл версии. temporaryURL — "Music/<id>.tmp.<ext>" от Packer (outputBase = Music/<id>).
public struct PackedVersion: Equatable, Sendable {
    public var id: String
    public var temporaryURL: URL
    public var codec: Codec
    public var kbps: Int
    public var mode: PackMode
    public var step: QualityStep
    public var sizeBytes: Int64
    public var loudnessLUFS: Double?
    public var peakDB: Double
    public var gainDB: Double

    public init(id: String, temporaryURL: URL, codec: Codec, kbps: Int, mode: PackMode, step: QualityStep,
                sizeBytes: Int64, loudnessLUFS: Double?, peakDB: Double, gainDB: Double) {
        self.id = id
        self.temporaryURL = temporaryURL
        self.codec = codec
        self.kbps = kbps
        self.mode = mode
        self.step = step
        self.sizeBytes = sizeBytes
        self.loudnessLUFS = loudnessLUFS
        self.peakDB = peakDB
        self.gainDB = gainDB
    }
}

/// Трек для экрана «Моё» и плеера: трек + текущая версия + паспорт + артист, альбом, обложка.
public struct LibraryTrack: Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var artistName: String?
    public var albumTitle: String?
    public var durationMs: Int
    public var gainDB: Double
    public var createdAt: String
    public var provider: Provider
    public var providerID: String
    public var fileRelativePath: String
    public var codec: Codec
    public var kbps: Int
    public var sizeBytes: Int64
    public var coverSHA256: String?
    public var coverTintHex: String?
    /// Альбом библиотеки (album.id), если трек в альбоме.
    public var albumID: String?
    /// Пик файла по сэмплам, dBFS (до громкости трека); nil — не измерен. Запас по пику для эквалайзера.
    public var peakDB: Double?
    /// Исполнители по отдельности (план 16); пусто — неизвестно: меню делит `artistName`.
    public var artists: [ArtistCredit]
    /// План 26: музыка или подкаст.
    public var kind: TrackKind
    /// Вид выбрал пользователь («Перевести в подкасты» / «Вернуть в музыку»): авто-правило его не трогает.
    /// Позиция и «прослушано» — отдельно (`PodcastState`): их запись раз в 10 с не перечитывает всю библиотеку.
    public var kindManual: Bool

    public init(id: String, title: String, artistName: String?, albumTitle: String?, durationMs: Int, gainDB: Double,
                createdAt: String, provider: Provider, providerID: String, fileRelativePath: String, codec: Codec,
                kbps: Int, sizeBytes: Int64, coverSHA256: String?, coverTintHex: String?, albumID: String? = nil,
                peakDB: Double? = nil, artists: [ArtistCredit] = [], kind: TrackKind = .music,
                kindManual: Bool = false) {
        self.id = id
        self.title = title
        self.artistName = artistName
        self.albumTitle = albumTitle
        self.durationMs = durationMs
        self.gainDB = gainDB
        self.createdAt = createdAt
        self.provider = provider
        self.providerID = providerID
        self.fileRelativePath = fileRelativePath
        self.codec = codec
        self.kbps = kbps
        self.sizeBytes = sizeBytes
        self.coverSHA256 = coverSHA256
        self.coverTintHex = coverTintHex
        self.albumID = albumID
        self.peakDB = peakDB
        self.artists = artists
        self.kind = kind
        self.kindManual = kindManual
    }

    /// "<provider>:<providerID>" — совпадает с Candidate.id (Sourcing).
    public var sourceKey: String { "\(provider.rawValue):\(providerID)" }

    public var isPodcast: Bool { kind == .podcast }
}

/// Альбом библиотеки для «Моё» → «Альбомы»: только альбомы, в которых есть скачанные треки.
public struct LibraryAlbum: Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var artistName: String?
    public var year: Int?
    /// Альбом YouTube Music (MPREb_…), если известен.
    public var browseID: String?
    public var coverSHA256: String?
    public var coverTintHex: String?
    public var trackCount: Int
    public var totalDurationMs: Int
    /// Когда добавлен последний трек альбома (ISO-8601 UTC): по нему «новые сверху».
    public var lastAddedAt: String

    public init(id: String, title: String, artistName: String?, year: Int?, browseID: String?, coverSHA256: String?,
                coverTintHex: String?, trackCount: Int, totalDurationMs: Int, lastAddedAt: String) {
        self.id = id
        self.title = title
        self.artistName = artistName
        self.year = year
        self.browseID = browseID
        self.coverSHA256 = coverSHA256
        self.coverTintHex = coverTintHex
        self.trackCount = trackCount
        self.totalDurationMs = totalDurationMs
        self.lastAddedAt = lastAddedAt
    }
}

/// Всё о треке для листа «Информация»: трек, паспорт источника, текущая версия файла, громкость.
public struct TrackDetails: Equatable, Sendable {
    public var id: String
    public var title: String
    public var artistName: String?
    public var albumTitle: String?
    /// Год трека, иначе год альбома.
    public var albumYear: Int?
    public var durationMs: Int
    public var provider: Provider
    public var providerID: String
    /// Что было у источника (паспорт).
    public var source: SourceInfo
    public var fetchedAt: String
    /// Что лежит на iPhone (текущая версия).
    public var codec: Codec
    public var kbps: Int
    public var mode: PackMode
    public var sizeBytes: Int64
    public var fileRelativePath: String
    public var loudnessLUFS: Double?
    public var peakDB: Double?
    public var gainDB: Double
    public var createdAt: String
    /// Исполнители по отдельности (план 16); пусто — неизвестно.
    public var artists: [ArtistCredit]
    /// Поля поправлены руками (`LibraryStore.editTrack`): есть «Вернуть исходные данные».
    public var isEdited: Bool

    public init(id: String, title: String, artistName: String?, albumTitle: String?, albumYear: Int?, durationMs: Int,
                provider: Provider, providerID: String, source: SourceInfo, fetchedAt: String, codec: Codec, kbps: Int,
                mode: PackMode, sizeBytes: Int64, fileRelativePath: String, loudnessLUFS: Double?, peakDB: Double?,
                gainDB: Double, createdAt: String, artists: [ArtistCredit] = [], isEdited: Bool = false) {
        self.id = id
        self.title = title
        self.artistName = artistName
        self.albumTitle = albumTitle
        self.albumYear = albumYear
        self.durationMs = durationMs
        self.provider = provider
        self.providerID = providerID
        self.source = source
        self.fetchedAt = fetchedAt
        self.codec = codec
        self.kbps = kbps
        self.mode = mode
        self.sizeBytes = sizeBytes
        self.fileRelativePath = fileRelativePath
        self.loudnessLUFS = loudnessLUFS
        self.peakDB = peakDB
        self.gainDB = gainDB
        self.createdAt = createdAt
        self.artists = artists
        self.isEdited = isEdited
    }
}

public enum LibraryError: Error, Equatable, Sendable {
    /// Файл не похож на "<id>.tmp.<ext>".
    case notTemporary(String)
    /// Финальное имя уже занято.
    case fileExists(String)
    /// Файл вне Documents: rel_path не построить.
    case outsideDocuments(String)
    /// В строке базы значение, которого нет в перечислении.
    case corruptRow(String)
    /// Трека с таким id в библиотеке нет.
    case trackNotFound(String)
    /// Плейлиста с таким id нет (удалили, пока был открыт лист).
    case playlistNotFound(String)
    /// Альбома с таким id нет (план 04: обложка «на весь альбом»).
    case albumNotFound(String)
    /// У плейлиста пустое имя.
    case emptyPlaylistName
    /// Перепаковка (план 07): текущая версия трека уже не та, что была в плане (заменили или удалили трек).
    case versionChanged(String)
    /// «Скачать из другого источника…»: этот источник («youtube:abc») уже у другого трека библиотеки.
    case sourceTaken(String)
    /// Правка трека руками: пустое название.
    case emptyTitle
}
