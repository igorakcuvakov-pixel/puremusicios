import Foundation
import Testing
import Core
import Downloader
import Library
import Sourcing
@testable import Presentation

func libraryTrack(_ id: String, title: String, video: String, artist: String? = "Radiohead",
                  album: String? = "OK Computer", albumID: String? = "al-ok",
                  createdAt: String = "2026-12-06T10:00:00Z") -> LibraryTrack {
    LibraryTrack(id: id, title: title, artistName: artist, albumTitle: album, durationMs: 200_000, gainDB: -4,
                 createdAt: createdAt, provider: .youtube, providerID: video, fileRelativePath: "Music/\(id).caf",
                 codec: .opus, kbps: 137, sizeBytes: 3_900_000, coverSHA256: nil, coverTintHex: nil, albumID: albumID)
}

/// «Скачано N из M», «Альбом скачан», полоса хода и «Остановить»; какие треки альбома уже есть в библиотеке.
@MainActor
struct AlbumProgressTests {
    typealias T = AlbumModelTests

    @Test func countsSavedActiveFailedStoppedAndAbsent() {
        let statuses: [String: SaveStatus] = [
            T.paranoid.id: .active(.downloading(received: 50, total: 100)),
            T.letDown.id: .failed("YouTube не отвечает — проверь сеть или VPN"),
        ]
        let progress = AlbumProgress(tracks: T.details.tracks, saved: { $0.number == 1 },
                                     status: { statuses[$0.id] })
        #expect(progress.total == 3)          // «нет на YouTube» не считается
        #expect(progress.unavailable == 1)
        #expect(progress.saved == 1)
        #expect(progress.active == 1)
        #expect(progress.failed == 1)
        #expect(!progress.isComplete)
        #expect(progress.action == .stop)
        // 1 (скачан) + 0.05 + 0.85 × 0.5 (идёт) = 1.475 из 3
        #expect(abs(progress.fraction - 1.475 / 3) < 0.0001)
    }

    @Test func actionFollowsTheState() {
        let none = AlbumProgress(tracks: T.details.tracks, saved: { _ in false }, status: { _ in nil })
        #expect(none.action == .download)
        let stopped = AlbumProgress(tracks: T.details.tracks, saved: { $0.number == 1 },
                                    status: { $0.id == T.paranoid.id ? .stopped : nil })
        #expect(stopped.action == .download)
        #expect(stopped.stopped == 1)
        let all = AlbumProgress(tracks: T.details.tracks, saved: { $0.candidate != nil }, status: { _ in nil })
        #expect(all.isComplete)
        #expect(all.action == .complete)
    }

    @Test func missingSkipsSavedActiveAndAbsentInTracklistOrder() {
        let missing = AlbumProgress.missing(T.details.tracks, saved: { $0.number == 2 },
                                            status: { $0.id == T.letDown.id ? .active(.queued) : nil })
        #expect(missing == [T.airbag])
    }

    @Test func trackFraction() {
        #expect(AlbumProgress.fraction(.queued) == 0)
        #expect(AlbumProgress.fraction(.resolving) == 0.02)
        #expect(AlbumProgress.fraction(.downloading(received: 0, total: 100)) == 0.05)
        #expect(AlbumProgress.fraction(.downloading(received: 100, total: 100)) == 0.9)
        #expect(AlbumProgress.fraction(.downloading(received: 5, total: nil)) == 0.05)
        #expect(AlbumProgress.fraction(.packing) == 0.93)
        #expect(AlbumProgress.fraction(.done(trackID: "x")) == 1)
        #expect(AlbumProgress.fraction(.failed(.network)) == nil)
        #expect(AlbumProgress.fraction(.cancelled) == nil)
    }

    /// Трек альбома уже в библиотеке: тот же videoId или то же название в том же альбоме того же исполнителя
    /// (скачан раньше из поиска другим видео).
    @Test func libraryMatchByVideoOrByTitleInTheSameAlbum() {
        let library = [
            libraryTrack("t-airbag", title: "Airbag", video: T.airbag.providerID),
            libraryTrack("t-paranoid", title: "Paranoid Android (Remastered)", video: "other-video"),
            libraryTrack("t-letdown", title: "Let Down", video: "another", album: "OKNOTOK"),   // другой альбом
            libraryTrack("t-x", title: "Subterranean Homesick Alien", video: "x", artist: "Portishead"),
        ]
        let matched = LibraryMatch.tracks(for: T.details, in: library)
        #expect(matched.mapValues(\.id) == [1: "t-airbag", 2: "t-paranoid"])
    }
}

/// «Моё» → «Альбомы» и локальная страница альбома.
@MainActor
struct MineModelTests {
    static let album = LibraryAlbum(id: "al-ok", title: "OK Computer", artistName: "Radiohead", year: 1997,
                                    browseID: nil, coverSHA256: nil, coverTintHex: nil, trackCount: 2,
                                    totalDurationMs: 400_000, lastAddedAt: "2026-12-06T10:00:00Z")

    /// Корень «Моё» — строки экранов (решение 11; «Исполнители» — план 03).
    @Test func rootRowsInOrder() {
        #expect(MineRow.allCases.map(\.title) == ["Мне нравится", "Плейлисты", "Исполнители", "Альбомы", "Треки"])
    }

    /// «Недавно добавленные»: альбомы и треки вне альбомов вперемешку, новые первыми, не больше limit.
    @Test func recentMixesAlbumsAndLooseTracksNewestFirst() {
        let library = [libraryTrack("s", title: "Single", video: "v5", album: nil, albumID: nil,
                                    createdAt: "2026-12-06T11:00:00Z"),
                       libraryTrack("a", title: "Airbag", video: "v1", createdAt: "2026-12-06T10:00:00Z"),
                       libraryTrack("o", title: "Old", video: "v0", album: nil, albumID: nil,
                                    createdAt: "2026-12-01T09:00:00Z")]
        #expect(MineModel.recent(albums: [Self.album], tracks: library).map(\.id)
                == ["track:s", "album:al-ok", "track:o"])                       // «Airbag» — внутри альбома
        #expect(MineModel.recent(albums: [Self.album], tracks: library, limit: 2).map(\.id) == ["track:s", "album:al-ok"])
        #expect(MineModel.recent(albums: [], tracks: []).isEmpty)
    }

    @Test func albumCaption() {
        #expect(MineModel.caption(Self.album) == "Radiohead · 1997")
        var unknown = Self.album
        unknown.year = nil
        unknown.artistName = nil
        #expect(MineModel.caption(unknown) == "Неизвестный исполнитель")
    }

    /// Локальная страница: треки этого альбома в порядке скачивания.
    @Test func localTracksOfAnAlbum() {
        let library = [libraryTrack("b", title: "Paranoid Android", video: "v2", createdAt: "2026-12-06T10:05:00Z"),
                       libraryTrack("x", title: "Creep", video: "v9", album: "Pablo Honey", albumID: "al-pablo"),
                       libraryTrack("a", title: "Airbag", video: "v1", createdAt: "2026-12-06T10:01:00Z")]
        #expect(MineModel.tracks(of: Self.album, in: library).map(\.id) == ["a", "b"])
    }

    /// Строка под названием локальной страницы альбома: год, сколько треков скачано, их длительность.
    @Test func localSummary() {
        var album = Self.album
        album.year = 1997
        album.trackCount = 3
        album.totalDurationMs = 964_000
        #expect(MineModel.summary(album) == "1997 · 3 трека · 16 мин")
        album.year = nil
        album.trackCount = 1
        album.totalDurationMs = 20_000
        #expect(MineModel.summary(album) == "1 трек · 1 мин")
    }

    @Test func fallbackNoticeIsHonest() {
        #expect(MineModel.fallbackNotice(.loading, offline: false) == nil)
        #expect(MineModel.fallbackNotice(.loaded(AlbumModelTests.details), offline: false) == nil)
        #expect(MineModel.fallbackNotice(.notFound, offline: false)
                == "Альбом не найден на YouTube Music — показаны только скачанные треки")
        #expect(MineModel.fallbackNotice(.failed("Нет сети"), offline: true)
                == "Нет связи — показаны только скачанные треки")
        #expect(MineModel.fallbackNotice(.failed("Альбом не загрузился: HTTP 500"), offline: false)
                == "Альбом не загрузился: HTTP 500 — показаны только скачанные треки")
    }

    /// Год и browseID для альбомов библиотеки, узнанные со страницы альбома или исполнителя; известное не трогаем.
    @Test func annotationsFillOnlyWhatIsMissing() {
        var known = Self.album
        known.id = "al-known"
        known.browseID = "MPREb_yXhSI4FCUo6"
        known.year = 1997
        var pablo = Self.album
        pablo.id = "al-pablo"
        pablo.title = "Pablo Honey"
        pablo.year = nil
        let refs = [AlbumRef(browseID: "MPREb_yXhSI4FCUo6", title: "OK Computer", artist: "Radiohead", year: 1997,
                             kind: .album, thumbnailURL: nil),
                    AlbumRef(browseID: "MPREb_DciERiuADkS", title: "pablo honey", artist: "Radiohead", year: 1993,
                             kind: .album, thumbnailURL: nil)]
        let updates = MineModel.annotations(for: [known, pablo, Self.album], from: refs)
        #expect(updates == [AlbumAnnotation(albumID: "al-pablo", browseID: "MPREb_DciERiuADkS", year: 1993),
                            AlbumAnnotation(albumID: "al-ok", browseID: "MPREb_yXhSI4FCUo6", year: nil)])
    }
}

/// «Информация» трека: всё из библиотеки, по-русски.
struct TrackInfoTests {
    static let details = TrackDetails(
        id: "t", title: "Airbag", artistName: "Radiohead", albumTitle: "OK Computer", albumYear: 1997,
        durationMs: 287_600, provider: .youtube, providerID: "jNY_wLukVW0",
        source: SourceInfo(codec: .opus, container: .webm, kbps: 137, lossless: false, sampleRate: 48_000),
        fetchedAt: "2026-12-05T18:01:40Z", codec: .opus, kbps: 137, mode: .remux, sizeBytes: 3_876_625,
        fileRelativePath: "Music/f001.caf", loudnessLUFS: -8.94, peakDB: -0.31, gainDB: -5.06,
        createdAt: "2026-12-05T18:02:11Z")

    @Test func rows() {
        let rows = TrackInfo.rows(Self.details, timeZone: TimeZone(identifier: "Europe/Moscow")!)
        #expect(rows.map(\.title) == ["Название", "Исполнитель", "Альбом", "Длительность", "Источник", "Исходник",
                                      "Файл", "Размер", "Громкость", "Выравнивание", "Добавлен"])
        let value = Dictionary(uniqueKeysWithValues: rows.map { ($0.title, $0.value) })
        #expect(value["Альбом"] == "OK Computer · 1997")
        #expect(value["Длительность"] == "4:47")
        #expect(value["Источник"] == "YouTube Music · jNY_wLukVW0")
        #expect(value["Исходник"] == "Opus 137 кбит/с · WebM · 48 кГц")
        #expect(value["Файл"] == "Opus 137 кбит/с · без перекодирования")
        #expect(value["Размер"] == "3,9 МБ")
        #expect(value["Громкость"] == "−8,9 LUFS · пик −0,3 дБ")
        #expect(value["Выравнивание"] == "−5,1 дБ")
        #expect(value["Добавлен"] == "5 декабря 2026, 21:02")
    }

    @Test func unknownLoudnessAndEncodeMode() {
        var details = Self.details
        details.loudnessLUFS = nil
        details.mode = .encode
        details.gainDB = 0
        details.albumTitle = nil
        let value = Dictionary(uniqueKeysWithValues: TrackInfo.rows(details, timeZone: .gmt).map { ($0.title, $0.value) })
        #expect(value["Громкость"] == "не измерена")
        #expect(value["Выравнивание"] == "0 дБ")
        #expect(value["Файл"] == "Opus 137 кбит/с · перекодирован")
        #expect(value["Альбом"] == nil)
    }
}
