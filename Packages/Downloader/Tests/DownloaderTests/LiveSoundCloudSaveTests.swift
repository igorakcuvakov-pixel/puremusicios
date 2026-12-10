import Foundation
import Testing
import Core
import Library
import Packer
import Recognizer
@testable import Sourcing
@testable import Downloader

/// Живой SoundCloud (план 30): `PLASTINKA_LIVE=1 swift test --filter LiveSoundCloud` — ТОЛЬКО с фильтром: голый
/// `PLASTINKA_LIVE=1` позвал бы живые тесты YouTube (`LiveFetchTests`), а в YouTube с этого Mac ходить нельзя.
/// Поиск → самый короткий полный трек 1–4 мин → настоящий `DownloadQueue` (`SoundCloudSource` + `StreamFetcher`,
/// «Прозрачно») → CAF Opus 128, длительность ±1 с, паспорт `soundcloud`. Запросы: страница и 1–2 скрипта (ключ),
/// поиск, карточка, ссылка, плейлист, части звука, обложка; ни cookie, ни входа.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["PLASTINKA_LIVE"] == "1", "нужна сеть: PLASTINKA_LIVE=1"),
       .cleansTemp)
struct LiveSoundCloudSaveTests {
    @Test func publicTrackIsSavedIntoOpusCAF() async throws {
        let source = SoundCloudSource()
        let offers = try await source.searchOffers("lofi hip hop beat")
        let full = offers.filter { (60...240).contains($0.candidate.durationSeconds ?? 0) }
        let offer = try #require(full.min { ($0.candidate.durationSeconds ?? 0) < ($1.candidate.durationSeconds ?? 0) })
        print("LIVE soundcloud pick: \(offer.candidate.providerID) «\(offer.candidate.title)» "
              + "\(offer.candidate.artist ?? "—") \(offer.candidate.durationSeconds ?? 0) с")

        let store = try LibraryStore(paths: StoragePaths(root: TempFiles.url("sc-live-lib")))
        let queue = DownloadQueue(source: source, store: store, covers: CoverStore(paths: store.paths),
                                  step: .transparent, maxConcurrent: 1)
        let started = Date()
        let states = await collect(await queue.save(offer.candidate))
        guard case .done(let trackID)? = states.last else {
            Issue.record("не сохранилось: \(String(describing: states.last))")
            return
        }
        let details = try #require(try store.trackDetails(id: trackID))
        let fileURL = store.paths.musicDir.appending(path: (details.fileRelativePath as NSString).lastPathComponent)
        print("LIVE soundcloud saved: источник \(details.source.codec.rawValue) \(details.source.container.rawValue) "
              + "\(details.source.kbps) кбит/с → \(details.codec.rawValue) \(details.kbps) кбит/с \(details.mode.rawValue), "
              + "\(details.sizeBytes) байт, \(details.durationMs) мс, \(String(format: "%.1f", Date().timeIntervalSince(started))) с, "
              + "\(fileURL.lastPathComponent)")
        #expect(details.provider == .soundcloud)
        #expect(details.providerID == offer.candidate.providerID)
        #expect(details.codec == .opus)
        #expect(details.mode == .encode)
        #expect(details.kbps == 128)
        #expect(details.fileRelativePath.hasSuffix(".caf"))
        // Полный трек, а не 30-секундный отрывок: длительность — как в карточке (full_duration), ±1 с.
        #expect(abs(Double(details.durationMs) / 1_000 - Double(offer.candidate.durationSeconds ?? 0)) <= 1)
        #expect(details.durationMs > 60_000)
        #expect(try files(in: store.paths.stagingDir).isEmpty)
    }
}
