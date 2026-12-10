import Foundation
import GRDB
import Testing
import Core
@testable import Library

/// Правка трека руками (v16, `track_edit`): поля пользователя переживают каждую автоматическую запись — распознавание,
/// перекачку и переезд из Яндекса, замену звука, импорт копии; «Вернуть исходные данные» ставит то, что источник
/// сказал последним.
@Suite(.serialized, .cleansTemp)
struct TrackEditTests {
    struct Seen: Equatable {
        var title: String
        var artist: String?
        var album: String?
        var cover: String?
        var credits: [ArtistCredit]
    }

    static func seen(_ store: LibraryStore, _ id: String) throws -> Seen {
        try store.db.read { db in
            let row = try #require(try Row.fetchOne(db, sql: """
                SELECT t.title, t.artists, a.name AS artist, al.title AS album, c.sha256 AS sha FROM track t
                LEFT JOIN artist a ON a.id = t.artist_id LEFT JOIN album al ON al.id = t.album_id
                LEFT JOIN cover c ON c.id = COALESCE(t.cover_id, al.cover_id) WHERE t.id = ?
                """, arguments: [id]))
            return Seen(title: row["title"], artist: row["artist"], album: row["album"], cover: row["sha"],
                        credits: LibraryStore.artists(fromJSON: row["artists"]))
        }
    }

    static func fts(_ store: LibraryStore, _ id: String) throws -> [String?] {
        try store.db.read { db in
            let row = try #require(try Row.fetchOne(db, sql: "SELECT title, artist, album FROM track_fts WHERE track_id = ?",
                                                    arguments: [id]))
            return [row["title"], row["artist"], row["album"]]
        }
    }

    static func count(_ store: LibraryStore, _ sql: String, _ arguments: StatementArguments = []) throws -> Int {
        try store.db.read { try Int.fetchOne($0, sql: sql, arguments: arguments) ?? -1 }
    }

    /// Видео как его сохраняет загрузка: название ролика, канал, обложка у альбома «Группа крови».
    static func saved(_ store: LibraryStore, providerID: String = "yt-edit-1") throws -> String {
        let art = cover("e")
        try addCoverFiles(store, art)
        return try addTrack(store, title: "KINO - Gruppa krovi (Official Video)", artist: "KINO official",
                            album: "Группа крови", providerID: providerID, cover: art,
                            at: Date(timeIntervalSince1970: 1_700_000_000), albumBrowseID: "MPREb_gk", albumYear: 1988)
    }

    static let mine = TrackIdentity(title: "Группа крови", artist: "Кино",
                                    artists: [ArtistCredit(name: "Кино", browseID: "UCkino")],
                                    album: "Группа крови (ремастер)", year: 1988)

    // MARK: - Правка и возврат

    @Test func editSetsFieldsSearchCreditsAndKeepsTheCover() throws {
        let store = try backupStore("edit-set")
        let id = try Self.saved(store)
        let before = try Self.seen(store, id)

        try store.editTrack(id: id, to: Self.mine, now: Date(timeIntervalSince1970: 1_800_000_000))

        let after = try Self.seen(store, id)
        #expect(after.title == "Группа крови" && after.artist == "Кино" && after.album == "Группа крови (ремастер)")
        #expect(after.credits == [ArtistCredit(name: "Кино", browseID: "UCkino")])
        // Обложка та же: переехала на новый альбом, старый альбом без треков ушёл, файл на месте.
        #expect(after.cover == before.cover)
        #expect(try Self.count(store, "SELECT COUNT(*) FROM album WHERE title = 'Группа крови'") == 0)
        #expect(try Self.count(store, "SELECT COUNT(*) FROM artist WHERE name = 'KINO official'") == 0)
        #expect(FileManager.default.fileExists(atPath: store.paths.coverURL(sha256: cover("e").sha256)
            .path(percentEncoded: false)))
        // Поиск, «Информация», состояние формы.
        #expect(try Self.fts(store, id) == ["группа крови", "кино", "группа крови (ремастер)"])
        let details = try #require(try store.trackDetails(id: id))
        #expect(details.isEdited && details.artistName == "Кино" && details.albumYear == 1988)
        #expect(details.artists == [ArtistCredit(name: "Кино", browseID: "UCkino")])
        let state = try #require(try store.trackEditState(id: id))
        #expect(state.current == Self.mine)
        #expect(state.source == TrackIdentity(title: "KINO - Gruppa krovi (Official Video)", artist: "KINO official",
                                              artists: [], album: "Группа крови", year: 1988))
        // Списки видят правку.
        let track = try #require(try store.allTracks().first)
        #expect(track.title == "Группа крови" && track.artistName == "Кино" && track.albumTitle == "Группа крови (ремастер)")
    }

    @Test func restoreBringsBackTheSourceWithItsAlbumAndCover() throws {
        let store = try backupStore("edit-restore")
        let id = try Self.saved(store)
        let before = try Self.seen(store, id)
        try store.editTrack(id: id, to: Self.mine)

        try store.restoreSourceMetadata(trackID: id)

        #expect(try Self.seen(store, id) == before)
        #expect(try Self.count(store, "SELECT COUNT(*) FROM track_edit") == 0)
        #expect(try Self.fts(store, id) == ["kino - gruppa krovi (official video)", "kino official", "группа крови"])
        // Альбом источника — снова с его browseID и годом.
        let album = try #require(try store.albums().first)
        #expect(album.title == "Группа крови" && album.browseID == "MPREb_gk" && album.year == 1988)
        #expect(try store.trackDetails(id: id)?.isEdited == false)
        // Правки нет — «вернуть» ничего не делает.
        try store.restoreSourceMetadata(trackID: id)
        #expect(try Self.seen(store, id) == before)
    }

    @Test func editEqualToTheSourceIsNoEditAndBadInputIsRefused() throws {
        let store = try backupStore("edit-same")
        let id = try Self.saved(store)
        let source = try #require(try store.trackEditState(id: id)).current
        try store.editTrack(id: id, to: Self.mine)
        // Вернуть руками ровно исходное — правки нет.
        try store.editTrack(id: id, to: source)
        #expect(try Self.count(store, "SELECT COUNT(*) FROM track_edit") == 0)
        #expect(try store.trackEditState(id: id)?.isEdited == false)
        // Пробелы по краям не считаются правкой.
        var padded = source
        padded.title = "  " + source.title + " "
        try store.editTrack(id: id, to: padded)
        #expect(try Self.count(store, "SELECT COUNT(*) FROM track_edit") == 0)

        var empty = Self.mine
        empty.title = "   "
        #expect(throws: LibraryError.emptyTitle) { try store.editTrack(id: id, to: empty) }
        #expect(throws: LibraryError.trackNotFound("nope")) { try store.editTrack(id: "nope", to: Self.mine) }
        #expect(try store.trackEditState(id: "nope") == nil)
    }

    @Test func secondEditKeepsTheOriginalSource() throws {
        let store = try backupStore("edit-twice")
        let id = try Self.saved(store)
        let source = try #require(try store.trackEditState(id: id)).current
        try store.editTrack(id: id, to: Self.mine)
        var again = Self.mine
        again.title = "Группа крови (live)"
        again.album = nil
        try store.editTrack(id: id, to: again)
        let state = try #require(try store.trackEditState(id: id))
        #expect(state.current.title == "Группа крови (live)" && state.current.album == nil)
        #expect(state.source == source)
    }

    @Test func pickedLibraryAlbumIsJoinedEvenUnderAnotherArtist() throws {
        let store = try backupStore("edit-album")
        let id = try Self.saved(store)
        let other = try addTrack(store, title: "Кукушка", artist: "Виктор Цой", album: "Чёрный альбом",
                                 providerID: "yt-edit-2", at: Date(timeIntervalSince1970: 1_700_000_100))
        let albumID = try #require(try store.allTracks().first { $0.id == other }?.albumID)
        var identity = Self.mine
        identity.album = "Чёрный альбом"

        try store.editTrack(id: id, to: identity, albumID: albumID)

        #expect(try store.allTracks().first { $0.id == id }?.albumID == albumID)
        #expect(try store.albums().first { $0.id == albumID }?.trackCount == 2)
    }

    @Test func freeTextArtistMatchingALibraryArtistIsTheSameArtistRow() throws {
        let store = try backupStore("edit-artist")
        let id = try Self.saved(store)
        _ = try addTrack(store, title: "Кукушка", artist: "Кино", album: nil, providerID: "yt-edit-3",
                         at: Date(timeIntervalSince1970: 1_700_000_100))
        try store.editTrack(id: id, to: TrackIdentity(title: "Группа крови", artist: "кино", album: nil, year: nil))
        #expect(try Self.count(store, "SELECT COUNT(*) FROM artist WHERE sort_name = 'кино'") == 1)
        #expect(Set(try store.allTracks().map(\.artistName)) == ["Кино"])
    }

    // MARK: - Автоматические записи

    /// Распознавание (план 04) пишет поля — на экране правка, распознанное — в «исходном»; обложка распознавания
    /// (её правка не держит) — применяется.
    @Test func recognitionWritesUnderTheEdit() throws {
        let store = try backupStore("edit-recog")
        let id = try Self.saved(store)
        try store.editTrack(id: id, to: Self.mine)
        let art = cover("r")
        try addCoverFiles(store, art)

        try store.applyMetadata(trackID: id, MetadataEdit(title: "Gruppa Krovi", artistName: "Kino",
                                                          albumTitle: "Gruppa Krovi", year: 1988), cover: art)

        let now = try Self.seen(store, id)
        #expect(now.title == Self.mine.title && now.artist == "Кино" && now.album == Self.mine.album)
        #expect(now.credits == Self.mine.artists)
        #expect(try Self.fts(store, id) == ["группа крови", "кино", "группа крови (ремастер)"])
        let state = try #require(try store.trackEditState(id: id))
        #expect(state.source == TrackIdentity(title: "Gruppa Krovi", artist: "Kino", artists: [], album: "Gruppa Krovi",
                                              year: 1988))
        // Сомнительное распознавание правленный трек на проверку не ставит.
        try store.markNeedsReview(id)
        #expect(try store.tracksNeedingReview().isEmpty)

        try store.restoreSourceMetadata(trackID: id)
        let restored = try Self.seen(store, id)
        #expect(restored.title == "Gruppa Krovi" && restored.artist == "Kino" && restored.album == "Gruppa Krovi")
    }

    /// Ожидающий из переезда Яндекса лёг на уже скачанный правленный трек: имя Яндекса — в «исходное».
    @Test func yandexSettleIntoAnEditedTrackKeepsTheEdit() throws {
        let store = try backupStore("edit-yandex")
        let id = try Self.saved(store)
        try store.editTrack(id: id, to: Self.mine)
        let pending = PendingTrack(provider: .youtube, providerID: "yt-yandex-x", title: "Группа крови (Яндекс)",
                                   artistName: "КИНО", albumTitle: "Группа крови", durationMs: 200_000,
                                   thumbnailURL: nil)
        try store.place(pending, in: .liked, at: .now)
        try store.enqueueDownloadJob(provider: .youtube, providerID: "yt-yandex-x", intent: "yandex")

        #expect(try store.settlePending(provider: .youtube, providerID: "yt-yandex-x", into: id))

        let now = try Self.seen(store, id)
        #expect(now.title == Self.mine.title && now.artist == "Кино" && now.album == Self.mine.album)
        #expect(try store.allTracks().first { $0.id == id }.map { $0.artistName } == "Кино")
        #expect(try store.trackEditState(id: id)?.source?.title == "Группа крови (Яндекс)")
        #expect(try Self.count(store, "SELECT COUNT(*) FROM track WHERE status = 'pending'") == 0)
    }

    /// «Скачать из другого источника…»: звук и паспорт новые, поля — правка; «исходное» не меняется.
    @Test func replacedAudioKeepsTheEdit() throws {
        let store = try backupStore("edit-alt")
        let id = try Self.saved(store)
        try store.editTrack(id: id, to: Self.mine)
        let state = try store.trackEditState(id: id)
        let versionID = try #require(try store.audioReplaceTarget(trackID: id)).versionID
        let temporary = try makeTemporaryFile(store, name: "alt-v2", bytes: 2_000)
        let audio = ReplacementAudio(
            version: PackedVersion(id: "alt-v2", temporaryURL: temporary, codec: .opus, kbps: 160, mode: .encode,
                                   step: .transparent, sizeBytes: 2_000, loudnessLUFS: -7, peakDB: -0.2, gainDB: -6),
            passport: Passport(provider: .yandex, providerID: "555",
                               source: SourceInfo(codec: .mp3, container: .mp3, kbps: 320, lossless: false, sampleRate: 0),
                               fetchedAt: .now),
            durationMs: 201_000)

        let replaced = try store.replaceAudio(trackID: id, oldVersionID: versionID, with: audio)

        #expect(replaced.track.title == Self.mine.title && replaced.track.artistName == "Кино")
        #expect(try store.trackEditState(id: id) == state)
        #expect(try store.trackDetails(id: id)?.provider == .yandex)
    }

    @Test func deletingAnEditedTrackRemovesItsEdit() throws {
        let store = try backupStore("edit-delete")
        let id = try Self.saved(store)
        try store.editTrack(id: id, to: Self.mine)
        try store.deleteTrack(id: id)
        #expect(try Self.count(store, "SELECT COUNT(*) FROM track_edit") == 0)
        #expect(try Self.count(store, "SELECT COUNT(*) FROM track") == 0)
    }

    // MARK: - Резервная копия

    /// Копия «с обложками» в пустую библиотеку: правка и её «исходное» — на месте.
    @Test func backupRoundTripCarriesTheEdit() throws {
        let a = try backupStore("edit-bk-a")
        let id = try Self.saved(a)
        try a.editTrack(id: id, to: Self.mine)
        let folder = try LibraryExporter.export(store: a, level: .covers, into: TempFiles.url("edit-bk-out"))
        let b = try backupStore("edit-bk-b")
        let package = try BackupPackage.open(folder, scratch: TempFiles.url("edit-bk-scratch"))
        _ = try b.importBackup(package, mode: .merge)

        // Обложки — да, файлов — нет: трек ждёт перекачки, правка — у ожидающего.
        let pendingID = try #require(try b.db.read { try String.fetchOne($0, sql: "SELECT id FROM track WHERE status = 'pending'") })
        #expect(try Self.count(b, "SELECT COUNT(*) FROM track_edit WHERE track_id = ?", [pendingID]) == 1)
        // Скачалось: загрузка принесла своё, перекачка — что знала копия, правка встаёт сверху.
        let downloaded = try addTrack(b, title: "Ролик", artist: "Канал", album: nil, providerID: "yt-edit-1", at: .now)
        #expect(try b.settlePending(provider: .youtube, providerID: "yt-edit-1", into: downloaded))
        let now = try Self.seen(b, downloaded)
        #expect(now.title == Self.mine.title && now.artist == "Кино" && now.album == Self.mine.album)
        #expect(now.credits == Self.mine.artists)
        let state = try #require(try b.trackEditState(id: downloaded))
        #expect(state.source?.title == "KINO - Gruppa krovi (Official Video)" && state.source?.artist == "KINO official")
        #expect(try Self.count(b, "SELECT COUNT(*) FROM track_edit") == 1)
    }

    /// «Объединить»: своя правка остаётся, даже если копия новее и говорит другое.
    @Test func mergeKeepsTheLocalEdit() throws {
        let a = try backupStore("edit-mg-a")
        let id = try Self.saved(a)
        let folderA = { try LibraryExporter.export(store: a, level: .full, into: TempFiles.url("edit-mg-out")) }
        let b = try backupStore("edit-mg-b")
        _ = try b.importBackup(try BackupPackage.open(try folderA(), scratch: TempFiles.url("edit-mg-s1")), mode: .merge)
        let local = try #require(try b.allTracks().first).id
        try b.editTrack(id: local, to: Self.mine)
        // В A трек поправили иначе распознаванием; копия новее.
        try a.applyMetadata(trackID: id, MetadataEdit(title: "Другое", artistName: "Другой", albumTitle: nil, year: nil))
        _ = try b.importBackup(try BackupPackage.open(try folderA(), scratch: TempFiles.url("edit-mg-s2")), mode: .merge,
                           now: .now.addingTimeInterval(60))
        let now = try Self.seen(b, local)
        #expect(now.title == Self.mine.title && now.artist == "Кино")
        #expect(try b.trackEditState(id: local)?.isEdited == true)
    }

    /// «Заменить всё»: копия без правки — своя правка уходит, поля — как в копии.
    @Test func replaceTakesTheBackupState() throws {
        let a = try backupStore("edit-rp-a")
        _ = try Self.saved(a)
        let folder = try LibraryExporter.export(store: a, level: .full, into: TempFiles.url("edit-rp-out"))
        let b = try backupStore("edit-rp-b")
        _ = try b.importBackup(try BackupPackage.open(folder, scratch: TempFiles.url("edit-rp-s1")), mode: .merge)
        let local = try #require(try b.allTracks().first).id
        try b.editTrack(id: local, to: Self.mine)
        _ = try b.importBackup(try BackupPackage.open(folder, scratch: TempFiles.url("edit-rp-s2")), mode: .replace)
        #expect(try Self.count(b, "SELECT COUNT(*) FROM track_edit") == 0)
        #expect(try Self.seen(b, local).title == "KINO - Gruppa krovi (Official Video)")
    }

    // MARK: - Волна исправлений 1

    static func album(_ store: LibraryStore, _ id: String) throws -> (id: String?, title: String?, artist: String?) {
        try store.db.read { db in
            let row = try #require(try Row.fetchOne(db, sql: """
                SELECT t.album_id, al.title, a.name FROM track t LEFT JOIN album al ON al.id = t.album_id
                LEFT JOIN artist a ON a.id = al.artist_id WHERE t.id = ?
                """, arguments: [id]))
            return (row["album_id"], row["title"], row["name"])
        }
    }

    /// I1 (проба ревью): «При участии» у одного трека альбома при нетронутом альбоме — трек остаётся в альбоме, альбом
    /// не делится на два. Форма передаёт альбом трека (`TrackEditState.albumID`).
    @Test func featuredArtistWithTheAlbumUntouchedKeepsTheAlbumWhole() throws {
        let store = try backupStore("edit-i1")
        let t1 = try addTrack(store, title: "Один", artist: "Кино", album: "Группа крови", providerID: "p1",
                              at: Date(timeIntervalSince1970: 1_700_000_000), albumBrowseID: "MPREb_gk")
        let t2 = try addTrack(store, title: "Два", artist: "Кино", album: "Группа крови", providerID: "p2",
                              at: Date(timeIntervalSince1970: 1_700_000_100), albumBrowseID: "MPREb_gk")
        let before = try Self.album(store, t1)
        #expect(before.id == (try Self.album(store, t2)).id)
        let state = try #require(try store.trackEditState(id: t1))
        var identity = state.current
        identity.artist = nil
        identity.artists = [ArtistCredit(name: "Кино"), ArtistCredit(name: "Аквариум")]
        try store.editTrack(id: t1, to: identity, albumID: state.albumID)
        #expect(try Self.album(store, t1).id == before.id && (try Self.album(store, t2)).id == before.id)
        #expect(try Self.count(store, "SELECT COUNT(*) FROM album WHERE title = 'Группа крови'") == 1)
        #expect(try store.albums().map(\.trackCount) == [2])
        #expect(try Self.seen(store, t1).artist == "Кино, Аквариум")
        // Альбом переписали руками — трек уходит из него (подсказка альбома держит только то же название).
        identity.album = "Группа крови (сингл)"
        try store.editTrack(id: t1, to: identity, albumID: state.albumID)
        #expect(try Self.album(store, t1).title == "Группа крови (сингл)")
        #expect(try Self.album(store, t2).id == before.id)
    }

    /// M1: только регистр или «ё» — переименование исполнителя во всей библиотеке (и в составных строках, и в
    /// списках), а трек не «изменён вручную».
    @Test func caseOnlyArtistFixRenamesTheArtistEverywhereWithoutAnEdit() throws {
        let store = try backupStore("edit-m1")
        let t1 = try addTrack(store, title: "Песня", artist: "KINO", album: nil, providerID: "p1",
                              at: Date(timeIntervalSince1970: 1_700_000_000))
        let t2 = try addTrack(store, title: "Вторая", artist: "KINO feat. Цой", album: nil, providerID: "p2",
                              artists: [ArtistCredit(name: "KINO", browseID: "UCkino"), ArtistCredit(name: "Цой")],
                              at: Date(timeIntervalSince1970: 1_700_000_100))
        let artists = try Self.count(store, "SELECT COUNT(*) FROM artist")
        var identity = try #require(try store.trackEditState(id: t1)).current
        identity.artist = "Kino"
        identity.artists = [ArtistCredit(name: "Kino")]
        try store.editTrack(id: t1, to: identity, respelling: ["Kino"])
        let state = try #require(try store.trackEditState(id: t1))
        #expect(state.current.artist == "Kino" && !state.isEdited)
        let second = try Self.seen(store, t2)
        #expect(second.artist == "Kino feat. Цой")
        #expect(second.credits == [ArtistCredit(name: "Kino", browseID: "UCkino"), ArtistCredit(name: "Цой")])
        #expect(try Self.count(store, "SELECT COUNT(*) FROM artist") == artists)
        #expect(try Self.fts(store, t2)[1] == "kino feat. цой")
        // Без переименования (выбрана подсказка): написание трека, строка исполнителя — общая.
        identity.title = "Песня (live)"
        identity.artists = [ArtistCredit(name: "KINO")]
        try store.editTrack(id: t1, to: identity)
        #expect(try Self.seen(store, t1).artist == "Kino")
    }

    /// M1, страховка: строчными перенабрали своего исполнителя — форма шлёт написание библиотеки без переименования;
    /// исполнитель тот же, трек не «изменён вручную».
    @Test func lowercaseRetypeKeepsTheArtistAndIsNoEdit() throws {
        let store = try backupStore("edit-m1-lower")
        let id = try addTrack(store, title: "Кукушка", artist: "Виктор Цой", album: nil, providerID: "p1",
                              at: Date(timeIntervalSince1970: 1_700_000_000))
        let artists = try Self.count(store, "SELECT COUNT(*) FROM artist")
        var identity = try #require(try store.trackEditState(id: id)).current
        identity.artist = "Виктор Цой"
        identity.artists = [ArtistCredit(name: "Виктор Цой")]
        try store.editTrack(id: id, to: identity, respelling: [])
        let state = try #require(try store.trackEditState(id: id))
        #expect(state.current.artist == "Виктор Цой" && !state.isEdited)
        #expect(try Self.count(store, "SELECT COUNT(*) FROM artist") == artists)
    }

    /// M2: пустой год — год альбома; без других изменений это не правка.
    @Test func emptyYearIsTheAlbumYear() throws {
        let store = try backupStore("edit-m2")
        let id = try addTrack(store, title: "Песня", artist: "Кино", album: "Альбом", providerID: "p1",
                              at: Date(timeIntervalSince1970: 1_700_000_000), albumYear: 1988)
        var identity = try #require(try store.trackEditState(id: id)).current
        #expect(identity.year == 1988)
        identity.year = nil
        try store.editTrack(id: id, to: identity)
        var state = try #require(try store.trackEditState(id: id))
        #expect(state.current.year == 1988 && state.albumYear == 1988 && !state.isEdited)
        identity.title = "Песня (ремастер)"
        try store.editTrack(id: id, to: identity)
        state = try #require(try store.trackEditState(id: id))
        #expect(state.isEdited && state.current.year == 1988)
    }

    /// M3: источник догнал правку — она уходит, «Изменено вручную» пропадает.
    @Test func sourceCatchingUpDropsTheEdit() throws {
        let store = try backupStore("edit-m3")
        let id = try addTrack(store, title: "KINO - Video", artist: "KINO official", album: nil, providerID: "p1",
                              at: Date(timeIntervalSince1970: 1_700_000_000))
        try store.editTrack(id: id, to: TrackIdentity(title: "Группа крови", artist: "Кино", album: nil, year: nil))
        try store.applyMetadata(trackID: id, MetadataEdit(title: "Другое", artistName: "Кино", albumTitle: nil, year: nil))
        #expect(try store.trackEditState(id: id)?.isEdited == true)
        try store.applyMetadata(trackID: id, MetadataEdit(title: "Группа крови", artistName: "Кино", albumTitle: nil,
                                                          year: nil))
        let state = try #require(try store.trackEditState(id: id))
        #expect(!state.isEdited && state.current.title == "Группа крови" && state.current.artist == "Кино")
        #expect(try Self.count(store, "SELECT COUNT(*) FROM track_edit") == 0)
    }

    /// M5: «Готово» в шторке распознавания — явный выбор: правка снимается, на экранах — выбранное.
    @Test func chosenRecognitionReplacesTheEdit() throws {
        let store = try backupStore("edit-m5")
        let id = try Self.saved(store)
        try store.editTrack(id: id, to: Self.mine)
        try store.applyMetadata(trackID: id, MetadataEdit(title: "Выбранное", artistName: "Выбранный",
                                                          albumTitle: "Альбом", year: 2001), replacingEdit: true)
        let state = try #require(try store.trackEditState(id: id))
        #expect(!state.isEdited)
        #expect(state.current == TrackIdentity(title: "Выбранное", artist: "Выбранный", album: "Альбом", year: 2001))
    }

    /// M6: «Объединить» — более новые поля копии ложатся под правку новым «исходным»; правка на экранах остаётся.
    @Test func mergeTakesNewerBackupFieldsAsTheSourceUnderTheEdit() throws {
        let a = try backupStore("edit-m6-a")
        let id = try Self.saved(a)
        let folderA = { try LibraryExporter.export(store: a, level: .full, into: TempFiles.url("edit-m6-out")) }
        let b = try backupStore("edit-m6-b")
        _ = try b.importBackup(try BackupPackage.open(try folderA(), scratch: TempFiles.url("edit-m6-s1")), mode: .merge)
        let local = try #require(try b.allTracks().first).id
        try b.editTrack(id: local, to: Self.mine)
        try a.applyMetadata(trackID: id, MetadataEdit(title: "Другое", artistName: "Другой", albumTitle: nil, year: nil))
        _ = try b.importBackup(try BackupPackage.open(try folderA(), scratch: TempFiles.url("edit-m6-s2")), mode: .merge,
                           now: .now.addingTimeInterval(60))
        let state = try #require(try b.trackEditState(id: local))
        #expect(state.current.title == Self.mine.title && state.current.artist == "Кино")
        #expect(state.source?.title == "Другое" && state.source?.artist == "Другой")
        try b.restoreSourceMetadata(trackID: local)
        #expect(try Self.seen(b, local).title == "Другое")
    }

    // MARK: - Повторное ревью

    /// N1 (проба ревью): правка одного названия, альбом пользователя — тот же, что у источника, и трек в нём один;
    /// более новая копия уводит трек в другой альбом. Альбом пользователя (id, browse_id, обложка и её файл) не
    /// удаляется посреди слоя правки, трек в нём; новое «исходное» — из копии. (Проба `ReviewProbe2Tests.m6InlineDropUnderEdit`.)
    @Test func mergeUnderATitleEditKeepsTheUsersAlbumAlive() throws {
        let a = try backupStore("edit-n1-a")
        let art = cover("e")
        try addCoverFiles(a, art)
        let id = try addTrack(a, title: "Видео", artist: "KINO official", album: "Группа крови", providerID: "yt-n1",
                              cover: art, at: Date(timeIntervalSince1970: 1_700_000_000), albumBrowseID: "MPREb_gk",
                              albumYear: 1988)
        let folderA = { try LibraryExporter.export(store: a, level: .full, into: TempFiles.url("edit-n1-out")) }
        let b = try backupStore("edit-n1-b")
        _ = try b.importBackup(try BackupPackage.open(try folderA(), scratch: TempFiles.url("edit-n1-s1")), mode: .merge)
        let local = try #require(try b.allTracks().first).id
        let state = try #require(try b.trackEditState(id: local))
        var identity = state.current
        identity.title = "Мой титул"
        try b.editTrack(id: local, to: identity, albumID: state.albumID)
        let art2 = cover("f")
        try addCoverFiles(a, art2)
        try a.applyMetadata(trackID: id, MetadataEdit(title: "Другое", artistName: "KINO official",
                                                      albumTitle: "Другой альбом", year: 2001), cover: art2)
        _ = try b.importBackup(try BackupPackage.open(try folderA(), scratch: TempFiles.url("edit-n1-s2")), mode: .merge,
                               now: .now.addingTimeInterval(60))
        let after = try #require(try b.trackEditState(id: local))
        #expect(after.albumID == state.albumID && after.current.title == "Мой титул" && after.isEdited)
        #expect(after.source?.title == "Другое" && after.source?.album == "Другой альбом")
        #expect(try Self.count(b, "SELECT COUNT(*) FROM album WHERE id = ? AND browse_id = 'MPREb_gk'",
                               [state.albumID]) == 1)
        // Обложку правка не держит (у трека — обложка копии), но альбом пользователя свою не теряет.
        let albumCover = try b.db.read { try String.fetchOne($0, sql: """
            SELECT c.sha256 FROM album al JOIN cover c ON c.id = al.cover_id WHERE al.id = ?
            """, arguments: [state.albumID]) }
        #expect(albumCover == art.sha256)
        #expect(FileManager.default.fileExists(atPath: b.paths.coverURL(sha256: art.sha256).path(percentEncoded: false)))
        #expect(try Self.count(b, "SELECT COUNT(*) FROM track_edit WHERE album_id = ?", [state.albumID]) == 1)
    }

    /// N2: имя с разделителем внутри переименовывается целиком (сущность исполнителя тоже), трек не «изменён»;
    /// части составной строки — как раньше.
    @Test func respellingANameWithSeparatorsRenamesTheWholeName() throws {
        let store = try backupStore("edit-n2")
        let duo = try addTrack(store, title: "Mrs. Robinson", artist: "Simon & Garfunkel", album: nil, providerID: "p1",
                               artists: [ArtistCredit(name: "Simon & Garfunkel")],
                               at: Date(timeIntervalSince1970: 1_700_000_000))
        let tyler = try addTrack(store, title: "EARFQUAKE", artist: "Tyler, the Creator", album: nil, providerID: "p2",
                                 at: Date(timeIntervalSince1970: 1_700_000_100))
        let tylerToo = try addTrack(store, title: "See You Again", artist: "Tyler, the Creator", album: nil,
                                    providerID: "p3", at: Date(timeIntervalSince1970: 1_700_000_200))
        var identity = try #require(try store.trackEditState(id: duo)).current
        identity.artist = "SIMON & GARFUNKEL"
        identity.artists = [ArtistCredit(name: "SIMON & GARFUNKEL")]
        try store.editTrack(id: duo, to: identity, respelling: ["SIMON & GARFUNKEL"])
        let state = try #require(try store.trackEditState(id: duo))
        #expect(state.current.artist == "SIMON & GARFUNKEL" && !state.isEdited)

        identity = try #require(try store.trackEditState(id: tyler)).current
        identity.artist = "Tyler, The Creator"
        try store.editTrack(id: tyler, to: identity, respelling: ["Tyler, The Creator"])
        #expect(try store.trackEditState(id: tyler)?.isEdited == false)
        #expect(try Self.seen(store, tylerToo).artist == "Tyler, The Creator")
        let names = try store.db.read { try String.fetchAll($0, sql: "SELECT name FROM artist ORDER BY name") }
        #expect(names == ["SIMON & GARFUNKEL", "Tyler, The Creator"])

        let key = LibraryStore.searchText("Earth, Wind & Fire")
        #expect(LibraryStore.respelled(line: "Earth, Wind & Fire", key: key, to: "EARTH, WIND & FIRE")
                == "EARTH, WIND & FIRE")
        #expect(LibraryStore.respelled(line: "KINO feat. Цой", key: "kino", to: "Kino") == "Kino feat. Цой")
    }

    // MARK: - Миграция

    @Test func v15LibraryGainsTrackEditWithABackupCopy() throws {
        let paths = StoragePaths(root: TempFiles.url("mig16"))
        try paths.createDirectories()
        let pool = try DatabasePool(path: paths.databaseURL.path(percentEncoded: false))
        try Schema.migrator().migrate(pool, upTo: "v15")
        try pool.close()

        let store = try LibraryStore(paths: paths)
        let applied = try store.db.read { try Schema.migrator().appliedMigrations($0) }
        #expect(applied.contains("v16"))
        #expect(applied.last == "v17")
        #expect(try store.db.read { try $0.tableExists("track_edit") })
        #expect(FileManager.default.fileExists(atPath: paths.backupDir.appending(path: "pre-migration-v16.sqlite")
            .path(percentEncoded: false)))
    }
}
