import Foundation
import Testing
@testable import Presentation

/// Лист «Очередь»: убрать, переставить, перейти — по местам, и метки «радио» после замены «Далее».
struct QueueEditTests {
    let a = UUID(), b = UUID(), c = UUID(), d = UUID()
    var all: [UUID] { [a, b, c, d] }

    @Test func removeDropsOnlyThoseSlots() {
        #expect(QueueEdit.remove([b, d]).applied(to: all) == [a, c])
        #expect(QueueEdit.remove([UUID()]).applied(to: all) == nil)                   // уже ушло — менять нечего
    }

    @Test func screenMoveMatchesSwiftUIOnMove() {
        // onMove: строку 0 на место 3 (перед d) → b c a d; строку 3 в начало → d a b c; на своё место — ничего.
        #expect(QueueEdit.move(IndexSet([0]), to: 3, in: all).applied(to: all) == [b, c, a, d])
        #expect(QueueEdit.move(IndexSet([3]), to: 0, in: all).applied(to: all) == [d, a, b, c])
        #expect(QueueEdit.move(IndexSet([1]), to: 4, in: all).applied(to: all) == [a, c, d, b])
        #expect(QueueEdit.move(IndexSet([1]), to: 1, in: all).applied(to: all) == nil)
        #expect(QueueEdit.move(IndexSet([1]), to: 2, in: all).applied(to: all) == nil)
        #expect(QueueEdit.move(IndexSet([0, 2]), to: 4, in: all).applied(to: all) == [b, d, a, c])
    }

    @Test func moveLandsOnAFresherQueue() {
        // Пока тянули, радио дописало e в конец: перестановка ложится по местам, хвост цел.
        let e = UUID()
        let edit = QueueEdit.move(IndexSet([0]), to: 2, in: all)                      // a перед c
        #expect(edit.applied(to: all + [e]) == [b, a, c, d, e])
    }

    @Test func jumpDropsWhatIsBefore() {
        #expect(QueueEdit.jump(c).applied(to: all) == [c, d])
        #expect(QueueEdit.jump(UUID()).applied(to: all) == nil)
    }

    @Test func radioBadgesFollowTheirItems() {
        let current = UUID()
        let radio: Set<UUID> = [current, b, d]
        let edited = QueueEdit.move(IndexSet([3]), to: 0, in: all).applied(to: all)!  // d a b c
        let fresh = edited.map { _ in UUID() }
        let mapped = QueueEdit.remapped(radio: radio, upcoming: all, edited: edited, new: fresh)
        #expect(mapped == [current, fresh[0], fresh[2]])                              // текущий, d, b

        let removed = QueueEdit.remove([b]).applied(to: all)!                         // a c d
        let placed = removed.map { _ in UUID() }
        #expect(QueueEdit.remapped(radio: radio, upcoming: all, edited: removed, new: placed) == [current, placed[2]])
    }
}
