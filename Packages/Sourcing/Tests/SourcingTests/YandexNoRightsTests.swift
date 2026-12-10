import Foundation
import Testing
import Core
@testable import Sourcing

/// Трек Яндекса без прав в регионе (`available: false`, «no-rights») — тот же трек в другом выпуске (yfall).
/// Ответы каталога — выдуманные фикстуры той же формы, что у живых; в сеть тесты не ходят.
struct YandexNoRightsTests {
    static func card(_ id: Int, title: String = "Welcome to the Party", artist: String = "Diplo", ms: Int = 201_000,
                     available: Bool, album: String = "Альбом") -> String {
        """
        {"id": \(id), "realId": "\(id)", "title": "\(title)", "available": \(available), "durationMs": \(ms),
         "artists": [{"id": 1, "name": "\(artist)"}], "albums": [{"id": \(id + 7), "title": "\(album)", "year": 2018}]}
        """
    }

    static func server(results: [String], searches: Counter = Counter()) -> YandexAudioServer {
        YandexAudioServer { url in
            let path = url.path()
            if path == "/tracks/41159948" {
                return (Data("{\"result\": [\(card(41159948, available: false))]}".utf8), 200)
            }
            if path == "/search" {
                searches.bump()
                return (Data("{\"result\": {\"tracks\": {\"results\": [\(results.joined(separator: ","))]}}}".utf8), 200)
            }
            if path == "/tracks/50000001/download-info" { return (try? Fixture.data("yandex-download-info-full")).map { ($0, 200) } }
            if path.hasPrefix("/get-mp3/FIXTURE-") { return (try? YandexAudioServer.xml()).map { ($0, 200) } }
            return nil
        }
    }

    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        func bump() { lock.lock(); n += 1; lock.unlock() }
        var value: Int { lock.lock(); defer { lock.unlock() }; return n }
    }

    func source(_ server: YandexAudioServer) -> YandexSource {
        YandexSource(token: { "y0_FIXTURE" }, transport: server.transport)
    }

    /// Сборник с тем же названием, исполнителем и длительностью ±2 с — берётся; в паспорт идёт его id.
    @Test func availableOtherReleaseIsUsed() async throws {
        let counter = Counter()
        let server = Self.server(results: [
            Self.card(41159948, available: false),                                   // тот же, без прав
            Self.card(50000009, artist: "Другой", available: true),                  // другой исполнитель
            Self.card(50000008, ms: 207_000, available: true),                       // длительность мимо
            Self.card(50000007, title: "Welcome to the Party (Live)", available: true),
            Self.card(50000001, ms: 202_500, available: true, album: "Сборник"),     // подходит
        ], searches: counter)
        let stream = try await source(server).resolve(providerID: "41159948")
        #expect(stream.substitutedProviderID == "50000001")
        #expect(stream.durationSeconds == 202.5)                                      // длительность — выпуска-замены
        #expect(counter.value == 1)                                                   // один запрос поиска
        #expect(server.paths.contains("/tracks/50000001/download-info"))
        #expect(!server.paths.contains("/tracks/41159948/download-info"))
    }

    /// Замены нет (другой исполнитель, мимо по длительности, тоже без прав) — как раньше: `gone`, файл не просили.
    @Test func noAlternativeStillGone() async throws {
        let counter = Counter()
        let server = Self.server(results: [
            Self.card(41159948, available: false),
            Self.card(50000009, artist: "Другой", available: true),
            Self.card(50000008, ms: 207_000, available: true),
            Self.card(50000006, available: false),
        ], searches: counter)
        let yandex = source(server)
        await #expect(throws: SourceAccessError.gone(.yandex)) { try await yandex.resolve(providerID: "41159948") }
        #expect(!server.paths.contains { $0.hasSuffix("/download-info") })
        // Повтор не стучится в поиск снова.
        await #expect(throws: SourceAccessError.gone(.yandex)) { try await yandex.resolve(providerID: "41159948") }
        #expect(counter.value == 1)
    }

    @Test func sameRecordingRule() {
        let lost = YandexTrack(id: "1", albumID: nil, title: "Human", version: nil, artists: ["Rag'n'Bone Man"],
                               albumTitle: nil, year: nil, durationMs: 200_000, coverURL: nil)
        func other(_ id: String, _ title: String = "Human", artist: String = "Rag'n'Bone Man", ms: Int = 201_900)
            -> YandexTrack {
            YandexTrack(id: id, albumID: nil, title: title, version: nil, artists: [artist], albumTitle: nil, year: nil,
                        durationMs: ms, coverURL: nil)
        }
        #expect(YandexSource.isSameRecording(lost, other("2")))
        #expect(YandexSource.isSameRecording(lost, other("2", "HUMAN")))
        #expect(!YandexSource.isSameRecording(lost, other("1")))                      // он же
        #expect(!YandexSource.isSameRecording(lost, other("2", ms: 202_100)))
        #expect(!YandexSource.isSameRecording(lost, other("2", artist: "Rory")))
    }
}
