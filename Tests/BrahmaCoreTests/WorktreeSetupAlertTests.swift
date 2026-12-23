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

    /// The owner looked at an item's branch in a worktree of their own and deleted its folder, which they may have locked: the alert names it
    /// and says what frees the branch. That does, and leaves another worktree of theirs, whose folder is only away, as it is.
    @Test func theAlertSaysWhatFreesTheBranchOfADeletedWorktreeOfTheOwners() throws {
        let w = try World(), f = try GitFixture(files: ["a.txt": "one"]), outside = try tempDir(), fm = FileManager.default
        let c = try w.company("Acme"), other = outside.appending(path: "other"), away = outside.appending(path: "away")
        try f.git(["worktree", "add", "-q", "--detach", other.path])
        try f.write("staged.txt", "mine\n", in: other); try f.git(["add", "-A"], in: other)
        try fm.moveItem(at: other, to: away)
        for (key, locked) in [("K-1", false), ("K-2", true)] {
            let own = outside.appending(path: "look at \(key)")
            try f.ws.addWorktree(key: key); try f.ws.removeWorktree(key: key, keepIf: { false })
            try f.git(["worktree", "add", "-q", own.path, "item/\(key)"])
            if locked { try f.git(["worktree", "lock", own.path]) }
            try fm.removeItem(at: own)
            let error = try #require(#expect(throws: GitError.self) { try f.ws.addWorktree(key: key) })
            #expect(w.store.noteWorktreeSetupFailure(companyId: c.id, what: "the worktree of \(key)", error: error, now: w.clock.now))
            let told = try #require(try worktreeSetupAlerts(w.store, c).first { $0.status == .pendingOwner }).summary
            #expect(told.contains("whose folder you deleted, run `git worktree remove <that folder>` in the workspace;"), "\(told)")
            #expect(told.contains("if you had locked it, run `git worktree unlock <that folder>` first."), "\(told)")
            // As the owner does it, with the folder that the alert names.
            let named = String(try #require(told.firstMatch(of: /worktree at '([^']+)'/), "\(told)").1)
            #expect(named.hasSuffix("/look at \(key)"))
            if locked {
                #expect(throws: (any Error).self) { try f.git(["worktree", "remove", named]) }
                try f.git(["worktree", "unlock", named])
            }
            try f.git(["worktree", "remove", named])
            #expect(try f.ws.addWorktree(key: key) == f.ws.worktreePath(key: key))
            w.store.noteWorktreeSetupSuccess(companyId: c.id, now: w.clock.now)
        }
        try fm.moveItem(at: away, to: other)
        #expect(try f.git(["status", "--porcelain"], in: other) == "A  staged.txt")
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
