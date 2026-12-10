import Foundation
import GRDB
import Testing
import Core
@testable import Library

/// Копия и трек, сохранённый с Яндекса (план 29): форма записи источника не меняется — `yandex` переносится как есть,
/// перекачивается по паспорту (`download_job` с провайдером `yandex`), ссылка — music.yandex.ru.
@Suite(.serialized, .cleansTemp)
struct BackupYandexTests {
    @Test func yandexTrackRoundTripsAndRedownloadsFromYandex() throws {
        let a = try backupStore("ya-a")
        let date = Date(timeIntervalSince1970: 1_780_000_000)
        let yandexID = try addTrack(a, title: "Группа крови", artist: "КИНО", album: "Легенда", provider: .yandex,
                                    providerID: "38633712", artists: [ArtistCredit(name: "КИНО")], at: date)
        try addTrack(a, title: "Airbag", artist: "Radiohead", album: "OK Computer", providerID: "yt0airbag01",
                     at: date.addingTimeInterval(60))

        // Только данные: файлов в копии нет — трек должен встать в очередь перекачки с Яндекса.
        let folder = try LibraryExporter.export(store: a, level: .data, into: TempFiles.url("ya-out"))
        let package = try BackupPackage.open(folder, scratch: TempFiles.url("ya-scratch"))
        let source = try #require(package.backup.sources.first { $0.trackId == yandexID })
        #expect(source == BackupSource(trackId: yandexID, provider: "yandex", providerId: "38633712",
                                       url: "https://music.yandex.ru/track/38633712", redownloadable: true))

        let b = try backupStore("ya-b")
        let report = try b.importBackup(package, mode: .replace)
        #expect(report.summary.unsourced.isEmpty)
        let jobs = try b.db.read { db in
            try Row.fetchAll(db, sql: "SELECT provider, provider_id, intent, state FROM download_job ORDER BY provider")
        }
        #expect(jobs.map { "\($0["provider"] as String):\($0["provider_id"] as String)" }
                == ["yandex:38633712", "youtube:yt0airbag01"])
        #expect(jobs.allSatisfy { ($0["intent"] as String) == "backup" && ($0["state"] as String) == "queued" })
        let pending = try #require(try b.pendingTracks().first { $0.provider == .yandex })
        #expect(pending.providerID == "38633712")
        #expect(pending.title == "Группа крови")
        #expect(pending.artistName == "КИНО")
        #expect(pending.albumTitle == "Легенда")

        // Полный уровень: файл едет с копией, паспорт остаётся яндексовым.
        let full = try LibraryExporter.export(store: a, level: .full, into: TempFiles.url("ya-full"))
        let c = try backupStore("ya-c")
        _ = try c.importBackup(try BackupPackage.open(full, scratch: TempFiles.url("ya-full-scratch")), mode: .replace)
        let restored = try #require(try c.allTracks().first { $0.providerID == "38633712" })
        #expect(restored.provider == .yandex)
        #expect(try c.downloadJobCounts().total == 0)
    }

    @Test func yandexSourceIsRedownloadableAndLinked() {
        #expect(LibraryStore.isRedownloadable("yandex"))
        #expect(LibraryStore.sourceURL(provider: "yandex", providerID: "38633712") == "https://music.yandex.ru/track/38633712")
    }
}
