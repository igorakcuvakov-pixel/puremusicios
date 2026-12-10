import Foundation
import Testing
import Library
@testable import Presentation

/// План 21: журнал читается вне главного потока, отчёт кэшируется до нового чтения, карточка Главной выбирает период.
@MainActor
struct StatsBoardTests {
    final class Source: @unchecked Sendable {
        let lock = NSLock()
        var plays: [StatsPlay] = []
        var reads = 0
        var fails = false

        func journal() throws -> StatsJournal {
            try lock.withLock {
                reads += 1
                if fails { throw CocoaError(.fileReadCorruptFile) }
                return StatsJournal(plays: plays, marks: [], events: [])
            }
        }
    }

    final class Clock {
        var now = ListeningStatsTests.at(2026, 12, 5, 12)
    }

    func make(_ plays: [StatsPlay]) -> (StatsBoard, Source, Clock) {
        let source = Source()
        source.plays = plays
        let clock = Clock()
        let board = StatsBoard(now: { clock.now })
        board.calendar = ListeningStatsTests.moscow
        board.load = { try source.journal() }
        return (board, source, clock)
    }

    @Test func reportIsCachedUntilTheJournalIsReread() async {
        let (board, source, clock) = make(ListeningStatsTests.week)
        let week = board.currentPeriod(.week)
        #expect(await board.report(for: week) == nil)                               // журнала ещё нет
        await board.refresh()
        let first = await board.report(for: week)
        #expect(first?.totalSeconds == 637 && board.cachedReport(week) == first)
        await board.refresh()                                                        // свежий — не перечитывается
        #expect(source.reads == 1)
        source.plays = Array(ListeningStatsTests.week.prefix(2))
        clock.now += 60
        await board.refresh()
        #expect(source.reads == 2 && board.revision == 2 && board.cachedReport(week) == nil)
        #expect(await board.report(for: week)?.totalSeconds == 400)
    }

    @Test func readFailureIsShownInRussian() async {
        let (board, source, _) = make([])
        source.fails = true
        await board.refresh(force: true)
        #expect(board.journal == nil)
        #expect(board.loadError?.hasPrefix("Журнал прослушиваний не читается") == true)
        source.fails = false
        await board.refresh(force: true)
        #expect(board.loadError == nil && board.journal != nil)
    }

    @Test func homeCardPicksThisWeekThenLastWeekThenMonth() async {
        let (board, _, clock) = make(ListeningStatsTests.week)
        await board.refresh()
        #expect(await board.homeReport()?.period == board.currentPeriod(.week))
        clock.now = ListeningStatsTests.at(2026, 12, 8, 9)                          // вторник следующей недели
        #expect(await board.homeReport()?.period.kind == .week)
        #expect(await board.homeReport()?.period.start == ListeningStatsTests.at(2026, 11, 30))
        clock.now = ListeningStatsTests.at(2026, 12, 20, 9)                         // две недели тишины
        #expect(await board.homeReport()?.period == board.currentPeriod(.month))
        clock.now = ListeningStatsTests.at(2027, 2, 20, 9)
        #expect(await board.homeReport() == nil)                                    // нечего показать — карточки нет
    }

    @Test func homeIsUpdatedAfterNewPlays() async {
        let (board, source, _) = make([])
        await board.updateHome()
        #expect(board.home == nil)                                                  // пусто — карточки нет
        source.plays = ListeningStatsTests.week
        await board.updateHome()                                                    // новое — перечитано сразу
        #expect(board.home?.totalSeconds == 637 && source.reads == 2)
    }
}
