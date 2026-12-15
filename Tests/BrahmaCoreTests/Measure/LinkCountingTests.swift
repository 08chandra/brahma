import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// X6a fix round 1, should-fix 2: which links count. An agent's link counts once its own item has landed (an agent cannot
/// mark landed work as escaped or reverted on its say-so alone); a linked revert counts only within 14 days of the target's
/// landing, like a detected one; every counted link says who made it.
@Suite(.scratch) struct LinkCountingTests {
    private func escapeRate(_ f: MeasureFixtures, _ c: String) throws -> MetricValue {
        try f.store.writer.read { db in try ReviewMetrics.escapeRate(db, companyId: c, window: MeasureFixtures.window) }
    }

    private func revertRate(_ f: MeasureFixtures, _ c: String) throws -> MetricValue {
        let inputs = try f.store.writer.read { db in try ReviewMetrics.revertInputs(db, companyId: c, window: MeasureFixtures.window) }
        return ReviewMetrics.revertRate(inputs, detector: nil)
    }

    @Test func agentLinkCountsOnceItsItemLands() throws {
        let f = try MeasureFixtures()
        let c = try f.company("Acme")
        try f.linksSince(MeasureFixtures.at(daysAgo: 365))
        let target = try f.item(c)
        try f.land(c, [target], at: MeasureFixtures.at(daysAgo: 20))
        let fix = try f.item(c)
        try f.link(c, fix, .regressionOf, target, by: "agent-1", at: MeasureFixtures.at(daysAgo: 10))
        let waiting = try escapeRate(f, c)
        #expect(waiting.numerator == 0)
        #expect(waiting.basis.contains("agent links count once their item lands (1 waiting)"), "\(waiting.basis)")
        try f.land(c, [fix], at: MeasureFixtures.at(daysAgo: 8))
        let landed = try escapeRate(f, c)
        #expect(landed.numerator == 1)
        #expect(landed.detail.map(\.display) == ["\(fix.key) regressionOf \(target.key) (agent)"])
        #expect(landed.basis.contains("links: owner 0, agents 1, engine 0"), "\(landed.basis)")
    }

    @Test func ownerLinkSaysSo() throws {
        let f = try MeasureFixtures()
        let c = try f.company("Acme")
        try f.linksSince(MeasureFixtures.at(daysAgo: 365))
        let target = try f.item(c)
        try f.land(c, [target], at: MeasureFixtures.at(daysAgo: 20))
        let fix = try f.item(c)
        try f.link(c, fix, .regressionOf, target, by: "owner", at: MeasureFixtures.at(daysAgo: 10))
        let v = try escapeRate(f, c)
        #expect(v.numerator == 1)
        #expect(v.detail.map(\.display) == ["\(fix.key) regressionOf \(target.key) (owner)"])
        #expect(v.basis.contains("links: owner 1, agents 0, engine 0"))
    }

    @Test func linkedRevertCountsWithinFourteenDaysOnly() throws {
        let f = try MeasureFixtures()
        let c = try f.company("Acme")
        try f.linksSince(MeasureFixtures.at(daysAgo: 365))
        let early = try f.item(c), late = try f.item(c)
        try f.land(c, [early], at: MeasureFixtures.at(daysAgo: 25))
        try f.land(c, [late], at: MeasureFixtures.at(daysAgo: 12))
        let tooLate = try f.item(c), inTime = try f.item(c)
        try f.land(c, [tooLate], at: MeasureFixtures.at(daysAgo: 5))   // 20 days after `early`
        try f.land(c, [inTime], at: MeasureFixtures.at(daysAgo: 4))    // 8 days after `late`
        try f.link(c, tooLate, .revertOf, early, at: MeasureFixtures.at(daysAgo: 5))
        try f.link(c, inTime, .revertOf, late, at: MeasureFixtures.at(daysAgo: 4))
        let v = try revertRate(f, c)
        #expect(v.numerator == 1)
        #expect(v.detail.map(\.display) == ["\(inTime.key) reverts \(late.key) (linked, owner)"])
        // An agent's revert that has not landed yet does not count.
        let pending = try f.item(c)
        try f.link(c, pending, .revertOf, early, by: "agent-1", at: MeasureFixtures.at(daysAgo: 24))
        #expect(try revertRate(f, c).numerator == 1)
    }

    /// X6a re-review minor 4: a linked revert counts only when the reverting item landed at or after its target; one that
    /// landed before the target reverts nothing.
    @Test func linkedRevertThatLandedBeforeItsTargetNotCounted() throws {
        let f = try MeasureFixtures()
        let c = try f.company("Acme")
        try f.linksSince(MeasureFixtures.at(daysAgo: 365))
        let target = try f.item(c), before = try f.item(c)
        try f.land(c, [before], at: MeasureFixtures.at(daysAgo: 10))
        try f.land(c, [target], at: MeasureFixtures.at(daysAgo: 6))
        try f.link(c, before, .revertOf, target, at: MeasureFixtures.at(daysAgo: 5))
        let v = try revertRate(f, c)
        #expect(v.numerator == 0, "\(v.detail.map(\.display))")
    }

    /// X6a final review MUST 1: an agent's empty submit, approved, is completed with nothing ahead of `main` (`mergedCommit`
    /// set, no merge request). That is not a landing: its `revertOf` link waits and never counts, and its `regressionOf` link
    /// counts no escape.
    @Test func emptySubmitApprovedWithRevertOfDoesNotCount() throws {
        let f = try MeasureFixtures()
        let c = try f.company("Acme")
        try f.linksSince(MeasureFixtures.at(daysAgo: 365))
        let target = try f.item(c)
        try f.land(c, [target], at: MeasureFixtures.at(daysAgo: 10))
        let empty = try f.item(c)
        try f.link(c, empty, .revertOf, target, by: "agent-1", at: MeasureFixtures.at(daysAgo: 9))
        try f.link(c, empty, .regressionOf, target, by: "agent-1", at: MeasureFixtures.at(daysAgo: 9))
        try f.completedWithNothingAhead(empty, at: MeasureFixtures.at(daysAgo: 8))
        let revert = try revertRate(f, c)
        #expect(revert.numerator == 0, "\(revert.detail.map(\.display))")
        #expect(revert.basis.contains("agent links count once their item lands (1 waiting)"), "\(revert.basis)")
        let escape = try escapeRate(f, c)
        #expect(escape.numerator == 0, "\(escape.detail.map(\.display))")
        #expect(escape.basis.contains("(1 waiting)"), "\(escape.basis)")
    }

    /// X6a final review MUST 1: a target completed with nothing ahead of `main` never landed a change, so a link to it (made
    /// before link targets required a queue landing) counts nothing, even the owner's.
    @Test func linkToATargetThatNeverLandedThroughTheQueueDoesNotCount() throws {
        let f = try MeasureFixtures()
        let c = try f.company("Acme")
        try f.linksSince(MeasureFixtures.at(daysAgo: 365))
        let target = try f.item(c)
        try f.completedWithNothingAhead(target, at: MeasureFixtures.at(daysAgo: 10))
        let fix = try f.item(c)
        try f.link(c, fix, .regressionOf, target, by: "owner", at: MeasureFixtures.at(daysAgo: 9))
        let catchRate = try f.store.writer.read { db in try ReviewMetrics.reviewCatch(db, companyId: c, window: MeasureFixtures.window) }
        #expect(catchRate.denominator == 0, "\(catchRate.detail.map(\.display))")
    }

    /// Final fix wave: the nothing-ahead state reached through the real path (`completeIfAlreadyInMain`, as an approval with
    /// nothing of the item ahead of `main` runs it), not SQL: the item is done with `mergedCommit` set, yet it is no link
    /// target and an agent's link from it never counts.
    @Test func completeIfAlreadyInMainIsNotALanding() throws {
        let store = try Store.inMemory()
        let company = try store.createCompany(name: "Acme", goal: "g", workspacesRoot: try tempDir())
        let f = try MeasureFixtures(store: store)
        let c = company.id
        try f.linksSince(MeasureFixtures.at(daysAgo: 365))
        let target = try f.item(c)
        try f.land(c, [target], at: MeasureFixtures.at(daysAgo: 10))
        let empty = try f.item(c)
        try f.exec("UPDATE workItem SET status = 'inReview', mergeState = 'pending' WHERE id = ?", [empty.id])
        let head = String(repeating: "c", count: 40)
        try store.completeIfAlreadyInMain(itemId: empty.id, facts: MergeEnqueueFacts(commit: head, ahead: 0, secretFindings: [], mainHead: head),
                                          now: MeasureFixtures.at(daysAgo: 8))
        let done = try #require(try store.workItem(id: empty.id))
        #expect(done.status == .done); #expect(done.mergedCommit == head)
        #expect(try store.writer.read { try Store.queueLandedAt($0, companyId: c, itemId: empty.id) } == nil)
        #expect(throws: WorkError.invalid("\(empty.key) has not landed; only landed items can regress or be reverted")) {
            try store.linkItem(companyId: c, itemKey: target.key, kind: .revertOf, targetKey: empty.key, owner: try OwnerPrincipal.mint())
        }
        try f.link(c, empty, .revertOf, target, by: "agent-1", at: MeasureFixtures.at(daysAgo: 9))
        let revert = try revertRate(f, c)
        #expect(revert.numerator == 0, "\(revert.detail.map(\.display))")
        #expect(revert.basis.contains("(1 waiting)"), "\(revert.basis)")
    }
}
