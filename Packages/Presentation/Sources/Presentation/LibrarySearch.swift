import Foundation
import Core
import Library
import Sourcing

/// Исполнитель библиотеки («Моё» → «Исполнители»): имя из списка исполнителей трека (или из строки, поделённой на
/// имена), сколько у него треков и обложка последнего добавленного.
public struct LibraryArtist: Equatable, Hashable, Identifiable, Sendable {
    public var name: String
    /// Канал YouTube Music, если известен хотя бы у одного трека: страница откроется сразу, без поиска по имени.
    public var browseID: String?
    public var trackCount: Int
    public var coverSHA256: String?

    public init(name: String, browseID: String?, trackCount: Int, coverSHA256: String?) {
        self.name = name
        self.browseID = browseID
        self.trackCount = trackCount
        self.coverSHA256 = coverSHA256
    }

    public var id: String { LibrarySearch.normalized(name) }

    public var credit: ArtistCredit { ArtistCredit(name: name, browseID: browseID) }
}

/// Найденное в библиотеке, по группам «Треки», «Альбомы», «Исполнители», «Плейлисты».
public struct LibrarySearchResults: Equatable, Sendable {
    public var tracks: [LibraryTrack]
    public var albums: [LibraryAlbum]
    public var artists: [LibraryArtist]
    public var playlists: [PlaylistSummary]

    public static let empty = LibrarySearchResults(tracks: [], albums: [], artists: [], playlists: [])

    public init(tracks: [LibraryTrack], albums: [LibraryAlbum], artists: [LibraryArtist], playlists: [PlaylistSummary]) {
        self.tracks = tracks
        self.albums = albums
        self.artists = artists
        self.playlists = playlists
    }

    public var isEmpty: Bool { tracks.isEmpty && albums.isEmpty && artists.isEmpty && playlists.isEmpty }
}

/// Поиск в «Моё» (план 03, G7): треки, альбомы и исполнители — из FTS5 библиотеки (`LibraryStore.search`),
/// плейлисты — по названию; группы собираются из уже загруженных списков, без второго чтения базы.
public enum LibrarySearch {
    /// Исполнители библиотеки по алфавиту: каждый из списка исполнителей трека; без списка — строка, поделённая на
    /// имена. Одно имя в разном регистре — один исполнитель. tracks — новые сверху (как у `LibraryStore`).
    public static func artists(in tracks: [LibraryTrack]) -> [LibraryArtist] {
        var byKey: [String: LibraryArtist] = [:]
        var order: [String] = []
        for track in tracks {
            for credit in ArtistCredit.choices(artist: track.artistName, credits: track.artists) {
                let key = normalized(credit.name)
                guard !key.isEmpty else { continue }
                if var known = byKey[key] {
                    known.trackCount += 1
                    known.browseID = known.browseID ?? credit.browseID
                    known.coverSHA256 = known.coverSHA256 ?? track.coverSHA256
                    byKey[key] = known
                } else {
                    byKey[key] = LibraryArtist(name: credit.name, browseID: credit.browseID, trackCount: 1,
                                               coverSHA256: track.coverSHA256)
                    order.append(key)
                }
            }
        }
        return order.compactMap { byKey[$0] }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Группы по совпадениям FTS: треки — в порядке ранга; альбомы — альбомы треков, совпавших названием альбома;
    /// исполнители — те, чьё имя подходит под запрос, из треков, совпавших исполнителем; плейлисты — по названию.
    public static func results(query: String, matches: LibraryMatches, tracks: [LibraryTrack], albums: [LibraryAlbum],
                               artists: [LibraryArtist], playlists: [PlaylistSummary]) -> LibrarySearchResults {
        let words = words(query)
        guard !words.isEmpty else { return .empty }
        let byID = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let foundTracks = matches.tracks.compactMap { byID[$0] }

        var albumIDs: [String] = []
        for id in matches.albumTracks {
            guard let albumID = byID[id]?.albumID, !albumIDs.contains(albumID) else { continue }
            albumIDs.append(albumID)
        }
        let albumByID = Dictionary(albums.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let foundAlbums = albumIDs.compactMap { albumByID[$0] }

        var artistKeys: [String] = []
        for id in matches.artistTracks {
            guard let track = byID[id] else { continue }
            for credit in ArtistCredit.choices(artist: track.artistName, credits: track.artists) {
                let key = normalized(credit.name)
                guard fits(credit.name, words), !artistKeys.contains(key) else { continue }
                artistKeys.append(key)
            }
        }
        let artistByKey = Dictionary(artists.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let foundArtists = artistKeys.compactMap { artistByKey[$0] }

        let foundPlaylists = playlists.filter { fits($0.name, words) }
        return LibrarySearchResults(tracks: foundTracks, albums: foundAlbums, artists: foundArtists,
                                    playlists: foundPlaylists)
    }

    /// Как FTS видит текст: нижний регистр, ё → е, без диакритики (й → и, как `remove_diacritics 2`).
    public static func normalized(_ text: String) -> String {
        text.lowercased().replacingOccurrences(of: "ё", with: "е")
            .folding(options: .diacriticInsensitive, locale: nil)
    }

    /// Слова текста, как их режет unicode61: по не-буквам и не-цифрам.
    static func words(_ text: String) -> [String] {
        normalized(text).split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// Каждое слово запроса — начало какого-нибудь слова текста.
    static func fits(_ text: String, _ query: [String]) -> Bool {
        let own = words(text)
        return query.allSatisfy { word in own.contains { $0.hasPrefix(word) } }
    }
}

/// Строки из журнала (план 03) для прослушки и радио.
public enum JournalCandidates {
    /// Поток журнала строкой: «<provider>:<id>» → строка того источника, со снимком названия и обложки. Свой файл
    /// (import) потоком не включить — nil.
    public static func candidate(for stream: PlayedStream) -> Candidate? {
        guard let colon = stream.id.firstIndex(of: ":"),
              let provider = Provider(rawValue: String(stream.id[..<colon])), provider != .fileImport else { return nil }
        let providerID = String(stream.id[stream.id.index(after: colon)...])
        guard !providerID.isEmpty else { return nil }
        return Candidate(provider: provider, providerID: providerID, title: stream.title, artist: stream.artist,
                         album: stream.album, durationSeconds: stream.durationSeconds.map { Int($0.rounded()) },
                         thumbnailURL: stream.artworkURL)
    }
}
