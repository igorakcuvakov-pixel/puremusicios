import Foundation
import Synchronization
import Testing
import Core
import Library
import Sourcing
@testable import Presentation

/// Подделка lrclib.net: на всё отвечает одним и тем же (или «нет сети»), записывает пути запросов.
final class FakeLRCLIB: Sendable {
    enum Reply: Sendable {
        case json(String, status: Int)
        case offline
    }

    private let reply: Mutex<Reply>
    private let log = Mutex<[String]>([])

    init(_ reply: Reply) { self.reply = Mutex(reply) }

    func answer(_ reply: Reply) { self.reply.withLock { $0 = reply } }

    var paths: [String] { log.withLock { $0 } }

    var lrclib: LRCLIB {
        LRCLIB(transport: { request in
            let url = request.url!
            self.log.withLock { $0.append(url.path()) }
            switch self.reply.withLock({ $0 }) {
            case .json(let body, let status):
                return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
            case .offline:
                throw URLError(.notConnectedToInternet)
            }
        })
    }
}

/// Доска текстов (решение 4) поверх настоящей библиотеки и подделки LRCLIB. Строки придуманы.
@MainActor
@Suite(.serialized, .cleansTemp)
struct LyricsBoardTests {
    static let t0 = Date(timeIntervalSince1970: 1_796_493_700)
    static let synced = #"{"id":42,"trackName":"Airbag","artistName":"Radiohead","albumName":"OK Computer","duration":200,"instrumental":false,"plainLyrics":"Первая\nВторая","syncedLyrics":"[00:01.00]Первая\n[00:05.00]Вторая"}"#
    static let notFound = #"{"message":"Failed to find specified track","name":"TrackNotFound","statusCode":404}"#
    static let lines = [LyricLine(time: 1, text: "Первая"), LyricLine(time: 5, text: "Вторая")]

    struct Rig {
        let store: LibraryStore
        let http: FakeLRCLIB
        let board: LyricsBoard
    }

    func rig(_ reply: FakeLRCLIB.Reply) throws -> Rig {
        let store = try LibraryStore(paths: StoragePaths(root: TempFiles.url("lyrics")))
        let http = FakeLRCLIB(reply)
        return Rig(store: store, http: http, board: LyricsBoard(sources: .live(lrclib: http.lrclib, store: store)))
    }

    /// Скачанный трек — как его оставляет DownloadQueue.
    func commit(_ store: LibraryStore, _ providerID: String) throws -> LibraryTrack {
        let name = UUID().uuidString.lowercased()
        let url = FileNaming.temporaryURL(base: store.paths.musicDir.appending(path: name), ext: "caf")
        try Data(repeating: 7, count: 1_000).write(to: url)
        let version = PackedVersion(id: name, temporaryURL: url, codec: .opus, kbps: 137, mode: .remux, step: .transparent,
                                    sizeBytes: 1_000, loudnessLUFS: -9, peakDB: -0.5, gainDB: -5)
        let passport = Passport(provider: .youtube, providerID: providerID,
                                source: SourceInfo(codec: .opus, container: .webm, kbps: 137, lossless: false,
                                                   sampleRate: 48_000),
                                fetchedAt: Self.t0)
        let id = try store.commitVersion(version, newTrack: NewTrack(title: "Airbag", artistName: "Radiohead",
                                                                     albumTitle: "OK Computer", durationMs: 200_000,
                                                                     passport: passport, cover: nil))
        return try #require(try store.allTracks().first(where: { $0.id == id }))
    }

    static func stream(_ id: String = "youtube:v9") -> LyricsItem {
        LyricsItem(streamID: id, title: "Airbag", artist: "Radiohead", album: "OK Computer", durationSeconds: 200)
    }

    @Test func itemsCarryWhatLRCLIBNeeds() {
        let track = libraryTrack("t1", title: "Airbag", video: "v1")
        let saved = LyricsItem(track: track, durationSeconds: 199.5)
        #expect(saved.id == "t1" && saved.trackID == "t1" && saved.sourceKey == "youtube:v1")
        #expect(saved.query == LyricsQuery(title: "Airbag", artist: "Radiohead", album: "OK Computer", durationSeconds: 199.5))
        #expect(LyricsItem(track: track).query.durationSeconds == 200)
        let stream = Self.stream()
        #expect(stream.id == "youtube:v9" && stream.trackID == nil && stream.sourceKey == "youtube:v9")
    }

    /// Трек библиотеки: LRCLIB один раз, ответ — у трека; новая сессия без сети читает его из библиотеки.
    @Test func savedTrackAsksLRCLIBOnceThenReadsTheLibrary() async throws {
        let r = try rig(.json(Self.synced, status: 200))
        let track = try commit(r.store, "v1")
        let item = LyricsItem(track: track)
        r.board.show(item)
        #expect(r.board.state(of: item) == .loading)
        #expect(await eventually { r.board.state(of: item) == .loaded(.synced(Self.lines)) })
        #expect(r.http.paths == ["/api/get"])
        #expect(try r.store.lyrics(trackID: track.id)?.lrclibID == 42)
        r.http.answer(.offline)
        let next = LyricsBoard(sources: .live(lrclib: r.http.lrclib, store: r.store))
        next.show(item)
        #expect(await eventually { next.state(of: item) == .loaded(.synced(Self.lines)) })
        #expect(r.http.paths == ["/api/get"])
    }

    /// Поток: текст на сессию; сохранили поток — текст переезжает в базу без сети.
    @Test func streamLyricsMoveToTheSavedTrackWithoutNetwork() async throws {
        let r = try rig(.json(Self.synced, status: 200))
        r.board.libraryChanged([])                                 // первый снимок: библиотека пуста
        let stream = Self.stream()
        r.board.show(stream)
        #expect(await eventually { r.board.state(of: stream) == .loaded(.synced(Self.lines)) })
        #expect(r.http.paths == ["/api/get"])
        r.http.answer(.offline)                                    // дальше сеть не нужна
        let track = try commit(r.store, "v9")
        r.board.libraryChanged([track])
        #expect(await eventually { r.board.state(of: LyricsItem(track: track)) == .loaded(.synced(Self.lines)) })
        #expect(try r.store.lyrics(trackID: track.id)?.lrclibID == 42)
        #expect(r.http.paths == ["/api/get"])
    }

    /// Сбой сети — честно и не хранится: панель, открытая снова, спрашивает заново.
    @Test func noNetworkIsSaidHonestlyAndAskedAgain() async throws {
        let r = try rig(.offline)
        let stream = Self.stream()
        r.board.show(stream)
        #expect(await eventually { r.board.state(of: stream) == .failed("Нет сети — текст не загрузился") })
        r.http.answer(.json(Self.synced, status: 200))
        r.board.show(stream)
        #expect(await eventually { r.board.state(of: stream) == .loaded(.synced(Self.lines)) })
        #expect(r.http.paths == ["/api/get", "/api/get"])
        r.board.show(stream)                                       // загружено — больше не спрашиваем
        #expect(r.http.paths.count == 2)
    }

    /// «Нет текста» хранится у трека; «Поискать ещё раз» спрашивает LRCLIB и перезаписывает.
    @Test func notFoundIsKeptAndCanBeAskedAgain() async throws {
        let r = try rig(.json(Self.notFound, status: 404))
        let track = try commit(r.store, "v1")
        let item = LyricsItem(track: track)
        r.board.show(item)
        #expect(await eventually { r.board.state(of: item) == .loaded(.notFound) })
        #expect(r.http.paths == ["/api/get", "/api/search"])
        #expect(try r.store.lyrics(trackID: track.id) == .notFound)
        r.http.answer(.json(Self.synced, status: 200))
        r.board.refresh(item)
        #expect(await eventually { r.board.state(of: item) == .loaded(.synced(Self.lines)) })
        #expect(try r.store.lyrics(trackID: track.id)?.lrclibID == 42)
    }

    /// Первый снимок только запоминается; новый трек получает текст сразу, старый — нет.
    @Test func onlyTracksAddedAfterLaunchAreFetchedAhead() async throws {
        let r = try rig(.json(Self.synced, status: 200))
        let old = try commit(r.store, "v1")
        r.board.libraryChanged([old])
        let new = try commit(r.store, "v2")
        r.board.libraryChanged([new, old])
        #expect(await eventually { r.board.state(of: LyricsItem(track: new)) == .loaded(.synced(Self.lines)) })
        #expect(r.http.paths == ["/api/get"])
        #expect(try r.store.lyrics(trackID: new.id)?.lrclibID == 42)
        #expect(try r.store.lyrics(trackID: old.id) == nil)
        #expect(r.board.state(of: LyricsItem(track: old)) == nil)
    }

    @Test func deletedTrackIsForgotten() async throws {
        let r = try rig(.json(Self.synced, status: 200))
        let track = try commit(r.store, "v1")
        let item = LyricsItem(track: track)
        r.board.libraryChanged([track])
        r.board.show(item)
        #expect(await eventually { r.board.state(of: item) == .loaded(.synced(Self.lines)) })
        try r.store.deleteTrack(id: track.id)
        r.board.libraryChanged([])
        #expect(r.board.state(of: item) == nil)
        #expect(try r.store.lyrics(trackID: track.id) == nil)
    }

    /// Текст пришёл, а в базу не записался — показан, с причиной.
    @Test func lyricsThatDidNotSaveAreShownWithTheReason() async throws {
        let http = FakeLRCLIB(.json(Self.synced, status: 200))
        let lrclib = http.lrclib
        let board = LyricsBoard(sources: LyricsSources(
            fetch: { try await lrclib.lyrics(for: $0) },
            stored: { _ in nil },
            save: { _, trackID in throw LibraryError.trackNotFound(trackID) }))
        let item = LyricsItem(track: libraryTrack("t1", title: "Airbag", video: "v1"))
        board.show(item)
        #expect(await eventually {
            board.state(of: item) == .loaded(.synced(Self.lines),
                                              unsaved: "Текст не сохранился: этого трека уже нет в библиотеке")
        })
    }

    @Test func errorsSpeakRussian() {
        #expect(ErrorText.lyrics(URLError(.notConnectedToInternet)) == "Нет сети — текст не загрузился")
        #expect(ErrorText.lyrics(URLError(.dataNotAllowed)) == "Нет сети — текст не загрузился")
        #expect(ErrorText.lyrics(LyricsError.unreachable) == "LRCLIB не отвечает — проверь сеть")
        #expect(ErrorText.lyrics(LyricsError.unavailable(503)) == "LRCLIB временно недоступен (HTTP 503) — попробуй позже")
        #expect(ErrorText.lyrics(LyricsError.rejected("слишком много запросов — попробуй позже"))
                == "LRCLIB отказал: слишком много запросов — попробуй позже")
        #expect(ErrorText.lyrics(LibraryError.corruptRow("x")) == "Текст не загрузился: в базе библиотеки повреждена запись")
    }
}
