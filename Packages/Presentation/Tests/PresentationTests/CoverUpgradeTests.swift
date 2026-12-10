import Foundation
import Synchronization
import Testing
import Core
import Library
import Recognizer
@testable import Presentation

/// «Подобрать обложки» (план 04, задача 6): кадры видео меняются на обложки там, где совпадение уверенное.
@MainActor
struct CoverUpgradeTests {
    static func frame(_ id: String, title: String, artist: String?, ms: Int = 225_000,
                      scope: CoverScope? = nil) -> VideoFrameCover {
        VideoFrameCover(track: .sample(id: id, title: title, artist: artist, ms: ms), scope: scope ?? .track(id))
    }

    static func song(_ title: String, artist: String, seconds: Int, cover: String?) -> MetaCandidate {
        MetaCandidate(source: .itunes, title: title, artist: artist, album: title, year: 1989, durationSeconds: seconds,
                      coverURL: cover.map { URL(string: "https://img.test/\($0)")! })
    }

    /// Пять треков: два уверенных, сомнительный, без сети, уверенный без скачанной обложки.
    static func fiveFrames(_ fake: FakeRecognition) {
        fake.setFrames([
            frame("a", title: "КИНО – Звезда по имени Солнце (Official Video)", artist: "KINO official"),
            frame("b", title: "Группа крови", artist: "Кино", ms: 285_000, scope: .album("al-b")),
            frame("c", title: "Пачка сигарет", artist: "Кино", ms: 266_000),
            frame("d", title: "Кукушка", artist: "Кино", ms: 400_000),
            frame("e", title: "Перемен", artist: "Кино", ms: 296_000),
        ])
        fake.answer("Звезда по имени Солнце", Lookup(candidates: [song("Звезда по имени Солнце", artist: "Кино", seconds: 225, cover: "a")], failures: [:]))
        fake.answer("Группа крови", Lookup(candidates: [song("Группа крови", artist: "Кино", seconds: 286, cover: "b")], failures: [:]))
        fake.answer("Пачка сигарет", Lookup(candidates: [song("Пачка сигарет", artist: "Кино", seconds: 200, cover: "c")], failures: [:]))
        fake.answer("Кукушка", Lookup(candidates: [], failures: [.itunes: "нет сети", .musicbrainz: "нет сети", .deezer: "нет сети"]))
        fake.answer("Перемен", Lookup(candidates: [song("Перемен", artist: "Кино", seconds: 296, cover: "e")], failures: [:]))
        fake.failDownload(URL(string: "https://img.test/e")!, LookupError.http(404))
    }

    @Test func confidentOnesAreReplacedTheRestSkipped() async {
        let fake = FakeRecognition()
        Self.fiveFrames(fake)
        let board = RecognitionBoard(dependencies: fake.dependencies)
        let report = await board.upgradeVideoFrameCovers()
        #expect(report == UpgradeReport(replaced: 2, skipped: 3, offline: 1, stopped: false))
        #expect(fake.covers.map(\.0.sha256) == ["a", "b"])
        #expect(fake.covers.map(\.0.source) == [.itunes, .itunes])
        #expect(fake.covers.map(\.1) == [.track("a"), .album("al-b")])
        #expect(fake.applied.isEmpty && fake.needsReview.isEmpty)   // поля не трогаем — только обложки
        #expect(board.upgradeReport == report && !board.isUpgrading)
        #expect(board.upgradeProgress == UpgradeProgress(done: 5, total: 5, replaced: 2))
        #expect(report.summary == "Заменено 2, не нашлось 3 (нет сети — 1)")
    }

    @Test func tracksOfOneAlbumAreUpgradedOnce() async {
        let fake = FakeRecognition()
        fake.setFrames([
            Self.frame("x", title: "Группа крови", artist: "Кино", ms: 285_000, scope: .album("al")),
            Self.frame("y", title: "Закрой за мной дверь", artist: "Кино", ms: 260_000, scope: .album("al")),
        ])
        fake.answer("Группа крови", Lookup(candidates: [Self.song("Группа крови", artist: "Кино", seconds: 285, cover: "b")], failures: [:]))
        let board = RecognitionBoard(dependencies: fake.dependencies)
        let report = await board.upgradeVideoFrameCovers()
        #expect(report.replaced == 1 && report.skipped == 0)
        #expect(fake.lookups == ["Группа крови"])
    }

    @Test func stopWorksBetweenTracks() async {
        let fake = FakeRecognition(held: true)
        Self.fiveFrames(fake)
        let board = RecognitionBoard(dependencies: fake.dependencies)
        let run = Task { await board.upgradeVideoFrameCovers() }
        #expect(await eventually { fake.lookups.count == 1 && board.isUpgrading })
        #expect(board.upgradeProgress == UpgradeProgress(done: 0, total: 5, replaced: 0))
        board.cancelUpgrade()
        fake.release()
        let report = await run.value
        #expect(report == UpgradeReport(replaced: 1, skipped: 0, offline: 0, stopped: true))
        #expect(fake.lookups.count == 1)
        #expect(report.summary == "Остановлено. Заменено 1, не нашлось 0")
    }

    @Test func nothingToReplaceIsSaidSo() async {
        let board = RecognitionBoard(dependencies: FakeRecognition().dependencies)
        let report = await board.upgradeVideoFrameCovers()
        #expect(report == UpgradeReport(replaced: 0, skipped: 0, offline: 0, stopped: false))
        #expect(report.summary == "Кадров из видео нет — менять нечего")
    }

    @Test func musicBrainzStaysUnderItsLimitAcrossTheSeries() async throws {
        let net = TimedNet()
        let lookup = MetadataLookup(transport: net.transport, limiter: RateLimiter(interval: .milliseconds(20)))
        let fake = FakeRecognition()
        fake.setFrames((0..<4).map { Self.frame("t\($0)", title: "Песня \($0)", artist: "Кино") })
        var deps = fake.dependencies
        deps.lookup = { title, artist, seconds in await lookup.candidates(title: title, artist: artist, seconds: seconds) }
        let board = RecognitionBoard(dependencies: deps)
        let started = ContinuousClock.now
        _ = await board.upgradeVideoFrameCovers()
        let times = net.times(host: "musicbrainz.org").sorted()
        #expect(times.count == 4)
        for (i, t) in times.enumerated() { #expect(t - started >= .milliseconds(20) * i) }
    }
}

/// Сеть, которая на всё отвечает пустым JSON и запоминает время запросов по хостам.
final class TimedNet: Sendable {
    private let log = Mutex<[(String, ContinuousClock.Instant)]>([])

    func times(host: String) -> [ContinuousClock.Instant] { log.withLock { $0.filter { $0.0 == host }.map(\.1) } }

    var transport: Transport {
        { [self] request in
            let url = request.url!
            log.withLock { $0.append((url.host() ?? "", .now)) }
            return (Data("{}".utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    }
}
