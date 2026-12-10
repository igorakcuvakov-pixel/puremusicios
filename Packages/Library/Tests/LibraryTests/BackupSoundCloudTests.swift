import Foundation
import GRDB
import Testing
import Core
@testable import Library

/// Копия и трек, сохранённый с SoundCloud (план 30): форма записи источника не меняется — `soundcloud` переносится
/// как есть, перекачивается по паспорту (`download_job` с провайдером `soundcloud`), ссылка — soundcloud.com/<путь>.
@Suite(.serialized, .cleansTemp)
struct BackupSoundCloudTests {
    static let providerID = "199428706/daft-punk-id/daft-punk-one-more-time"

    @Test func soundcloudTrackRoundTripsAndRedownloadsFromSoundCloud() throws {
        let a = try backupStore("sc-a")
        let date = Date(timeIntervalSince1970: 1_780_000_000)
        let soundcloudID = try addTrack(a, title: "One More Time", artist: "Daft Punk", album: nil, provider: .soundcloud,
                                        providerID: Self.providerID, at: date)
        try addTrack(a, title: "Airbag", artist: "Radiohead", album: "OK Computer", providerID: "yt0airbag01",
                     at: date.addingTimeInterval(60))

        // Только данные: файлов в копии нет — трек должен встать в очередь перекачки с SoundCloud.
        let folder = try LibraryExporter.export(store: a, level: .data, into: TempFiles.url("sc-out"))
        let package = try BackupPackage.open(folder, scratch: TempFiles.url("sc-scratch"))
        let source = try #require(package.backup.sources.first { $0.trackId == soundcloudID })
        #expect(source == BackupSource(trackId: soundcloudID, provider: "soundcloud", providerId: Self.providerID,
                                       url: "https://soundcloud.com/daft-punk-id/daft-punk-one-more-time",
                                       redownloadable: true))

        let b = try backupStore("sc-b")
        let report = try b.importBackup(package, mode: .replace)
        #expect(report.summary.unsourced.isEmpty)
        let jobs = try b.db.read { db in
            try Row.fetchAll(db, sql: "SELECT provider, provider_id, intent, state FROM download_job ORDER BY provider")
        }
        #expect(jobs.map { "\($0["provider"] as String):\($0["provider_id"] as String)" }
                == ["soundcloud:\(Self.providerID)", "youtube:yt0airbag01"])
        #expect(jobs.allSatisfy { ($0["intent"] as String) == "backup" && ($0["state"] as String) == "queued" })
        let pending = try #require(try b.pendingTracks().first { $0.provider == .soundcloud })
        #expect(pending.providerID == Self.providerID)
        #expect(pending.title == "One More Time")
        #expect(pending.artistName == "Daft Punk")

        // Полный уровень: файл едет с копией, паспорт остаётся SoundCloud.
        let full = try LibraryExporter.export(store: a, level: .full, into: TempFiles.url("sc-full"))
        let c = try backupStore("sc-c")
        _ = try c.importBackup(try BackupPackage.open(full, scratch: TempFiles.url("sc-full-scratch")), mode: .replace)
        let restored = try #require(try c.allTracks().first { $0.providerID == Self.providerID })
        #expect(restored.provider == .soundcloud)
        #expect(try c.downloadJobCounts().total == 0)
    }

    @Test func soundcloudSourceIsRedownloadableAndLinked() {
        #expect(LibraryStore.isRedownloadable("soundcloud"))
        #expect(LibraryStore.sourceURL(provider: "soundcloud", providerID: Self.providerID)
                == "https://soundcloud.com/daft-punk-id/daft-punk-one-more-time")
        // Без пути страницы ссылки нет — честно, а не выдуманная.
        #expect(LibraryStore.sourceURL(provider: "soundcloud", providerID: "199428706") == nil)
    }
}
