import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaSafety

/// Approved work that git would not write into the root checkout, though its files are as `main` has them. Real git throughout.
@Suite(.scratch) struct MergeBlockedTests {
    enum InTheWay: String, CaseIterable, Sendable { case stagedAndPutBack, stagedDeletion, conflictPutBack }

    /// The files are as `main` has them, so nothing is quarantined, but git moves no path that is staged otherwise, and none at all over an
    /// unmerged one. The owner reads it, once; what they have there stays; and the work lands by itself after they did as the text says.
    @Test(arguments: InTheWay.allCases) func theQueueSaysThatSomethingStagedIsInTheWay(_ way: InTheWay) async throws {
        let m = try MergeFixture(), f = GitFixture(existing: m.root)
        try CheckPinTests.commitMain(m, ["a.txt": "one", "b.txt": "two"])
        let side = try f.plantCommit(parent: f.git(["rev-parse", "main"]), path: "a.txt", text: "their side", message: "side")
        try CheckPinTests.commitMain(m, ["a.txt": "main's"])
        let i = try await m.approved(file: way == .conflictPutBack ? "src/work.txt" : "b.txt"), main = try f.git(["rev-parse", "main"])
        switch way {
        case .stagedAndPutBack: try f.write("b.txt", "staged"); try f.git(["add", "b.txt"]); try f.write("b.txt", "two")
        case .stagedDeletion: try f.git(["rm", "-q", "--cached", "b.txt"])
        case .conflictPutBack: try f.git(["merge", side], allowFailure: true); try f.git(["checkout", "-q", "--ours", "a.txt"])
        }
        func alerts() throws -> [Ask] { try MainGuardTests().openAlerts(m, reason: Store.mergeBlockedAlertReason(m.company.id)) }
        func look() throws -> [String] { [try f.git(["ls-files", "--stage"]), try f.git(["status", "--porcelain"])] }
        let before = try look()
        for _ in 1...3 { try await m.cycle(); m.world.clock.advance(120) }
        let open = try alerts(), text = open.first?.summary ?? ""
        #expect(open.count == 1 && text.contains("git status") && text.contains(m.root.path), "\(open)")
        #expect(try m.fresh(i).status == .inReview && f.git(["rev-parse", "main"]) == main && look() == before)
        switch way {
        case .stagedAndPutBack: #expect(text.contains("git stash")); try f.git(["stash", "-q"])
        case .stagedDeletion: #expect(text.contains("git restore --staged")); try f.git(["restore", "--staged", "b.txt"])
        case .conflictPutBack: #expect(text.contains("git merge --abort")); try f.git(["merge", "--abort"])
        }
        try await m.cycle()
        #expect(try m.fresh(i).status == .done && alerts().isEmpty)
    }

    /// A file that was touched, its text as before, is in nobody's way: the work lands at once, and there is nothing to tell.
    @Test func aFileThatWasOnlyTouchedIsInNobodysWay() async throws {
        let m = try MergeFixture(), f = GitFixture(existing: m.root)
        try CheckPinTests.commitMain(m, ["b.txt": "two"])
        let i = try await m.approved(file: "b.txt")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_600_000_000)], ofItemAtPath: f.root.appending(path: "b.txt").path)
        try await m.cycle()
        #expect(try m.fresh(i).status == .done && f.git(["status", "--porcelain"]).isEmpty)
        #expect(try MainGuardTests().openAlerts(m, reason: Store.mergeBlockedAlertReason(m.company.id)).isEmpty)
    }

    /// While `main` tracks a `.brahma` that is a link, a stash or an abort puts that in the place of the folder: the take-out comes first.
    @Test func theTakeOutComesBeforeWhatClearsTheWay() throws {
        let p = try TakeOutPlace(.link), company = try p.company
        p.store.tellMergeBlocked(company: company, now: p.m.now)
        let text = try #require(try p.alerts().first)
        let first = try #require(text.range(of: "brahma merge take-out \(company.slug)")?.lowerBound, "\(text)")
        for later in ["git stash", "git restore", "git merge --abort"] { #expect(try first < #require(text.range(of: later)?.lowerBound, "\(text)")) }
    }
}
