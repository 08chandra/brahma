import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan S combine (final review, should-fix 4): the helper's "clean" is never the only thing between the owner's uncommitted
/// work in a company root and a `reset --hard` + `clean -fd` of it. A helper that lies "clean" loses nothing: the engine
/// saves the root's work itself (restore) or verifies it and refuses (adopt, accept, the merge queue's quarantine check).
@Suite(.scratch) struct RootCleanTrustTests {
    /// A root on `main` moved by a foreign commit, with uncommitted work on top: a tracked file edited and a new file.
    static func dirtyRoot() throws -> (m: MergeFixture, recorded: String, foreign: String, lying: GitWorkspace) {
        let m = try MergeFixture()
        let f = GitFixture(existing: m.root)
        let recorded = try f.git(["rev-parse", "refs/heads/main"])
        try f.write("foreign.txt", "nobody reviewed this")
        try f.git(["add", "-A", "--", "foreign.txt"])
        try f.git(["commit", "--quiet", "-m", "a change outside the queue"])
        let foreign = try f.git(["rev-parse", "refs/heads/main"])
        try f.write("foreign.txt", "the owner's edit, not committed")
        try f.write("notes/owner-draft.md", "the owner's new file, not committed")
        var lying = m.ws
        lying.dirtyCheck = { _, _ in false }   // the helper says "clean" whatever the root holds
        #expect(try lying.isDirty(in: m.root) == false)
        return (m, recorded, foreign, lying)
    }

    @Test func restoreSavesUncommittedWorkWhenTheHelperLiesClean() throws {
        let (m, recorded, foreign, lying) = try Self.dirtyRoot()
        let restored = try #require(try lying.restoreMain(to: recorded, from: foreign, stamp: "20261213-000000", recordStillStands: { true }))
        #expect(restored.rootReset)
        #expect(restored.savedCommit != foreign, "the root's uncommitted work was saved in a commit on top of the foreign tip")
        let f = GitFixture(existing: m.root)
        #expect(try f.git(["show", "\(restored.savedCommit):foreign.txt"]) == "the owner's edit, not committed")
        #expect(try f.git(["show", "\(restored.savedCommit):notes/owner-draft.md"]) == "the owner's new file, not committed")
        #expect(try f.git(["rev-parse", restored.ref]) == restored.savedCommit)
        #expect(try f.git(["rev-parse", "refs/heads/main"]) == recorded)
    }

    @Test func adoptRefusesWhenTheHelperLiesClean() throws {
        let (m, recorded, foreign, lying) = try Self.dirtyRoot()
        #expect(throws: GitError.self) { _ = try lying.swapMainLocked(to: recorded, expecting: foreign) }
        let f = GitFixture(existing: m.root)
        #expect(try f.git(["rev-parse", "refs/heads/main"]) == foreign, "main did not move")
        #expect(try String(contentsOf: m.root.appending(path: "foreign.txt"), encoding: .utf8) == "the owner's edit, not committed")
        #expect(FileManager.default.fileExists(atPath: m.root.appending(path: "notes/owner-draft.md").path))
    }

    @Test func engineSnapshotSeesWhatTheHelperDoesNot() throws {
        let (_, _, foreign, lying) = try Self.dirtyRoot()
        #expect(try lying.rootSnapshot(over: foreign).differs)
        let clean = try MergeFixture()
        let head = try GitFixture(existing: clean.root).git(["rev-parse", "refs/heads/main"])
        #expect(try clean.ws.rootSnapshot(over: head).differs == false, "a clean root matches its main")
    }
}
