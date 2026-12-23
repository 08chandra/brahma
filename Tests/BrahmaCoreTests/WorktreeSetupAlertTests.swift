import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

@Suite(.scratch) struct WorktreeSetupAlertTests {
    private struct Boom: Error {}

    private func open(_ store: Store, _ company: Company) throws -> Int {
        try worktreeSetupAlerts(store, company).filter { $0.status == .pendingOwner }.count
    }

    @Test func alertClearsWhenALaterSetupSucceedsAndRaisesAgainOnTheNextFailure() throws {
        let w = try World()
        let c = try w.company("Acme")
        #expect(w.store.noteWorktreeSetupFailure(companyId: c.id, what: "a worktree", error: Boom(), now: w.clock.now))
        #expect(try open(w.store, c) == 1)
        // A second failure while it is open adds nothing.
        #expect(!w.store.noteWorktreeSetupFailure(companyId: c.id, what: "a worktree", error: Boom(), now: w.clock.now))
        #expect(try open(w.store, c) == 1)
        // A success clears it, answering itself with "resolved".
        w.store.noteWorktreeSetupSuccess(companyId: c.id, now: w.clock.now)
        #expect(try open(w.store, c) == 0)
        let settled = try #require(try worktreeSetupAlerts(w.store, c).first)
        #expect(settled.ownerAnswer == "resolved")
        // A success with nothing open changes nothing; a new failure raises it again.
        w.store.noteWorktreeSetupSuccess(companyId: c.id, now: w.clock.now)
        #expect(w.store.noteWorktreeSetupFailure(companyId: c.id, what: "a worktree", error: Boom(), now: w.clock.now))
        #expect(try open(w.store, c) == 1)
    }

    /// The owner looked at an item's branch in a worktree of their own and deleted its folder: the alert names it and says what frees the
    /// branch, and that does.
    @Test func theAlertSaysWhatFreesTheBranchOfADeletedWorktreeOfTheOwners() throws {
        let w = try World(), f = try GitFixture(files: ["a.txt": "one"]), own = try tempDir().appending(path: "look")
        let c = try w.company("Acme")
        try f.ws.addWorktree(key: "K-1"); try f.ws.removeWorktree(key: "K-1", keepIf: { false })
        try f.git(["worktree", "add", "-q", own.path, "item/K-1"])
        try FileManager.default.removeItem(at: own)
        let error = try #require(#expect(throws: GitError.self) { try f.ws.addWorktree(key: "K-1") })
        #expect(w.store.noteWorktreeSetupFailure(companyId: c.id, what: "the worktree of K-1", error: error, now: w.clock.now))
        let told = try #require(try worktreeSetupAlerts(w.store, c).first).summary
        #expect(told.contains("item/K-1") && told.contains("/look'"), "\(told)")
        #expect(told.contains("whose folder you deleted, run `git worktree prune` in the workspace."), "\(told)")
        try f.git(["worktree", "prune"])
        #expect(try f.ws.addWorktree(key: "K-1") == f.ws.worktreePath(key: "K-1"))
    }

    @Test func aSuccessInOneCompanyLeavesAnotherCompanysAlertOpen() throws {
        let w = try World()
        let a = try w.company("Acme"), b = try w.company("Beta")
        w.store.noteWorktreeSetupFailure(companyId: a.id, what: "x", error: Boom(), now: w.clock.now)
        w.store.noteWorktreeSetupFailure(companyId: b.id, what: "x", error: Boom(), now: w.clock.now)
        w.store.noteWorktreeSetupSuccess(companyId: a.id, now: w.clock.now)
        #expect(try open(w.store, a) == 0)
        #expect(try open(w.store, b) == 1)
    }
}
