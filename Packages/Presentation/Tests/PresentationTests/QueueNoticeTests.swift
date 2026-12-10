import Testing
@testable import Presentation

@MainActor
struct QueueNoticeTests {
    @Test func placementWords() {
        #expect(QueuePlacement.next.title == "Играть следующим")
        #expect(QueuePlacement.last.title == "В конец очереди")
        #expect(QueuePlacement.next.toast("Let Down") == "Следующим: Let Down")
        #expect(QueuePlacement.last.toast("Let Down") == "В конце очереди: Let Down")
    }

    @Test func toastHidesItselfAndANewOneReplacesTheOld() async {
        let notice = Notice(seconds: 0.2)
        notice.show("Следующим: A")
        notice.show("Следующим: B")
        #expect(notice.message?.text == "Следующим: B")
        #expect(await eventually { notice.message == nil })
        notice.show("В конце очереди: C")
        notice.dismiss()
        #expect(notice.message == nil)
    }
}
