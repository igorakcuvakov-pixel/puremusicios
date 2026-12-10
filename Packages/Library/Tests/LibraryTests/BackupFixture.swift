import Foundation
import GRDB
import Core
@testable import Library

/// Библиотека во временной папке (`TempFiles`: удаляется после теста).
func backupStore(_ name: String = "backup") throws -> LibraryStore {
    try LibraryStore(paths: StoragePaths(root: TempFiles.url(name)))
}

/// Случайные байты: побайтное сравнение файлов не пройдёт случайно.
func randomBytes(_ count: Int) -> Data {
    var generator = SystemRandomNumberGenerator()
    return Data((0..<count).map { _ in UInt8.random(in: 0...255, using: &generator) })
}

/// Трек с файлом: временный файл версии со случайными байтами → `commitVersion`.
@discardableResult
func addTrack(_ store: LibraryStore, title: String, artist: String?, album: String?, provider: Provider = .youtube,
              providerID: String, cover: CoverRecord? = nil, artists: [ArtistCredit] = [], ext: String = "caf",
              bytes: Int = 3_000, at date: Date, albumBrowseID: String? = nil, albumYear: Int? = nil) throws -> String {
    let versionID = UUID().uuidString.lowercased()
    let temporary = FileNaming.temporaryURL(base: store.paths.musicDir.appending(path: versionID), ext: ext)
    try randomBytes(bytes).write(to: temporary)
    let version = PackedVersion(id: versionID, temporaryURL: temporary, codec: .opus, kbps: 137, mode: .remux,
                                step: .transparent, sizeBytes: Int64(bytes), loudnessLUFS: -9.1, peakDB: -0.4,
                                gainDB: -4.9)
    let track = NewTrack(title: title, artistName: artist, albumTitle: album, durationMs: 200_000 + bytes,
                         passport: Passport(provider: provider, providerID: providerID,
                                            source: SourceInfo(codec: .opus, container: .webm, kbps: 137, lossless: false,
                                                               sampleRate: 48_000),
                                            fetchedAt: date),
                         cover: cover, albumBrowseID: albumBrowseID, albumYear: albumYear, artists: artists)
    return try store.commitVersion(version, newTrack: track, now: date)
}

/// Обложка с файлами `Covers/<sha>.heic` и `_t.heic`.
func addCoverFiles(_ store: LibraryStore, _ cover: CoverRecord) throws {
    try FileManager.default.createDirectory(at: store.paths.coversDir, withIntermediateDirectories: true)
    try randomBytes(1_500).write(to: store.paths.coverURL(sha256: cover.sha256))
    try randomBytes(400).write(to: store.paths.coverThumbURL(sha256: cover.sha256))
}

func cover(_ seed: Character) -> CoverRecord {
    CoverRecord(sha256: String(repeating: String(seed), count: 64), source: .itunes, width: 1200, height: 1200,
                tintHex: "#20304\(seed)")
}

/// Что собрала `buildRealisticLibrary`.
struct LibraryFixture {
    var saved: [String] = []
    var pending: [String] = []
    var playlists: [String] = []
    /// Свои файлы и рендер миксапа — без источника.
    var unsourcedTitles: [String] = []
    var renderTrack = ""
    var projectID = ""
}

/// Реалистичная синтетическая библиотека для SS1: три альбома с обложками, синглы со своими обложками, Internet
/// Archive, Jamendo, Bandcamp, свои файлы, рендер миксапа, ожидающие, лайки и снятый лайк, три плейлиста
/// (с перестановкой и своей обложкой), журнал (в том числе потоки и удалённый трек), правки анализа, миксап, Яндекс,
/// подписки с релизами.
@discardableResult
func buildRealisticLibrary(_ store: LibraryStore) throws -> LibraryFixture {
    var fx = LibraryFixture()
    let base = Date(timeIntervalSince1970: 1_793_000_000)        // ноябрь 2026
    var minute = 0
    func next() -> Date {
        minute += 7
        return base.addingTimeInterval(Double(minute) * 60)
    }
    // Альбомы.
    let albums: [(artist: String, album: String, cover: Character, year: Int)] = [
        ("Кино", "Группа крови", "a", 1988), ("Земфира", "Вендетта", "b", 2005), ("Сплин", "Гранатовый альбом", "c", 1998),
    ]
    for (n, spec) in albums.enumerated() {
        let record = cover(spec.cover)
        try addCoverFiles(store, record)
        for t in 1...4 {
            let id = try addTrack(store, title: "\(spec.album) \(t)", artist: spec.artist, album: spec.album,
                                  providerID: "yt\(n)\(t)abcdefg", cover: record,
                                  artists: t == 2 ? [ArtistCredit(name: spec.artist, browseID: "UC\(n)"),
                                                     ArtistCredit(name: "Гость")] : [],
                                  ext: t == 3 ? "m4a" : "caf", bytes: 2_000 + n * 300 + t * 41, at: next(),
                                  albumBrowseID: "MPREb_\(n)", albumYear: spec.year)
            fx.saved.append(id)
        }
    }
    // Синглы со своей обложкой.
    for (n, seed) in ["d", "e", "f", "g"].enumerated() {
        let record = cover(Character(seed))
        try addCoverFiles(store, record)
        fx.saved.append(try addTrack(store, title: "Сингл \(n)", artist: "Артист \(n)", album: nil,
                                     providerID: "single\(n)xyzw", cover: record, bytes: 1_800 + n * 13, at: next()))
    }
    // Другие источники.
    fx.saved.append(try addTrack(store, title: "Archive один", artist: "Народ", album: nil, provider: .archive,
                                 providerID: "folk1950/track01.mp3", ext: "mp3", bytes: 2_222, at: next()))
    fx.saved.append(try addTrack(store, title: "Archive два", artist: "Народ", album: nil, provider: .archive,
                                 providerID: "folk1950/track02.mp3", ext: "mp3", bytes: 2_333, at: next()))
    fx.saved.append(try addTrack(store, title: "Jamendo", artist: "Indie", album: nil, provider: .jamendo,
                                 providerID: "1234567", bytes: 2_444, at: next()))
    fx.saved.append(try addTrack(store, title: "Bandcamp", artist: "Band", album: nil, provider: .bandcamp,
                                 providerID: "https://band.bandcamp.com/track/song", bytes: 2_555, at: next()))
    // Без источника: свои файлы и рендер миксапа.
    for n in 0..<2 {
        fx.saved.append(try addTrack(store, title: "Свой файл \(n)", artist: "Диктофон", album: nil,
                                     provider: .fileImport, providerID: "file-\(n)", bytes: 1_234 + n, at: next()))
        fx.unsourcedTitles.append("Свой файл \(n) — Диктофон")
    }
    // Правка метаданных и «проверь» распознавания.
    try store.applyMetadata(trackID: fx.saved[12], MetadataEdit(title: "Сингл 0 (ремастер)", artistName: "Артист 0",
                                                                 albumTitle: nil, year: 1999))
    try store.markNeedsReview(fx.saved[13])

    // Миксап и его рендер.
    let clipTracks = [fx.saved[0], fx.saved[5], fx.saved[16]]
    var clips: [MashupClip] = []
    for (n, id) in clipTracks.enumerated() {
        let version = try store.currentFileVersion(trackID: id)!.id
        clips.append(MashupClip(sourceTrackID: id, sourceFileVersionID: version, sourceTitle: "клип \(n)",
                                sourceArtist: nil, inSeconds: Double(n), outSeconds: Double(n) + 8, atBeat: Double(n * 16),
                                sourceBPM: 120 + Double(n)))
    }
    let project = MashupProject(title: "Ночной микс", bpm: 122, createdAt: next(), updatedAt: next(),
                                lanes: [MashupLane(kind: .chain, name: "Цепочка", clips: Array(clips.prefix(2))),
                                        MashupLane(kind: .layer, name: "Слой", gainDB: -3, clips: [clips[2]])])
    try store.saveMashupProject(project)
    fx.projectID = project.id
    fx.renderTrack = try addTrack(store, title: "Ночной микс", artist: "Пластинка", album: nil, provider: .mashup,
                                  providerID: "\(project.id)#1", bytes: 4_000, at: next())
    fx.saved.append(fx.renderTrack)
    fx.unsourcedTitles.append("Ночной микс — Пластинка")
    try store.recordMashupRender(projectID: project.id, trackID: fx.renderTrack, sources: [
        MashupSourceRecord(sourceTrackID: clipTracks[0], sourceTitle: "клип 0", sourceArtist: "Кино", role: "mix",
                           fromSeconds: 0, toSeconds: 8),
    ])

    // Анализ с правками (и без).
    for (n, id) in [fx.saved[0], fx.saved[1], fx.saved[4], fx.saved[16]].enumerated() {
        let version = try store.currentFileVersion(trackID: id)!.id
        try store.saveAnalysis(AnalysisRecord(fileVersionID: version, trackID: id, analyzer: "dsp-1", analyzerVersion: 1,
                                              tempoBPM: 100 + Double(n), tempoConfidence: 0.9, firstDownbeatSeconds: 0.2,
                                              meter: 4, downbeatConfidence: 0.8, keyPitchClass: n, keyMode: "minor",
                                              keyConfidence: 0.7, features: randomBytes(64)), now: next())
        switch n {
        case 0: try store.setAnalysisUserFix(fileVersionID: version, tempoFix: "x2", downbeatShift: 1)
        case 1: try store.setAnalysisUserFix(fileVersionID: version, tempoFix: "half", downbeatShift: 0)
        case 3: try store.setAnalysisUserFix(fileVersionID: version, tempoFix: nil, downbeatShift: -1)
        default: break
        }
    }

    // Лайки и снятый лайк.
    for id in [fx.saved[0], fx.saved[3], fx.saved[6], fx.saved[12], fx.saved[16], fx.saved[18], fx.saved[19], fx.saved[9]] {
        try store.place(trackID: id, in: .liked, at: next())
    }
    try store.unlike(trackID: fx.saved[9], at: next())

    // Ожидающие: лайкнутый и в плейлисте.
    let waiting = [PendingTrack(provider: .youtube, providerID: "pendingAAAA1", title: "Ждёт 1", artistName: "Сплин",
                                albumTitle: "Новый", albumBrowseID: "MPREb_new", durationMs: 180_000,
                                thumbnailURL: URL(string: "https://lh3.googleusercontent.com/x=w544"),
                                artists: [ArtistCredit(name: "Сплин", browseID: "UC2")]),
                   PendingTrack(provider: .youtube, providerID: "pendingBBBB2", title: "Ждёт 2", artistName: nil,
                                albumTitle: nil, durationMs: 0, thumbnailURL: nil)]
    fx.pending.append(try store.place(waiting[0], in: .liked, at: next()).trackID)

    // Плейлисты: перестановка (дробные позиции), ожидающий в плейлисте, своя обложка, пустой.
    let road = try store.createPlaylist(name: "В дорогу", at: next())
    for id in [fx.saved[1], fx.saved[2], fx.saved[7], fx.saved[12], fx.saved[16], fx.saved[18]] {
        try store.place(trackID: id, in: .playlist(road), at: next())
    }
    try store.movePlaylistItem(playlistID: road, trackID: fx.saved[18], after: fx.saved[1], before: fx.saved[2])
    try store.movePlaylistItem(playlistID: road, trackID: fx.saved[1], after: fx.saved[16], before: nil)
    let calm = try store.createPlaylist(name: "Спокойное", at: next())
    for id in [fx.saved[4], fx.saved[10], fx.saved[19]] { try store.place(trackID: id, in: .playlist(calm), at: next()) }
    fx.pending.append(try store.place(waiting[1], in: .playlist(calm), at: next()).trackID)
    let empty = try store.createPlaylist(name: "Пустой", at: next())
    fx.playlists = [road, calm, empty]
    try FileManager.default.createDirectory(at: store.paths.coversDir, withIntermediateDirectories: true)
    try randomBytes(2_048).write(to: store.paths.playlistCoverURL(id: road))

    // Журнал: треки, потоки, радио; один трек потом удаляется — его строки становятся потоком.
    let doomed = try addTrack(store, title: "Удалю", artist: "Кто-то", album: nil, providerID: "doomedZZZZ1", bytes: 999,
                              at: next())
    let reasons: [PlayEndReason] = [.finished, .skipped, .interrupted, .stopped]
    for n in 0..<24 {
        let date = next()
        let id = "play-\(String(format: "%02d", n))"
        if n % 5 == 4 {
            try store.beginPlay(PlayStart(id: id, trackID: nil, streamID: "youtube:stream\(n)", title: "Поток \(n)",
                                          artist: "Радио", album: nil,
                                          artworkURL: URL(string: "https://i.ytimg.com/vi/stream\(n)/hqdefault.jpg"),
                                          durationSeconds: 201.5, startedAt: date, source: n % 2 == 0 ? .radio : .stream))
        } else {
            let track = n % 7 == 6 ? doomed : fx.saved[n % fx.saved.count]
            // Половина — с подробностями v12 (контекст, выход, пояс), половина — как строки до v12.
            try store.beginPlay(PlayStart(id: id, trackID: track, streamID: nil, title: "трек \(n)", artist: "кто",
                                          album: nil, artworkURL: nil, durationSeconds: 200, startedAt: date,
                                          source: .library, context: n % 2 == 0 ? .playlist : nil,
                                          route: n % 2 == 0 ? .bluetooth : nil, utcOffset: n % 2 == 0 ? 10_800 : nil))
        }
        if n % 3 == 0 {
            try store.updatePlay(PlayProgress(id: id, playedSeconds: Double(n) * 9.75, endReason: reasons[n % reasons.count],
                                              endPosition: Double(n) * 10.5, seekCount: n % 4, beatTransition: n % 6 == 0))
        } else {
            try store.updatePlay(id: id, playedSeconds: Double(n) * 9.75, endReason: reasons[n % reasons.count])
        }
    }
    try store.deleteTrack(id: doomed)

    // Яндекс: сопоставления, места, плейлист, отметки.
    try store.db.write { db in
        try db.execute(sql: """
            INSERT INTO yandex_track (yandex_id, album_id, title, version, artists, album_title, year, duration_ms, cover_url,
              state, provider, provider_id, candidates, updated_at)
            VALUES ('y1', 'ya1', 'Группа крови', NULL, '["Кино"]', 'Группа крови', 1988, 285000, 'https://avatars.yandex.net/1',
              'auto', 'youtube', 'yt01abcdefg', NULL, '2026-11-20T10:00:00.000Z'),
                   ('y2', NULL, 'Неведомое', 'live', '["Никто"]', NULL, NULL, 0, NULL, 'not_found', NULL, NULL, '[]',
              '2026-11-20T10:00:01.000Z');
            INSERT INTO yandex_entry (list, yandex_id, position, added_at, placed) VALUES
              ('liked', 'y1', 0, '2026-01-01T00:00:00.000Z', 1), ('liked', 'y2', 1, NULL, 0),
              ('playlist:42:3', 'y1', 0, NULL, 1);
            INSERT INTO yandex_playlist (key, title, owned, playlist_id) VALUES ('42:3', 'Из Яндекса', 1, ?);
            INSERT INTO yandex_mark (kind, yandex_id, title, artist, cover_url, at) VALUES
              ('album', 'ya1', 'Группа крови', 'Кино', NULL, '2025-05-05T00:00:00.000Z'),
              ('dislike', 'y9', 'Не нравится', NULL, NULL, NULL);
            """, arguments: [calm])
    }

    // Подписки с релизами.
    let kino = try store.follow(browseID: "UCkino", name: "Кино", at: next())
    _ = try store.follow(browseID: nil, name: "Земфира", at: next())
    try store.recordCheck(artistID: kino.id, releases: [
        ReleaseRecord(browseID: "MPREb_r1", title: "Новый сингл", artist: "Кино", kind: "single", year: 2026,
                      thumbnailURL: URL(string: "https://lh3.googleusercontent.com/r1"), releaseDate: "2026-11-30",
                      isNew: true),
        ReleaseRecord(browseID: "MPREb_r2", title: "Старый", artist: "Кино", kind: "album", year: 1990,
                      thumbnailURL: nil, releaseDate: nil, isNew: false),
    ], at: next())

    // v12: события «Итогов» (поиски без текста, сохранения с ключом источника).
    for n in 0..<5 {
        try store.recordStatEvent(StatEvent(kind: n % 2 == 0 ? .search : .save, at: next(),
                                            origin: n == 4 ? nil : .search, subject: n % 2 == 0 ? nil : "youtube:yt0\(n)abcdefg"))
    }
    // v13: «Плейлист дня» вчера и сегодня — скачанный, ожидающий, новое (только снимок).
    for (day, offset) in [("2026-12-05", 0), ("2026-12-06", 1)] {
        try store.saveDailyMix(day: day, records: [
            DailyRecord(kind: "familiar", trackID: fx.saved[offset], sourceKey: "youtube:yt0\(offset + 1)abcdefg",
                        title: "Группа крови \(offset + 1)", artist: "Кино", album: "Группа крови", artworkURL: nil,
                        durationSeconds: 210),
            DailyRecord(kind: "library", trackID: fx.pending[0], sourceKey: "youtube:pendingAAAA1", title: "Ждёт 1",
                        artist: "Сплин", album: "Новый", artworkURL: nil, durationSeconds: 180,
                        artists: [ArtistCredit(name: "Сплин", browseID: "UC2")]),
            DailyRecord(kind: "fresh", trackID: nil, sourceKey: "youtube:fresh\(offset)XYZ", title: "Новое \(offset)",
                        artist: "Кто-то", album: nil, artworkURL: URL(string: "https://i.ytimg.com/vi/fresh/hq.jpg"),
                        durationSeconds: 199.5, albumBrowseID: "MPREb_fresh"),
        ], at: next())
    }
    // v14: «Распознанное».
    try store.addRecognized(NewRecognizedSong(title: "Кукушка", artist: "Кино", album: "Чёрный альбом",
                                              coverURL: URL(string: "https://is1-ssl.mzstatic.com/x.jpg"),
                                              isrc: "RUA1D9100001", appleMusicURL: URL(string: "https://music.apple.com/x"),
                                              shazamKey: "12345", itemID: "youtube:yt01abcdefg"), at: next())
    try store.addRecognized(NewRecognizedSong(title: "Неизвестное", artist: "Кто-то"), at: next())
    return fx
}

/// Все файлы библиотеки (Music, Covers) → имя → байты.
func libraryFiles(_ store: LibraryStore) throws -> [String: Data] {
    var out: [String: Data] = [:]
    for dir in [store.paths.musicDir, store.paths.coversDir] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        for url in urls where !FileNaming.isTemporary(url.lastPathComponent) {
            out["\(dir.lastPathComponent)/\(url.lastPathComponent)"] = try Data(contentsOf: url)
        }
    }
    return out
}

/// Строки всех таблиц копии без шума: только `tables`.
func tables(_ store: LibraryStore) throws -> [String: [BackupRow]] {
    try store.exportBackup(level: .full).tables
}
