import Foundation
import Testing
import BrahmaCore
@testable import BrahmaAppModel

/// G re-review minors: the hand-off question the file card and the artifact header share (`HandoffQuestion`).
@MainActor @Suite(.scratch) struct HandoffQuestionTests {
    let copy = URL(fileURLWithPath: "/tmp/brahma-test/run/open-in/a-1234.png")
    var holds: HandoffCheck { HandoffCheck(verdict: .holds(names: ["K"]), copy: copy) }
    var clean: HandoffCheck { HandoffCheck(verdict: .clean, copy: copy) }

    /// A check that completes after the view has gone discards its copy at once, whatever its verdict.
    @Test func checkCompletingAfterTheViewWentDiscardsAtOnce() {
        var q = HandoffQuestion()
        q.appeared()
        let none = q.disappeared()
        #expect(none == nil)
        let late = q.completed(holds)
        #expect(late == .discard(holds))
        #expect(q.asking == nil, "nothing is asked of a view that is gone")
        let lateClean = q.completed(clean)
        #expect(lateClean == .discard(clean))
        let refused = HandoffCheck(verdict: .refused(.engine("no")))
        let lateRefused = q.completed(refused)
        #expect(lateRefused == .nothing)
        // On screen: open, ask or say why.
        q.appeared()
        let open = q.completed(clean)
        #expect(open == .open(copy))
        let ask = q.completed(holds)
        #expect(ask == .ask)
        #expect(q.asking == holds)
        let why = q.completed(refused)
        #expect(why == .refused(.engine("no")))
        // The view leaves with the question up: its check comes back for discarding.
        let pending = q.disappeared()
        #expect(pending == holds)
        #expect(q.asking == nil)
    }

    /// "Open anyway" carries its copy: it opens whether SwiftUI ran the binding setter before or after the button.
    @Test func openAnywayCarriesTheCopyInEitherOrder() {
        // The setter first: the question is gone, the button still has its check, and the deferred discard keeps the copy.
        var q = HandoffQuestion()
        q.appeared()
        _ = q.completed(holds)
        let dismissed = q.dismissed()
        #expect(dismissed == holds)
        let opened = q.openAnyway(holds)
        #expect(opened == copy)
        #expect(!q.shouldDiscard(holds), "handed over: not discarded")
        // The button first: the setter then finds no question.
        var r = HandoffQuestion()
        r.appeared()
        _ = r.completed(holds)
        let first = r.openAnyway(holds)
        #expect(first == copy)
        #expect(r.asking == nil)
        let after = r.dismissed()
        #expect(after == nil)
        // Dismissed with no answer: the copy goes.
        var s = HandoffQuestion()
        s.appeared()
        _ = s.completed(holds)
        let gone = s.dismissed()
        #expect(gone == holds)
        #expect(s.shouldDiscard(holds))
        // Cancel discards unless it was handed over.
        var t = HandoffQuestion()
        t.appeared()
        _ = t.completed(holds)
        let cancelled = t.cancel(holds)
        #expect(cancelled)
        #expect(t.asking == nil)
        _ = t.openAnyway(holds)
        let again = t.cancel(holds)
        #expect(!again)
    }
}
