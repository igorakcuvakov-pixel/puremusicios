import Foundation
import Testing
import Core
import Library
import Packer
import Recognizer
@testable import Sourcing
@testable import Downloader

/// Живой Яндекс БЕЗ токена (план 29): `PLASTINKA_LIVE_YANDEX=1 swift test --filter LiveYandexSave`. Анонимно Яндекс
/// отдаёт только 30-секундный отрывок — им и проверяется вся цепочка «сразу в наш формат»: download-info → XML →
/// подпись → загрузка → Packer → CAF Opus. Тот же файл через `DownloadQueue` с длительностью каталога — отказ, а не
/// сохранение. Запросов к Яндексу четыре (карточка, download-info, XML, файл); токен не нужен и не читается.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["PLASTINKA_LIVE_YANDEX"] == "1",
                "нужна сеть: PLASTINKA_LIVE_YANDEX=1"), .cleansTemp)
struct LiveYandexSaveTests {
    /// Источник, который отдаёт заранее добытую ссылку (resolve уже сделан анонимно).
    struct Resolved: MusicSource {
        let stream: ResolvedStream
        var provider: Provider { .yandex }
        func search(_ query: String) async throws -> [Candidate] { [] }
        func resolve(providerID: String) async throws -> ResolvedStream { stream }
    }

    @Test func anonymousPreviewPacksIntoCAFButIsNeverSavedAsTheTrack() async throws {
        let id = "38633712"                                            // КИНО — Группа крови, 3:55
        let source = YandexSource(token: { nil })
        let catalogMs = try await source.catalogDuration(id)
        let options = try YandexAudio.options(try await source.json(YandexSource.url("tracks/\(id)/download-info"),
                                                                    token: nil))
        let preview = try #require(options.first { $0.preview && $0.codec == "mp3" })
        let location = try YandexAudio.location(xml: try await source.body(preview.infoURL, token: nil))
        let stream = ResolvedStream(url: try YandexAudio.directURL(location),
                                    source: SourceInfo(codec: .mp3, container: .mp3, kbps: preview.kbps, lossless: false,
                                                       sampleRate: 0),
                                    formatID: "mp3-\(preview.kbps)", contentLength: nil,
                                    durationSeconds: Double(catalogMs) / 1_000, fileExtension: "mp3")

        // 1. Настоящая загрузка (редирект на strm.yandex.net) тем же StreamFetcher, без токена и cookie.
        let raw = TempFiles.url("yandex-preview", suffix: ".mp3")
        let bytes = try await StreamFetcher().fetch(stream, to: raw)
        let probed = try SourceProbe.inspect(raw)
        print("LIVE yandex preview: \(bytes) байт, \(probed.codec.rawValue) \(probed.kbps) кбит/с, каталог \(catalogMs) мс")
        #expect(probed.codec == .mp3)

        // 2. Сразу в наш формат: MP3 → Opus/CAF (ступень «Эконом»: 64 × 5 ≤ 128 × 4).
        let packed = try Packer().pack(raw: raw, source: stream.source, step: .economy,
                                       outputBase: TempFiles.url("yandex-preview-out"))
        TempFiles.current?.add(packed.url)
        print("LIVE yandex packed: \(packed.url.lastPathComponent) \(packed.codec.rawValue) \(packed.kbps) кбит/с, "
              + "\(packed.durationSeconds) с")
        #expect(packed.codec == .opus)
        #expect(packed.plan == .encode(nominalKbps: 64))
        #expect(packed.url.pathExtension == "caf")
        #expect(abs(packed.durationSeconds - 30) < 1)

        // 3. Тот же файл через очередь с длительностью каталога — отказ, библиотека пуста.
        let store = try LibraryStore(paths: StoragePaths(root: TempFiles.url("yandex-preview-lib")))
        let file = try Data(contentsOf: raw)
        let queue = DownloadQueue(source: Resolved(stream: stream), store: store, covers: CoverStore(paths: store.paths),
                                  fetcher: StreamFetcher(transport: rangeServer(file)),
                                  imageTransport: imageServer(redPNG()), step: .economy, maxConcurrent: 1)
        let candidate = Candidate(provider: .yandex, providerID: id, title: "Группа крови", artist: "КИНО", album: "Легенда",
                                  durationSeconds: catalogMs / 1_000, thumbnailURL: nil)
        let states = await collect(await queue.save(candidate))
        #expect(states.last == .failed(.corruptSource))
        #expect(try store.allTracks().isEmpty)
    }
}
