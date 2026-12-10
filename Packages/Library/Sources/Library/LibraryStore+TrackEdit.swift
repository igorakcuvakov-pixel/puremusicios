import Foundation
import GRDB
import Core

/// Поля трека, которые правятся руками («Информация» → «Изменить»): название, исполнитель (строкой и по отдельности),
/// альбом, год. Тот же вид — у того, что говорит источник (`TrackEditState.source`).
public struct TrackIdentity: Equatable, Hashable, Sendable {
    public var title: String
    /// Строка исполнителя, как её показывают («A, B»); nil — неизвестен.
    public var artist: String?
    /// Исполнители по отдельности (канал YouTube Music, если известен); пусто — меню делит строку (план 16).
    public var artists: [ArtistCredit]
    public var album: String?
    /// Год трека; если своего нет — год альбома.
    public var year: Int?

    public init(title: String, artist: String?, artists: [ArtistCredit] = [], album: String?, year: Int?) {
        self.title = title
        self.artist = artist
        self.artists = artists
        self.album = album
        self.year = year
    }

    /// Без пробелов по краям: пустая строка — nil, исполнители без имени выброшены, повторы имён — один раз.
    public var trimmed: TrackIdentity {
        func clean(_ text: String?) -> String? {
            let value = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return value.isEmpty ? nil : value
        }
        var seen = Set<String>()
        let credits = artists.compactMap { credit -> ArtistCredit? in
            guard let name = clean(credit.name), seen.insert(LibraryStore.searchText(name)).inserted else { return nil }
            return ArtistCredit(name: name, browseID: clean(credit.browseID))
        }
        let line = clean(artist) ?? (credits.isEmpty ? nil : credits.map(\.name).joined(separator: ", "))
        return TrackIdentity(title: clean(title) ?? "", artist: line, artists: credits, album: clean(album), year: year)
    }

    /// То же, что видно на экранах: поля равны, исполнители — те же, как их делит меню (список трека или строка,
    /// поделённая на имена: «A, B» без списка = список [A, B]).
    public func sameAs(_ other: TrackIdentity) -> Bool {
        title == other.title && artist == other.artist && album == other.album && year == other.year
            && ArtistCredit.choices(artist: artist, credits: artists)
                == ArtistCredit.choices(artist: other.artist, credits: other.artists)
    }
}

/// Лист «Информация» → «Изменить»: что сейчас у трека и, если он правлен руками, что последним сказал источник.
public struct TrackEditState: Equatable, Sendable {
    public var trackID: String
    /// Что показывают все экраны сейчас (правка, если она есть).
    public var current: TrackIdentity
    /// Альбом библиотеки, в котором трек (album.id).
    public var albumID: String?
    /// Год этого альбома: пустое поле «Год» — он.
    public var albumYear: Int?
    /// Что последним сказал источник (загрузка, распознавание, перекачка, копия); nil — трек не правлен руками.
    public var source: TrackIdentity?

    public init(trackID: String, current: TrackIdentity, albumID: String?, albumYear: Int? = nil,
                source: TrackIdentity?) {
        self.trackID = trackID
        self.current = current
        self.albumID = albumID
        self.albumYear = albumYear
        self.source = source
    }

    public var isEdited: Bool { source != nil }
}

/// Правка трека руками — переопределение поверх источника (v16, `track_edit`).
///
/// Пока правка есть, живые столбцы трека (track.title, artist_id, album_id, year, artists, track_fts) держат значения
/// пользователя. Автоматические записи — распознавание (`applyMetadata`), перекачка и переезд из Яндекса
/// (`settlePending` → `settleRestored`), импорт копии — идут в слой источника (`underEdit`): правка остаётся, а
/// «Вернуть исходные данные» (`restoreSourceMetadata`) ставит то, что источник сказал последним. Замена звука
/// («Скачать из другого источника…», `replaceAudio`) и новые сохранения поля готового трека не трогают вовсе.
extension LibraryStore {
    /// Что сейчас у трека и что говорит источник; нет трека (или он ещё ожидает) — nil.
    public func trackEditState(id: String) throws -> TrackEditState? {
        try db.read { db in
            guard try String.fetchOne(db, sql: "SELECT status FROM track WHERE id = ?", arguments: [id])
                    .map({ $0 != "pending" }) == true,
                  let live = try Self.liveIdentity(db, trackID: id) else { return nil }
            let edit = try Self.storedEdit(db, trackID: id)
            return TrackEditState(trackID: id, current: live.identity, albumID: live.albumID, albumYear: live.albumYear,
                                  source: edit?.source)
        }
    }

    /// Поля трека руками. Пустое название — `emptyTitle`; трека нет (или он ещё ожидает) — `trackNotFound`.
    /// albumID — альбом библиотеки из подсказки: трек ложится в него, если название то же. Нет года при том же
    /// альбоме — год альбома. respelling — имена, которые пользователь написал иначе только регистром или «ё»:
    /// исполнитель переименовывается во всей библиотеке (`respellArtists`). Правка, равная тому, что говорит источник
    /// (`TrackIdentity.sameAs`), — не правка: строка `track_edit` уходит. Одна транзакция; осиротевшие исполнитель,
    /// альбом и обложки — как у `applyMetadata`. Обложка трека не меняется: переезжает в новый альбом вместе с ним.
    public func editTrack(id: String, to identity: TrackIdentity, albumID: String? = nil, respelling: [String] = [],
                          now: Date = .now) throws {
        var wanted = identity.trimmed
        guard !wanted.title.isEmpty else { throw LibraryError.emptyTitle }
        let orphans = try db.write { db -> [String] in
            guard try String.fetchOne(db, sql: "SELECT status FROM track WHERE id = ?", arguments: [id])
                    .map({ $0 != "pending" }) == true,
                  try Self.liveIdentity(db, trackID: id) != nil else {
                throw LibraryError.trackNotFound(id)
            }
            try Self.respellArtists(db, respelling)
            guard let live = try Self.liveIdentity(db, trackID: id) else { throw LibraryError.trackNotFound(id) }
            if wanted.year == nil, wanted.album != nil, wanted.album == live.identity.album {
                wanted.year = live.albumYear
            }
            let existing = try Self.storedEdit(db, trackID: id)
            let source = existing?.source ?? live.identity
            let sourceBrowse = existing?.sourceAlbumBrowseID ?? live.albumBrowseID
            let refs: SettledRefs
            if wanted.sameAs(source) {
                try db.execute(sql: "DELETE FROM track_edit WHERE track_id = ?", arguments: [id])
                refs = try Self.writeIdentity(db, trackID: id, source, albumID: albumID, albumBrowseID: sourceBrowse)
            } else {
                try Self.saveEdit(db, trackID: id, StoredEdit(user: wanted, userAlbumID: albumID, source: source,
                                                              sourceAlbumBrowseID: sourceBrowse,
                                                              editedAt: now.timeIntervalSince1970))
                refs = try Self.writeIdentity(db, trackID: id, wanted, albumID: albumID)
            }
            return try Self.dropOrphans(db, refs)
        }
        removeCoverFiles(orphans, context: "edit \(id)")
    }

    /// «Вернуть исходные данные»: правка уходит, поля — что последним сказал источник. Правки нет — ничего.
    /// Трека нет — `trackNotFound`.
    public func restoreSourceMetadata(trackID: String) throws {
        let orphans = try db.write { db -> [String] in
            guard try String.fetchOne(db, sql: "SELECT id FROM track WHERE id = ?", arguments: [trackID]) != nil else {
                throw LibraryError.trackNotFound(trackID)
            }
            guard let edit = try Self.storedEdit(db, trackID: trackID) else { return [] }
            try db.execute(sql: "DELETE FROM track_edit WHERE track_id = ?", arguments: [trackID])
            let refs = try Self.writeIdentity(db, trackID: trackID, edit.source, albumBrowseID: edit.sourceAlbumBrowseID)
            return try Self.dropOrphans(db, refs)
        }
        removeCoverFiles(orphans, context: "restore \(trackID)")
    }

    // MARK: - Слой источника

    /// Строка `track_edit`.
    struct StoredEdit: Equatable {
        var user: TrackIdentity
        var userAlbumID: String?
        var source: TrackIdentity
        var sourceAlbumBrowseID: String?
        var editedAt: Double
    }

    /// Живые поля трека: что видят экраны. Год — свой, иначе альбома.
    struct LiveIdentity {
        var identity: TrackIdentity
        var albumID: String?
        var albumBrowseID: String?
        var albumYear: Int?
    }

    static func liveIdentity(_ db: Database, trackID: String) throws -> LiveIdentity? {
        guard let row = try Row.fetchOne(db, sql: """
            SELECT t.title, t.artists, COALESCE(t.year, al.year) AS year, a.name AS artist, t.album_id,
                   al.title AS album, al.browse_id, al.year AS album_year
            FROM track t LEFT JOIN artist a ON a.id = t.artist_id LEFT JOIN album al ON al.id = t.album_id
            WHERE t.id = ?
            """, arguments: [trackID]) else { return nil }
        return LiveIdentity(identity: TrackIdentity(title: row["title"], artist: row["artist"],
                                                    artists: artists(fromJSON: row["artists"]), album: row["album"],
                                                    year: row["year"]),
                            albumID: row["album_id"], albumBrowseID: row["browse_id"], albumYear: row["album_year"])
    }

    static func storedEdit(_ db: Database, trackID: String) throws -> StoredEdit? {
        try Row.fetchOne(db, sql: "SELECT * FROM track_edit WHERE track_id = ?", arguments: [trackID]).map { row in
            StoredEdit(user: TrackIdentity(title: row["title"], artist: row["artist"],
                                           artists: artists(fromJSON: row["artists"]), album: row["album"],
                                           year: row["year"]),
                       userAlbumID: row["album_id"],
                       source: TrackIdentity(title: row["source_title"], artist: row["source_artist"],
                                             artists: artists(fromJSON: row["source_artists"]),
                                             album: row["source_album"], year: row["source_year"]),
                       sourceAlbumBrowseID: row["source_album_browse_id"], editedAt: row["edited_at"])
        }
    }

    static func saveEdit(_ db: Database, trackID: String, _ edit: StoredEdit) throws {
        try db.execute(sql: """
            INSERT OR REPLACE INTO track_edit (track_id, title, artist, artists, album, album_id, year, source_title,
              source_artist, source_artists, source_album, source_album_browse_id, source_year, edited_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, arguments: [trackID, edit.user.title, edit.user.artist, artistsJSON(edit.user.artists), edit.user.album,
                             edit.userAlbumID, edit.user.year, edit.source.title, edit.source.artist,
                             artistsJSON(edit.source.artists), edit.source.album, edit.sourceAlbumBrowseID,
                             edit.source.year, edit.editedAt])
    }

    /// Автоматическая запись полей трека (распознавание, перекачка, копия). Правки нет — просто запись. Есть — запись
    /// ложится в слой источника: сначала на место ставится то, что говорил источник, потом запись, потом её итог
    /// запоминается как новое «исходное», и поверх снова ставится правка. Источник догнал правку (сказал ровно то же,
    /// что пользователь) — правка больше не нужна: строка `track_edit` уходит, «Изменено вручную» пропадает. Всё —
    /// в транзакции вызывающего: наблюдатели видят только итог. Возвращает строки на проверку сиротства (их
    /// `dropOrphans` — после всех записей).
    static func underEdit<T>(_ db: Database, trackID: String,
                             _ write: () throws -> T) throws -> (value: T, refs: SettledRefs) {
        guard var edit = try storedEdit(db, trackID: trackID) else { return (try write(), SettledRefs()) }
        var refs = try writeIdentity(db, trackID: trackID, edit.source, albumBrowseID: edit.sourceAlbumBrowseID)
        let value = try write()
        guard let fresh = try liveIdentity(db, trackID: trackID) else { return (value, refs) }
        if fresh.identity.sameAs(edit.user), edit.userAlbumID == nil || edit.userAlbumID == fresh.albumID {
            try db.execute(sql: "DELETE FROM track_edit WHERE track_id = ?", arguments: [trackID])
            return (value, refs)
        }
        edit.source = fresh.identity
        edit.sourceAlbumBrowseID = fresh.albumBrowseID
        try saveEdit(db, trackID: trackID, edit)
        refs.merge(try writeIdentity(db, trackID: trackID, edit.user, albumID: edit.userAlbumID))
        return (value, refs)
    }

    /// Ожидающий нёс правку (импорт копии): она переходит на скачанный трек, если у того своей нет, и встаёт на место.
    /// «Исходное» — то, что знала копия. Строка ожидающего уходит в любом случае.
    static func adoptEdit(_ db: Database, from pendingID: String, into trackID: String) throws -> SettledRefs {
        guard let edit = try storedEdit(db, trackID: pendingID) else { return SettledRefs() }
        try db.execute(sql: "DELETE FROM track_edit WHERE track_id = ?", arguments: [pendingID])
        guard try storedEdit(db, trackID: trackID) == nil else { return SettledRefs() }
        try saveEdit(db, trackID: trackID, edit)
        return try writeIdentity(db, trackID: trackID, edit.user, albumID: edit.userAlbumID)
    }

    /// Поставить поля трека: название, исполнитель (строка → `artist`, список → `track.artists`), альбом, год,
    /// `track_fts`; статус `ok` (у ожидающего — как был). Обложка остаётся той же, что была видна: новый альбом без
    /// своей обложки получает её, иначе она — своя у трека. albumID — выбранный альбом библиотеки (берётся, если
    /// название то же); тот же по названию альбом, что был, — с его browseID и годом. Возвращает прежние исполнителя,
    /// альбом и свою обложку трека — на проверку сиротства.
    static func writeIdentity(_ db: Database, trackID: String, _ identity: TrackIdentity, albumID hint: String? = nil,
                              albumBrowseID: String? = nil) throws -> SettledRefs {
        guard let old = try Row.fetchOne(db, sql: """
            SELECT t.artist_id, t.album_id, t.cover_id, al.cover_id AS album_cover, al.title AS album_title,
                   al.browse_id AS album_browse, al.year AS album_year
            FROM track t LEFT JOIN album al ON al.id = t.album_id WHERE t.id = ?
            """, arguments: [trackID]) else {
            throw LibraryError.trackNotFound(trackID)
        }
        let oldArtist: String? = old["artist_id"]
        let oldAlbum: String? = old["album_id"]
        let ownCover: String? = old["cover_id"]
        let albumCover: String? = old["album_cover"]
        let visibleCover = ownCover ?? albumCover
        let artistID = try identity.artist.map { try findOrCreateArtist(db, name: $0) }
        var albumID: String?
        if let title = identity.album {
            if let hint, try String.fetchOne(db, sql: "SELECT title FROM album WHERE id = ?", arguments: [hint]) == title {
                albumID = hint
                try db.execute(sql: "UPDATE album SET cover_id = COALESCE(cover_id, ?) WHERE id = ?",
                               arguments: [visibleCover, hint])
            } else {
                let sameTitle = (old["album_title"] as String?) == title
                let oldBrowse: String? = sameTitle ? old["album_browse"] : nil
                let oldYear: Int? = sameTitle ? old["album_year"] : nil
                albumID = try findOrCreateAlbum(db, title: title, artistID: artistID, coverID: visibleCover,
                                                browseID: albumBrowseID ?? oldBrowse, year: identity.year ?? oldYear)
            }
        }
        let newAlbumCover = try albumID.flatMap {
            try String.fetchOne(db, sql: "SELECT cover_id FROM album WHERE id = ?", arguments: [$0])
        }
        let trackCover = albumID != nil && newAlbumCover == visibleCover ? nil : visibleCover
        try db.execute(sql: """
            UPDATE track SET title = ?, artist_id = ?, album_id = ?, year = ?, cover_id = ?, artists = ?,
              status = CASE status WHEN 'pending' THEN 'pending' ELSE 'ok' END
            WHERE id = ?
            """, arguments: [identity.title, artistID, albumID, identity.year, trackCover,
                             artistsJSON(identity.artists), trackID])
        try db.execute(sql: "UPDATE track_fts SET title = ?, artist = ?, album = ? WHERE track_id = ?",
                       arguments: [searchText(identity.title), ftsArtist(identity.artist, credits: identity.artists),
                                   searchText(identity.album), trackID])
        return SettledRefs(artistIDs: [oldArtist], albumIDs: [oldAlbum], coverIDs: [ownCover])
    }

    // MARK: - Другое написание исполнителя

    /// Пользователь написал исполнителя иначе только регистром или «ё» («KINO» → «Kino»): это переименование во всей
    /// библиотеке — строки `artist` (и части составных «A, B»), списки исполнителей треков и правок (своих и
    /// «исходных»). sort_name и поиск не меняются: они без регистра и «ё».
    static func respellArtists(_ db: Database, _ names: [String]) throws {
        for raw in names {
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = searchText(name)
            guard !key.isEmpty else { continue }
            for row in try Row.fetchAll(db, sql: "SELECT id, name FROM artist") {
                let old: String = row["name"]
                let new = respelled(line: old, key: key, to: name)
                guard new != old else { continue }
                try db.execute(sql: "UPDATE artist SET name = ? WHERE id = ?", arguments: [new, row["id"] as String])
            }
            for row in try Row.fetchAll(db, sql: "SELECT id, artists FROM track WHERE artists IS NOT NULL") {
                let old = artists(fromJSON: row["artists"])
                let new = respelled(credits: old, key: key, to: name)
                guard new != old else { continue }
                try db.execute(sql: "UPDATE track SET artists = ? WHERE id = ?",
                               arguments: [artistsJSON(new), row["id"] as String])
            }
            for row in try Row.fetchAll(db, sql: """
                SELECT track_id, artist, artists, source_artist, source_artists FROM track_edit
                """) {
                let line: String? = row["artist"]
                let sourceLine: String? = row["source_artist"]
                let credits = artists(fromJSON: row["artists"])
                let sourceCredits = artists(fromJSON: row["source_artists"])
                let newLine = line.map { respelled(line: $0, key: key, to: name) }
                let newSourceLine = sourceLine.map { respelled(line: $0, key: key, to: name) }
                let newCredits = respelled(credits: credits, key: key, to: name)
                let newSourceCredits = respelled(credits: sourceCredits, key: key, to: name)
                guard newLine != line || newSourceLine != sourceLine || newCredits != credits
                        || newSourceCredits != sourceCredits else { continue }
                try db.execute(sql: """
                    UPDATE track_edit SET artist = ?, artists = ?, source_artist = ?, source_artists = ? WHERE track_id = ?
                    """, arguments: [newLine, artistsJSON(newCredits), newSourceLine, artistsJSON(newSourceCredits),
                                     row["track_id"] as String])
            }
        }
    }

    /// Строка исполнителей с новым написанием одного имени. Сначала строка целиком: имя с разделителем внутри
    /// («Simon & Garfunkel», «Tyler, the Creator», «Earth, Wind & Fire») — одно имя. Иначе — части между
    /// разделителями (как у `ArtistCredit.split`) с тем же ключом поиска; разделители остаются.
    static func respelled(line: String, key: String, to name: String) -> String {
        func part(_ text: Substring) -> String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed != name, searchText(trimmed) == key else { return String(text) }
            return String(text).replacingOccurrences(of: trimmed, with: name)
        }
        let whole = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if searchText(whole) == key { return part(line[...]) }
        let separators = #/,\s+|\s+(?:&|x|и|feat\.|ft\.)\s+/#.ignoresCase()
        var out = ""
        var start = line.startIndex
        for match in line.matches(of: separators) {
            out += part(line[start..<match.range.lowerBound]) + line[match.range]
            start = match.range.upperBound
        }
        return out + part(line[start...])
    }

    static func respelled(credits: [ArtistCredit], key: String, to name: String) -> [ArtistCredit] {
        credits.map { credit in
            guard credit.name != name, searchText(credit.name) == key else { return credit }
            return ArtistCredit(name: name, browseID: credit.browseID)
        }
    }

    /// `dropOrphans` по собранным строкам.
    static func dropOrphans(_ db: Database, _ refs: SettledRefs) throws -> [String] {
        try dropOrphans(db, artistIDs: refs.artistIDs, albumIDs: refs.albumIDs, coverIDs: refs.coverIDs)
    }
}

extension LibraryStore.SettledRefs {
    mutating func merge(_ other: LibraryStore.SettledRefs) {
        artistIDs += other.artistIDs
        albumIDs += other.albumIDs
        coverIDs += other.coverIDs
    }
}
