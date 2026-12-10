import Foundation
import Testing
import Library
@testable import Presentation

/// Журнал по событиям плеера (план 03, G9): начало — когда позиция пошла, end_reason по правилу §4.4,
/// прослушанное — без перемотки, звонок, долгая пауза, повтор того же места.
@MainActor
struct ListeningJournalTests {
    final class Recorder {
        var writes: [JournalWrite] = []
        var clock = Date(timeIntervalSince1970: 1_796_493_700)
        var ids = 0
    }

    func make(zone: TimeZone = TimeZone(identifier: "Europe/Moscow")!) -> (ListeningJournal, Recorder) {
        let recorder = Recorder()
        let journal = ListeningJournal(write: { recorder.writes.append($0) }, now: { recorder.clock },
                                       newID: {
                                           recorder.ids += 1
                                           return "p\(recorder.ids)"
                                       },
                                       timeZone: { zone })
        return (journal, recorder)
    }

    static func item(_ slot: String, track: String? = "t1", duration: Double? = 200,
                     source: PlaySource = .library) -> JournalItem {
        JournalItem(instance: slot, trackID: track, streamID: track == nil ? "youtube:\(slot)" : nil,
                    title: "Кукушка", artist: "Кино", album: nil, artworkURL: nil, durationSeconds: duration,
                    source: source)
    }

    /// Играть item с from до to секунд тиками по 0,5 с.
    func play(_ journal: ListeningJournal, _ item: JournalItem, from: Double = 0, to: Double) {
        var t = from
        while t <= to {
            journal.observe(JournalSnapshot(item: item, isPlaying: true, elapsed: t))
            t += 0.5
        }
    }

    var updates: (Recorder) -> [(String, Double, PlayEndReason)] {
        { recorder in progress(recorder).map { ($0.id, $0.playedSeconds, $0.endReason) } }
    }

    func progress(_ recorder: Recorder) -> [PlayProgress] {
        recorder.writes.compactMap { if case .update(let progress) = $0 { progress } else { nil } }
    }

    @Test func playStartsWhenPositionMovesAndSkipIsSkipped() {
        let (journal, recorder) = make()
        let a = Self.item("s1")
        journal.observe(JournalSnapshot(item: a, isPlaying: true, elapsed: 0))       // ещё собирается — не прослушивание
        #expect(recorder.writes.isEmpty)
        play(journal, a, from: 0.5, to: 60)
        guard case .begin(let start) = recorder.writes.first else { Issue.record("нет начала"); return }
        #expect(start.id == "p1" && start.trackID == "t1" && start.source == .library && start.durationSeconds == 200)
        let b = Self.item("s2", track: "t2")
        play(journal, b, from: 0.5, to: 1)                                          // «далее» на 60-й секунде
        let closed = updates(recorder).first { $0.0 == "p1" && $0.2 != .stopped }
        #expect(closed?.2 == .skipped)
        #expect(abs((closed?.1 ?? 0) - 60) < 0.01)
    }

    @Test func ninetyPercentIsFinishedEvenWithNext() {
        let (journal, recorder) = make()
        play(journal, Self.item("s1"), from: 0.5, to: 181)                          // 181 из 200 — ≥ 90 %
        play(journal, Self.item("s2", track: "t2"), from: 0.5, to: 1)
        #expect(updates(recorder).last { $0.0 == "p1" }?.2 == .finished)
    }

    @Test func seekingToTheEndIsNotListeningButNaturalEndIsFinished() {
        let (journal, recorder) = make()
        let a = Self.item("s1")
        play(journal, a, from: 0.5, to: 10)
        play(journal, a, from: 190, to: 199)                                         // перемотал к концу и дослушал
        play(journal, Self.item("s2", track: "t2"), from: 0.5, to: 1)               // доиграло само — следующий
        let closed = updates(recorder).last { $0.0 == "p1" }
        #expect(closed?.2 == .finished)
        #expect(abs((closed?.1 ?? 0) - 19) < 0.01)                                   // 10 + 9 с, скачок не в счёт
    }

    @Test func callMarksInterruptedUnlessFinishedLater() {
        let (journal, recorder) = make()
        let a = Self.item("s1")
        play(journal, a, from: 0.5, to: 30)
        journal.interrupted()                                                        // звонок
        #expect(updates(recorder).last?.2 == .interrupted)                           // записано сразу
        journal.observe(JournalSnapshot(item: a, isPlaying: false, elapsed: 30))
        play(journal, Self.item("s2", track: "t2"), from: 0.5, to: 1)
        #expect(updates(recorder).last { $0.0 == "p1" }?.2 == .interrupted)

        let (again, other) = make()
        play(again, a, from: 0.5, to: 30)
        again.interrupted()
        play(again, a, from: 30.5, to: 199)                                          // после звонка дослушал
        play(again, Self.item("s2", track: "t2"), from: 0.5, to: 1)
        #expect(updates(other).last { $0.0 == "p1" }?.2 == .finished)
    }

    @Test func pauseWritesProgressAndLongPauseEndsTheListen() {
        let (journal, recorder) = make()
        let a = Self.item("s1")
        play(journal, a, from: 0.5, to: 40)
        journal.observe(JournalSnapshot(item: a, isPlaying: false, elapsed: 40))
        #expect(updates(recorder).last.map { $0.0 == "p1" && $0.2 == .stopped && abs($0.1 - 40) < 0.01 } == true)
        recorder.clock += 31 * 60                                                    // пауза 31 мин
        play(journal, a, from: 40.5, to: 41)
        #expect(updates(recorder).last { $0.0 == "p1" }?.2 == .stopped)
        let begins = recorder.writes.filter { if case .begin = $0 { true } else { false } }
        #expect(begins.count == 2)                                                   // продолжение — новое прослушивание
    }

    @Test func emptyPlayerIsStoppedAndRepeatOneIsTwoListens() {
        let (journal, recorder) = make()
        play(journal, Self.item("s1"), from: 0.5, to: 50)
        journal.observe(JournalSnapshot(item: nil, isPlaying: false, elapsed: 0))  // удалили, стоп
        #expect(updates(recorder).last?.2 == .stopped)

        let (again, other) = make()
        let a = Self.item("s1")
        play(again, a, from: 0.5, to: 199)
        play(again, a, from: 0.5, to: 1)                                             // повтор одного: то же место с начала
        #expect(updates(other).last { $0.0 == "p1" }?.2 == .finished)
        let begins = other.writes.filter { if case .begin = $0 { true } else { false } }
        #expect(begins.count == 2)
    }

    @Test func failedStreamNeverStartedIsNotAListenAndLongListenFlushes() {
        let (journal, recorder) = make()
        let stream = Self.item("youtube:x", track: nil, duration: nil, source: .radio)
        journal.observe(JournalSnapshot(item: stream, isPlaying: true, elapsed: 0))
        journal.observe(JournalSnapshot(item: stream, isPlaying: false, elapsed: 0))
        journal.observe(JournalSnapshot(item: nil, isPlaying: false, elapsed: 0))
        #expect(recorder.writes.isEmpty)

        play(journal, stream, from: 0.5, to: 65)                                     // без длительности
        let flushed = updates(recorder).filter { $0.0 == "p1" }
        #expect(flushed.count == 2)                                                  // на 30-й и 60-й секунде
        guard case .begin(let start) = recorder.writes.first else { Issue.record("нет начала"); return }
        #expect(start.streamID == "youtube:youtube:x" && start.trackID == nil && start.source == .radio)
        play(journal, Self.item("s2"), from: 0.5, to: 1)
        #expect(updates(recorder).last { $0.0 == "p1" }?.2 == .skipped)              // длительность неизвестна
    }

    /// План 12: переход по битам отдаёт место следующему на 186-й секунде из 210 — это «дослушан», а не «пропустил»:
    /// конец считается от точки ухода (185,5 ≥ 186 − 3), хотя 185,5 < 90 % от 210 = 189.
    @Test func handoffBeforeTheEndIsFinished() {
        let (journal, recorder) = make()
        var a = Self.item("s1", duration: 210)
        a.endSeconds = 186
        play(journal, a, from: 0.5, to: 185.5)
        play(journal, Self.item("s2", track: "t2"), from: 0.5, to: 1)
        #expect(updates(recorder).last { $0.0 == "p1" }?.2 == .finished)
    }

    /// Без перехода та же остановка на 185,5 из 210 и «далее» — «пропустил».
    @Test func withoutHandoffTheSameStopIsSkipped() {
        let (journal, recorder) = make()
        play(journal, Self.item("s1", duration: 210), from: 0.5, to: 185.5)
        play(journal, Self.item("s2", track: "t2"), from: 0.5, to: 1)
        #expect(updates(recorder).last { $0.0 == "p1" }?.2 == .skipped)
    }

    // MARK: - План 21: подробности для «Итогов»

    /// Перемотка вперёд, назад и «в начало» — три перемотки; пауза и тики — не перемотка. Позиция конца у пропуска —
    /// где пропустил; прослушано — без скачков: 20 + 10 + 5 + 10 = 45 с.
    @Test func seeksAreCountedAndSkipKeepsItsPosition() {
        let (journal, recorder) = make()
        let a = Self.item("s1")
        play(journal, a, from: 0.5, to: 20)                                          // 20 с
        journal.observe(JournalSnapshot(item: a, isPlaying: false, elapsed: 20))   // пауза — не перемотка
        play(journal, a, from: 20, to: 20)
        play(journal, a, from: 90, to: 100)                                          // вперёд на 90: 10 с
        play(journal, a, from: 60, to: 65)                                           // назад на 60: 5 с
        play(journal, a, from: 0, to: 10)                                            // «в начало»: 10 с
        play(journal, Self.item("s2", track: "t2"), from: 0.5, to: 1)               // «далее» на 10-й секунде
        let closed = progress(recorder).last { $0.id == "p1" }
        #expect(closed?.endReason == .skipped)
        #expect(closed?.seekCount == 3)
        #expect(closed?.endPosition == 10)
        #expect(abs((closed?.playedSeconds ?? 0) - 45) < 0.01)
        #expect(closed?.beatTransition == false)
    }

    /// Промежуточные записи несут перемотки и позицию: убитое приложение оставляет их как есть.
    @Test func flushCarriesSeeksAndPosition() {
        let (journal, recorder) = make()
        let a = Self.item("s1")
        play(journal, a, from: 0.5, to: 10)
        play(journal, a, from: 50, to: 55)
        journal.observe(JournalSnapshot(item: a, isPlaying: false, elapsed: 55))   // пауза — запись хода
        let flushed = progress(recorder).last
        #expect(flushed?.endReason == .stopped && flushed?.seekCount == 1 && flushed?.endPosition == 55)
    }

    /// План 12 + 21: ушёл в следующий у точки ухода — переход по битам; та же точка без перехода — нет.
    @Test func beatTransitionIsRecordedOnlyWhenTheHandoffHappened() {
        let (journal, recorder) = make()
        var a = Self.item("s1", duration: 210)
        a.endSeconds = 186
        play(journal, a, from: 0.5, to: 185.5)
        play(journal, Self.item("s2", track: "t2"), from: 0.5, to: 1)
        #expect(progress(recorder).last { $0.id == "p1" }?.beatTransition == true)

        let (plain, other) = make()
        play(plain, Self.item("s1", duration: 210), from: 0.5, to: 209.5)          // доиграл до конца без перехода
        play(plain, Self.item("s2", track: "t2"), from: 0.5, to: 1)
        #expect(progress(other).last { $0.id == "p1" }?.beatTransition == false)

        let (early, third) = make()
        play(early, a, from: 0.5, to: 120)                                           // переход стоял, но пропустил раньше
        play(early, Self.item("s2", track: "t2"), from: 0.5, to: 1)
        let skipped = progress(third).last { $0.id == "p1" }
        #expect(skipped?.endReason == .skipped && skipped?.beatTransition == false)
    }

    /// Контекст и выход — из места очереди в начале; пояс — смещение в момент начала (Москва +3 ч).
    @Test func beginCarriesContextRouteAndZoneOffset() {
        let (journal, recorder) = make()
        var a = Self.item("s1")
        a.context = .album
        a.route = .car
        play(journal, a, from: 0.5, to: 2)
        guard case .begin(let start) = recorder.writes.first else { Issue.record("нет начала"); return }
        #expect(start.context == .album && start.route == .car && start.utcOffset == 10_800)

        let (berlin, other) = make(zone: TimeZone(identifier: "Europe/Berlin")!)
        play(berlin, Self.item("s1"), from: 0.5, to: 2)                              // 5 декабря — зимнее время, +1 ч
        guard case .begin(let plain) = other.writes.first else { Issue.record("нет начала"); return }
        #expect(plain.context == nil && plain.route == nil && plain.utcOffset == 3_600)
    }
}
