import Foundation
import GRDB
import Testing
import Core
import Downloader
@testable import Library
import Sourcing
@testable import Presentation

/// План 29: импорт, когда Яндекс отдаёт звук. Новый трек — сам с собой (`yandex:<id>`, без поиска YouTube) и в очередь
/// Яндекса; уже сохранённое не качается второй раз; Плюс и вход — по аккаунту и по ответам загрузок.
@MainActor
@Suite(.serialized, .cleansTemp)
struct YandexAudioImportTests {
    /// Переключатель «Яндекс отдаёт звук» (в приложении — снимок «Источников»).
    @MainActor final class Switch {
        var on: Bool
        init(_ on: Bool) { self.on = on }
    }

    struct Rig {
        let store: LibraryStore
        let fake: FakeDownloads
        let lists: LibraryLists
        let yandex: FakeYandex
        let vault: MemoryVault
        let audio: Switch
        let importer: YandexImport
    }

    func rig(youtube: Bool = true, audio: Bool = true, token: String? = "y0_FIXTURE") throws -> Rig {
        let store = try LibraryStore(paths: StoragePaths(root: TempFiles.url("yandex-audio-import")))
        let fake = FakeDownloads()
        let board = SaveBoard(downloads: fake.downloads)
        let t0 = YandexImportTests.t0
        let lists = LibraryLists(store: store, board: board, now: { t0 })
        let jobs = DownloadJobs(store: store, board: board, now: { t0 })
        let yandex = FakeYandex(library: YandexImportTests.library, songs: YandexImportTests.songs)
        let vault = MemoryVault(token)
        let flag = Switch(audio)
        let importer = YandexImport(store: store, jobs: jobs, vault: vault, services: yandex.services,
                                    youtubeEnabled: { youtube }, yandexAudio: { flag.on }, matchConcurrency: 1,
                                    now: { t0 })
        return Rig(store: store, fake: fake, lists: lists, yandex: yandex, vault: vault, audio: flag, importer: importer)
    }

    /// provider:provider_id:intent задач очереди, по порядку ключа.
    func jobs(_ store: LibraryStore) throws -> [String] {
        try store.db.read { db in
            try Row.fetchAll(db, sql: "SELECT provider, provider_id, intent FROM download_job ORDER BY provider, provider_id")
                .map { "\($0["provider"] as String):\($0["provider_id"] as String):\($0["intent"] as String)" }
        }
    }

    /// Скачанный трек, как его оставляет DownloadQueue.
    func commit(_ store: LibraryStore, provider: Provider, id: String, title: String, artist: String,
                seconds: Int) throws -> String {
        let name = UUID().uuidString.lowercased()
        let url = FileNaming.temporaryURL(base: store.paths.musicDir.appending(path: name), ext: "caf")
        try Data(repeating: 7, count: 1_000).write(to: url)
        let version = PackedVersion(id: name, temporaryURL: url, codec: .opus, kbps: 137, mode: .remux, step: .transparent,
                                    sizeBytes: 1_000, loudnessLUFS: -9, peakDB: -0.5, gainDB: -5)
        let passport = Passport(provider: provider, providerID: id,
                                source: SourceInfo(codec: .opus, container: .webm, kbps: 137, lossless: false,
                                                   sampleRate: 48_000),
                                fetchedAt: YandexImportTests.t0)
        return try store.commitVersion(version, newTrack: NewTrack(title: title, artistName: artist, albumTitle: nil,
                                                                   durationMs: seconds * 1_000, passport: passport,
                                                                   cover: nil))
    }

    @Test func importWithYandexMatchesTracksToThemselvesWithoutSearch() async throws {
        let r = try rig()
        await r.importer.run()
        #expect(r.importer.phase == .finished("Готово. Треков: 4, в «Мне нравится»: 3, плейлистов: 1. "
                                              + "Сразу: 4, проверь: 0, не найдено: 0. Не открылись плейлисты: «Скрытый»."))
        #expect(r.yandex.queries.isEmpty)                                   // YouTube не спрашивали
        #expect(r.importer.review.isEmpty && r.importer.notFound.isEmpty)
        let pending = try r.store.pendingTracks()
        #expect(pending.map(\.provider) == [.yandex, .yandex, .yandex, .yandex])
        let blood = try #require(pending.first { $0.providerID == "A" })
        #expect(blood.title == "Группа крови")
        #expect(blood.artistName == "Кино")
        #expect(blood.albumTitle == "Альбом A")
        #expect(blood.thumbnailURL?.absoluteString == "https://avatars.yandex.net/get-music-content/A/400x400")
        #expect(try r.store.shelf().liked.map(\.title) == ["Группа крови", "Кукушка", "Пачка сигарет"])
        #expect(try jobs(r.store) == ["yandex:A:yandex", "yandex:B:yandex", "yandex:C:yandex", "yandex:D:yandex"])
        // Окно очереди — три; качаются свежие лайки первыми.
        #expect(await eventually {
            Set(r.fake.calls) == ["save:A@download-jobs", "save:B@download-jobs", "save:C@download-jobs"]
        })
    }

    @Test func importWorksWithYouTubeOffWhenYandexWorks() async throws {
        let r = try rig(youtube: false)
        await r.importer.run()
        #expect(r.importer.summary.auto == 4)
        #expect(r.yandex.queries.isEmpty)
        await r.importer.searchAgain()
        #expect(r.importer.phase == .finished("Поиск заново закончен. Не найдено: 0."))

        let off = try rig(youtube: false, audio: false)
        await off.importer.run()
        #expect(off.importer.phase == .failed(YandexImport.youtubeOff))
        await off.importer.searchAgain()
        #expect(off.importer.phase == .failed(YandexImport.youtubeOff))
    }

    /// Ничего не качается второй раз: трек, уже сохранённый с YouTube, кладётся как есть; сопоставленное раньше
    /// с YouTube не трогается; «Не найдено» после «Искать снова» идёт через Яндекс.
    @Test func alreadySavedAreNotRequeued() async throws {
        let r = try rig()
        let saved = try commit(r.store, provider: .youtube, id: "ytSaved", title: "Группа крови", artist: "Кино",
                               seconds: 286)
        await r.importer.run()
        let liked = try r.store.shelf().liked
        #expect(liked.first?.id == saved)
        #expect(liked.first?.isPending == false)
        #expect(try jobs(r.store) == ["yandex:B:yandex", "yandex:C:yandex", "yandex:D:yandex"])
        #expect(!r.fake.calls.contains("save:A@download-jobs"))

        // Раньше импорт шёл через YouTube: A, D — YouTube, B — «Проверь», C — «Не найдено». Включили Яндекс —
        // «Подтянуть новое» ничего не перекачивает.
        let old = try rig(audio: false)
        await old.importer.run()
        let before = try jobs(old.store)
        #expect(before == ["youtube:ytA:yandex", "youtube:ytD:yandex"])
        old.audio.on = true
        await old.importer.run()
        #expect(try jobs(old.store) == before)
        #expect(old.importer.review.map(\.id) == ["B"])
        await old.importer.searchAgain()
        #expect(try jobs(old.store) == ["yandex:C:yandex"] + before)
        #expect(old.importer.notFound.isEmpty)
    }

    @Test func noPlusEventTurnsAudioOff() async throws {
        // Аккаунт о Плюсе молчит (как в фикстуре): только отрывок → аккаунт спрошен → Плюса нет.
        let r = try rig()
        #expect(r.importer.audioAccess == .ready)                           // Плюс неизвестен — пробуем
        await r.importer.noteAudio(.plus(false))
        #expect(r.importer.audioAccess == .noPlus)
        #expect(r.importer.login == "plastinka.test")                       // аккаунт спрошен
        await r.importer.noteAudio(.plus(true))                             // полный файл — Плюс есть
        #expect(r.importer.audioAccess == .ready)

        // Плюс подтверждён аккаунтом: отрывок одного трека (ограничен правообладателем) его не снимает.
        var plus = YandexImportTests.library
        plus.account.hasPlus = true
        let subscriber = try rig()
        subscriber.yandex.set(library: plus, song: "—", rows: [])
        await subscriber.importer.checkAccount()
        await subscriber.importer.noteAudio(.plus(false))
        #expect(subscriber.importer.audioAccess == .ready)

        // Аккаунт без Плюса: узнаётся при входе и при проверке; проверка — раз за запуск.
        var none = YandexImportTests.library
        none.account.hasPlus = false
        let fresh = try rig(token: nil)
        fresh.yandex.set(library: none, song: "—", rows: [])
        await fresh.importer.signIn(token: "y0_GOOD")
        #expect(fresh.importer.audioAccess == .noPlus)
        let later = try rig()
        later.yandex.set(library: none, song: "—", rows: [])
        await later.importer.checkAccount()
        #expect(later.importer.audioAccess == .noPlus)
        await later.importer.noteAudio(.plus(true))
        await later.importer.checkAccount()                                 // второй раз аккаунт не спрашивается
        #expect(later.importer.audioAccess == .ready)
        later.importer.signOut()
        #expect(later.importer.audioAccess == .signedOut)
    }

    @Test func unauthorizedEventSignsOut() async throws {
        let r = try rig()
        await r.importer.noteAudio(.unauthorized)
        #expect(!r.importer.isSignedIn)
        #expect(try r.vault.token() == nil)
        #expect(r.importer.audioAccess == .signedOut)

        let revoked = try rig()
        revoked.yandex.rejectToken()
        await revoked.importer.checkAccount()
        #expect(!revoked.importer.isSignedIn)
        #expect(try revoked.vault.token() == nil)
    }
}
