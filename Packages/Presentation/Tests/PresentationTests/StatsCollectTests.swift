import Foundation
import Testing
import Library
@testable import Presentation

/// План 21: события без текста — начатый поиск, откуда сохранено.
@MainActor
struct StatsCollectTests {
    final class Sink {
        var events: [StatEvent] = []
    }

    static let t0 = Date(timeIntervalSince1970: 1_796_493_700)

    func make() -> (StatsBoard, Sink) {
        let sink = Sink()
        let board = StatsBoard(now: { Self.t0 })
        board.record = { sink.events.append($0) }
        return (board, sink)
    }

    @Test func searchIsCountedOncePerStartedQueryWithoutText() {
        let (board, sink) = make()
        for text in ["р", "ра", "рад", "Radiohead"] { board.queryChanged(text) }   // ввод и тап по подсказке
        #expect(sink.events == [StatEvent(kind: .search, at: Self.t0, origin: .search)])
        board.queryChanged("  ")                                                   // стёр
        board.queryChanged("кино")                                                 // новый поиск
        #expect(sink.events.count == 2)
        #expect(sink.events.allSatisfy { $0.subject == nil })
    }

    @Test func saveRemembersWhereItWasAskedFrom() {
        let (board, sink) = make()
        board.saveRequested(["youtube:a", "youtube:b"], origin: .album)
        board.saveRequested(["youtube:a"], origin: .search)                        // уже идёт — откуда прежнее
        board.saved("youtube:a")
        board.saved("youtube:c")                                                    // начато до запуска
        #expect(sink.events == [StatEvent(kind: .save, at: Self.t0, origin: .album, subject: "youtube:a"),
                                StatEvent(kind: .save, at: Self.t0, origin: nil, subject: "youtube:c")])
        board.saved("youtube:a")                                                    // повторное сохранение
        #expect(sink.events.last?.origin == nil)
    }
}
