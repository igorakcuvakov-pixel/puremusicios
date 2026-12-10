import Foundation
import GRDB
import Core

/// Строка «Песен» YouTube Music в сопоставлении с Яндексом: показать, прослушать, скачать.
public struct StoredCandidate: Codable, Equatable, Hashable, Sendable {
    public var provider: Provider
    public var providerID: String
    public var title: String
    public var artist: String?
    public var album: String?
    public var durationSeconds: Int?
    public var thumbnailURL: URL?
    public var albumBrowseID: String?

    public init(provider: Provider, providerID: String, title: String, artist: String?, album: String?,
                durationSeconds: Int?, thumbnailURL: URL?, albumBrowseID: String? = nil) {
        self.provider = provider
        self.providerID = providerID
        self.title = title
        self.artist = artist
        self.album = album
        self.durationSeconds = durationSeconds
        self.thumbnailURL = thumbnailURL
        self.albumBrowseID = albumBrowseID
    }

    /// "<provider>:<providerID>" — тот же ключ, что `Candidate.id`.
    public var sourceKey: String { "\(provider.rawValue):\(providerID)" }
}

/// new — ещё не искали; auto — нашлось само; review — «Проверь»; picked — выбрано на «Проверь»; not_found.
public enum YandexMatchState: String, Sendable, CaseIterable {
    case new, auto, review, picked
    case notFound = "not_found"
}

public struct YandexRow: Equatable, Identifiable, Sendable {
    public var track: YandexTrack
    public var state: YandexMatchState
    public var candidates: [StoredCandidate]
    public var chosen: StoredCandidate?

    public var id: String { track.id }
}

public struct SourceRef: Equatable, Hashable, Sendable {
    public var provider: Provider
    public var providerID: String

    public init(provider: Provider, providerID: String) {
        self.provider = provider
        self.providerID = providerID
    }
}

/// Неразложенное место найденного трека: куда, на какую позицию, с какой датой и что класть.
public struct YandexPlacement: Equatable, Sendable {
    public var list: String
    public var yandexID: String
    public var position: Int
    public var addedAt: Date?
    public var pending: PendingTrack
    /// Строка уже сохранена под другим ключом (SourceAliases, решает Presentation): кладётся тот трек.
    public var savedAs: SourceRef?
}

public struct YandexSummary: Equatable, Sendable {
    public var tracks = 0, liked = 0, playlists = 0
    public var waiting = 0, auto = 0, picked = 0, review = 0, notFound = 0
    public var albums = 0, artists = 0, dislikes = 0

    public init() {}

    public var hasImported: Bool { tracks > 0 }
}

extension PendingTrack {
    /// Ожидающая строка импорта: название, исполнители, альбом, длительность и обложка — из Яндекса, источник — выбранная
    /// строка YouTube. С ними трек и скачается (DownloadQueue пишет то, что в строке).
    public init(yandex track: YandexTrack, chosen: StoredCandidate) {
        self.init(provider: chosen.provider, providerID: chosen.providerID, title: track.displayTitle,
                  artistName: track.artistLine.isEmpty ? chosen.artist : track.artistLine,
                  albumTitle: track.albumTitle, durationMs: track.durationMs,
                  thumbnailURL: track.coverURL ?? chosen.thumbnailURL,
                  artists: track.artists.map { ArtistCredit(name: $0, browseID: nil) })
    }
}

/// Переезд из Яндекс Музыки (план 09): сопоставления (`yandex_track`), места в списках Яндекса (`yandex_entry`),
/// плейлисты (`yandex_playlist`), отметки (`yandex_mark`). Раскладка — через ожидающие строки плана 16.
extension LibraryStore {
    static let likedList = "liked"
    static let playlistPrefix = "playlist:"

    // MARK: - Запись

    /// Записать библиотеку: карточки (новые — 'new', известные не трогаются), места с датами, плейлисты, отметки.
    /// Повтор ничего не дублирует; сопоставления и флаг `placed` остаются.
    public func recordYandex(_ library: YandexLibrary, at date: Date = .now) throws {
        let stamp = Self.likeStamp(date)
        try db.write { db in
            for track in library.tracks {
                let artists = try Self.encodeJSON(track.artists)
                try db.execute(sql: """
                    INSERT OR IGNORE INTO yandex_track (yandex_id, album_id, title, version, artists, album_title, year,
                                                        duration_ms, cover_url, state, updated_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 'new', ?)
                    """, arguments: [track.id, track.albumID, track.title, track.version, artists, track.albumTitle,
                                     track.year, track.durationMs, track.coverURL?.absoluteString, stamp])
            }
            for (index, ref) in library.liked.enumerated() {
                try Self.addYandexEntry(db, list: Self.likedList, ref: ref, position: index)
            }
            for playlist in library.playlists {
                try db.execute(sql: """
                    INSERT INTO yandex_playlist (key, title, owned) VALUES (?, ?, ?)
                    ON CONFLICT(key) DO UPDATE SET title = excluded.title
                    """, arguments: [playlist.ref.key, playlist.ref.title, playlist.ref.isOwn])
                for (index, ref) in playlist.items.enumerated() {
                    try Self.addYandexEntry(db, list: Self.playlistPrefix + playlist.ref.key, ref: ref, position: index)
                }
            }
            for mark in library.marks {
                try db.execute(sql: """
                    INSERT OR REPLACE INTO yandex_mark (kind, yandex_id, title, artist, cover_url, at)
                    VALUES (?, ?, ?, ?, ?, ?)
                    """, arguments: [mark.kind.rawValue, mark.yandexID, mark.title, mark.artist,
                                     mark.coverURL?.absoluteString, mark.at.map(Self.likeStamp)])
            }
        }
    }

    /// Итог поиска или выбор пользователя. chosen — строка, которой трек будет в библиотеке (auto/picked).
    public func setYandexMatch(id: String, state: YandexMatchState, candidates: [StoredCandidate],
                               chosen: StoredCandidate?, at date: Date = .now) throws {
        var stored = candidates
        if let chosen, !stored.contains(chosen) { stored.insert(chosen, at: 0) }
        let json = try Self.encodeJSON(stored)
        try db.write { db in
            try db.execute(sql: """
                UPDATE yandex_track SET state = ?, provider = ?, provider_id = ?, candidates = ?, updated_at = ?
                WHERE yandex_id = ?
                """, arguments: [state.rawValue, chosen?.provider.rawValue, chosen?.providerID, json,
                                 Self.likeStamp(date), id])
        }
    }

    /// «Искать снова»: «не найдено» → снова 'new'.
    public func resetYandexNotFound(at date: Date = .now) throws {
        try db.write { db in
            try db.execute(sql: """
                UPDATE yandex_track SET state = 'new', candidates = NULL, updated_at = ? WHERE state = 'not_found'
                """, arguments: [Self.likeStamp(date)])
        }
    }

    // MARK: - Чтение

    /// Треки в состоянии: сначала по порядку «Мне нравится», затем остальные в порядке записи.
    public func yandexRows(_ state: YandexMatchState) throws -> [YandexRow] {
        try db.read { db in
            try Row.fetchAll(db, sql: """
                SELECT * FROM yandex_track t WHERE state = ?
                ORDER BY COALESCE((SELECT position FROM yandex_entry e WHERE e.yandex_id = t.yandex_id AND e.list = 'liked'),
                                  1000000000), t.rowid
                """, arguments: [state.rawValue]).map(Self.decodeYandex)
        }
    }

    /// Карточка Яндекса, с которой сопоставлена строка источника (план 09: `yandex_track.provider/provider_id`) —
    /// так задача YouTube узнаёт «свой» трек Яндекса без поиска. nil — сопоставления нет.
    public func yandexTrack(mappedTo provider: Provider, providerID: String) throws -> YandexTrack? {
        try db.read { db in
            try Row.fetchOne(db, sql: """
                SELECT * FROM yandex_track WHERE provider = ? AND provider_id = ? AND state IN ('auto', 'picked')
                ORDER BY rowid LIMIT 1
                """, arguments: [provider.rawValue, providerID]).map { try Self.decodeYandex($0).track }
        }
    }

    /// Места найденных треков, ещё не разложенные.
    public func yandexPlacements() throws -> [YandexPlacement] {
        try db.read { db in
            try Row.fetchAll(db, sql: """
                SELECT e.list, e.position, e.added_at, t.*
                FROM yandex_entry e JOIN yandex_track t ON t.yandex_id = e.yandex_id
                WHERE e.placed = 0 AND t.state IN ('auto', 'picked')
                ORDER BY e.list, e.position
                """).compactMap { row in
                let yandex = try Self.decodeYandex(row)
                guard let chosen = yandex.chosen else { return nil }
                let added: String? = row["added_at"]
                return YandexPlacement(list: row["list"], yandexID: yandex.track.id, position: row["position"],
                                       addedAt: added.flatMap(Self.parseStamp),
                                       pending: PendingTrack(yandex: yandex.track, chosen: chosen), savedAs: nil)
            }
        }
    }

    public func yandexSummary() throws -> YandexSummary {
        try db.read { db in
            var summary = YandexSummary()
            summary.tracks = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM yandex_track") ?? 0
            summary.liked = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM yandex_entry WHERE list = 'liked'") ?? 0
            summary.playlists = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM yandex_playlist") ?? 0
            for row in try Row.fetchAll(db, sql: "SELECT state, COUNT(*) AS n FROM yandex_track GROUP BY state") {
                let state: String = row["state"]
                let n: Int = row["n"]
                switch YandexMatchState(rawValue: state) {
                case .new?: summary.waiting = n
                case .auto?: summary.auto = n
                case .picked?: summary.picked = n
                case .review?: summary.review = n
                case .notFound?: summary.notFound = n
                case nil: break
                }
            }
            for row in try Row.fetchAll(db, sql: "SELECT kind, COUNT(*) AS n FROM yandex_mark GROUP BY kind") {
                let kind: String = row["kind"]
                let n: Int = row["n"]
                switch YandexMark.Kind(rawValue: kind) {
                case .album?: summary.albums = n
                case .artist?: summary.artists = n
                case .dislike?: summary.dislikes = n
                case nil: break
                }
            }
            return summary
        }
    }

    /// Отметки вида, свежие первыми.
    public func yandexMarks(_ kind: YandexMark.Kind) throws -> [YandexMark] {
        try db.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM yandex_mark WHERE kind = ? ORDER BY at DESC, rowid",
                             arguments: [kind.rawValue]).map { row in
                let cover: String? = row["cover_url"]
                let at: String? = row["at"]
                return YandexMark(kind: kind, yandexID: row["yandex_id"], title: row["title"], artist: row["artist"],
                                  coverURL: cover.flatMap { URL(string: $0) }, at: at.flatMap(Self.parseStamp))
            }
        }
    }

    // MARK: - Раскладка

    /// Разложить одним проходом: лайк — с датой Яндекса, плейлист — на позицию Яндекса + 1 в своём плейлисте (первый
    /// раз создаётся с тем же названием). Скачанная строка кладётся как есть, нескачанная — ожидающей с задачей
    /// очереди. Место помечается разложенным и больше не трогается (решение 5). Возвращает, сколько мест разложено.
    @discardableResult
    public func placeYandex(_ placements: [YandexPlacement], at date: Date = .now) throws -> Int {
        let stamp = Self.likeStamp(date)
        return try db.write { db in
            var placed = 0
            for item in placements {
                defer {
                    try? db.execute(sql: "UPDATE yandex_entry SET placed = 1 WHERE list = ? AND yandex_id = ?",
                                    arguments: [item.list, item.yandexID])
                }
                guard let target = try Self.importTarget(db, list: item.list, stamp: stamp) else { continue }
                let source = item.pending
                let trackID: String
                var isPending = false
                if let alias = item.savedAs,
                   let saved = try Self.savedTrackID(db, provider: alias.provider, providerID: alias.providerID) {
                    trackID = saved
                } else if let saved = try Self.savedTrackID(db, provider: source.provider, providerID: source.providerID) {
                    trackID = saved
                } else if let waiting = try Self.pendingID(db, provider: source.provider, providerID: source.providerID) {
                    (trackID, isPending) = (waiting, true)
                } else {
                    (trackID, isPending) = (try Self.insertPending(db, source, stamp: stamp), true)
                }
                switch target {
                case .liked:
                    _ = try Self.put(db, trackID: trackID, in: .liked, stamp: Self.likeStamp(item.addedAt ?? date))
                case .playlist(let id):
                    try db.execute(sql: """
                        INSERT OR IGNORE INTO playlist_item (playlist_id, track_id, position) VALUES (?, ?, ?)
                        """, arguments: [id, trackID, Double(item.position + 1)])
                }
                if isPending {
                    try Self.insertDownloadJob(db, provider: source.provider, providerID: source.providerID,
                                               trackID: trackID, intent: "yandex", stamp: stamp)
                }
                placed += 1
            }
            return placed
        }
    }

    // MARK: - SQL

    static func addYandexEntry(_ db: Database, list: String, ref: YandexTrackRef, position: Int) throws {
        try db.execute(sql: """
            INSERT INTO yandex_entry (list, yandex_id, position, added_at) VALUES (?, ?, ?, ?)
            ON CONFLICT(list, yandex_id) DO UPDATE SET position = excluded.position, added_at = excluded.added_at
            """, arguments: [list, ref.id, position, ref.addedAt.map(likeStamp)])
    }

    /// 'liked' → «Мне нравится»; плейлист Яндекса → свой (создаётся в первый раз); удалённый пользователем — nil.
    static func importTarget(_ db: Database, list: String, stamp: String) throws -> Placement? {
        if list == likedList { return .liked }
        let key = String(list.dropFirst(playlistPrefix.count))
        guard let row = try Row.fetchOne(db, sql: "SELECT title, playlist_id FROM yandex_playlist WHERE key = ?",
                                         arguments: [key]) else { return nil }
        if let id: String = row["playlist_id"] {
            let alive = try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM playlist WHERE id = ?)",
                                          arguments: [id]) ?? false
            return alive ? .playlist(id) : nil
        }
        let id = newID()
        let title: String = row["title"]
        try db.execute(sql: "INSERT INTO playlist (id, name, created_at) VALUES (?, ?, ?)", arguments: [id, title, stamp])
        try db.execute(sql: "UPDATE yandex_playlist SET playlist_id = ? WHERE key = ?", arguments: [id, key])
        return .playlist(id)
    }

    static func decodeYandex(_ row: Row) throws -> YandexRow {
        let cover: String? = row["cover_url"]
        let track = YandexTrack(id: row["yandex_id"], albumID: row["album_id"], title: row["title"],
                                version: row["version"], artists: try decodeJSON([String].self, row["artists"]) ?? [],
                                albumTitle: row["album_title"], year: row["year"], durationMs: row["duration_ms"],
                                coverURL: cover.flatMap { URL(string: $0) })
        let candidates = try decodeJSON([StoredCandidate].self, row["candidates"]) ?? []
        let provider: String? = row["provider"]
        let providerID: String? = row["provider_id"]
        let state: YandexMatchState = try decode(row["state"])
        return YandexRow(track: track, state: state, candidates: candidates,
                         chosen: candidates.first { $0.provider.rawValue == provider && $0.providerID == providerID })
    }

    static func encodeJSON<T: Encodable>(_ value: T) throws -> String {
        String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
    }

    static func decodeJSON<T: Decodable>(_ type: T.Type, _ text: String?) throws -> T? {
        guard let text else { return nil }
        return try JSONDecoder().decode(type, from: Data(text.utf8))
    }

    /// Обратное `likeStamp`.
    static func parseStamp(_ text: String) -> Date? {
        try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }
}
