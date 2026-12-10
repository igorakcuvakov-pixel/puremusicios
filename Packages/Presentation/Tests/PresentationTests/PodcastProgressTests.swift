import Foundation
import Testing
@testable import Presentation

/// План 26: когда писать продолжение подкаста — по снимкам плеера.
struct PodcastProgressTests {
    typealias Snap = PodcastProgress.Snapshot

    static func snap(_ id: String?, _ elapsed: Double, playing: Bool = true, duration: Double? = 4_350) -> Snap {
        Snap(trackID: id, elapsed: elapsed, duration: duration, isPlaying: playing)
    }

    @Test func savesEveryTenSecondsOfPlayAndOnPause() {
        var progress = PodcastProgress()
        #expect(progress.observe(Self.snap("talk", 1_500)) == [.position(trackID: "talk", seconds: 1_500)])
        #expect(progress.observe(Self.snap("talk", 1_505)).isEmpty)
        #expect(progress.observe(Self.snap("talk", 1_509.5)).isEmpty)
        #expect(progress.observe(Self.snap("talk", 1_510)) == [.position(trackID: "talk", seconds: 1_510)])
        // Пауза — сразу; стоит на паузе — больше ничего.
        #expect(progress.observe(Self.snap("talk", 1_513, playing: false))
                == [.position(trackID: "talk", seconds: 1_513)])
        #expect(progress.observe(Self.snap("talk", 1_513, playing: false)).isEmpty)
        // Перемотал на паузе и ушёл в фон — дописать.
        #expect(progress.observe(Self.snap("talk", 2_000, playing: false)).isEmpty)
        #expect(progress.flush() == [.position(trackID: "talk", seconds: 2_000)])
        #expect(progress.flush().isEmpty)
    }

    @Test func changeOfTrackSettlesThePrevious() {
        var progress = PodcastProgress()
        _ = progress.observe(Self.snap("talk", 100))
        _ = progress.observe(Self.snap("talk", 104))
        // Следующий — песня (не подкаст): подкаст дописан на 104.
        #expect(progress.observe(Self.snap(nil, 0)) == [.position(trackID: "talk", seconds: 104)])
        #expect(progress.observe(Self.snap(nil, 30)).isEmpty)
        // Тапнул подкаст и через 2 с ушёл — меньше 5 с не пишется.
        _ = progress.observe(Self.snap("lecture", 0))
        #expect(progress.observe(Self.snap("lecture", 2)).isEmpty)
        #expect(progress.observe(Self.snap("chat", 0)).isEmpty)
    }

    @Test func finishingMarksPlayedOnce() {
        var progress = PodcastProgress()
        _ = progress.observe(Self.snap("talk", 4_300))
        // До конца ≤ 30 с — «прослушано» (позиция снимается), один раз.
        #expect(progress.observe(Self.snap("talk", 4_321)) == [.played(trackID: "talk")])
        #expect(progress.observe(Self.snap("talk", 4_340)).isEmpty)
        #expect(progress.observe(Self.snap("talk", 4_349, playing: false)).isEmpty)
        #expect(progress.flush().isEmpty)
        // Слушает заново с начала — снова позиции (и «прослушано» снимет база).
        #expect(progress.observe(Self.snap("talk", 0)).isEmpty)
        #expect(progress.observe(Self.snap("talk", 6)) == [.position(trackID: "talk", seconds: 6)])
    }

    @Test func edgeOfTheFinishWindowAndUnknownLength() {
        var progress = PodcastProgress()
        _ = progress.observe(Self.snap("talk", 4_000))
        // До конца 31 с — ещё позиция (по 10-секундному правилу); следом другой трек — повтора нет.
        #expect(progress.observe(Self.snap("talk", 4_319)) == [.position(trackID: "talk", seconds: 4_319)])
        #expect(progress.observe(Self.snap("next", 0)).isEmpty)
        // Ровно 30 с до конца — уже «прослушано», и при смене трека — не второй раз.
        var finished = PodcastProgress()
        #expect(finished.observe(Self.snap("talk", 4_320)) == [.played(trackID: "talk")])
        #expect(finished.observe(Self.snap(nil, 0)).isEmpty)
        // Неизвестная длина — «прослушано» не ставится, позиция пишется.
        var unknown = PodcastProgress()
        #expect(unknown.observe(Self.snap("x", 50, duration: nil)) == [.position(trackID: "x", seconds: 50)])
    }
}
