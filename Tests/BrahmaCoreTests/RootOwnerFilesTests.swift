import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaSafety

/// The root checkout is the owner's. When the engine puts it back to `main` (a quarantine, the main guard's restore, the owner's
/// adopt), only a file it saved, and that is still what it saved, may leave it. Real git throughout.
@Suite(.scratch) struct RootOwnerFilesTests {
    static let stamp = "20261220-120000"

    private final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func add() { lock.withLock { count += 1 } }
        var times: Int { lock.withLock { count } }
    }

    private func text(_ f: GitFixture, _ path: String) -> String? {
        FileManager.default.contents(atPath: f.root.appending(path: path).path).map { String(decoding: $0, as: UTF8.self) }
    }

    private func files(_ f: GitFixture, _ rev: String) throws -> Set<String> {
        Set(try f.git(["ls-tree", "-r", "--name-only", rev]).split(separator: "\n").map(String.init))
    }

    /// `f`'s workspace, which runs `change` once, after everything was saved and the checkout reset, before saved files go.
    private func changing(_ f: GitFixture, _ seen: Seen, _ change: @escaping @Sendable () throws -> Void) -> GitWorkspace {
        var ws = f.ws
        ws.testHook = { stage in
            guard stage == "saved" else { return }
            seen.add()
            do { try change() } catch { Issue.record("the change failed: \(error)") }
        }
        return ws
    }

    /// A foreign commit on `main` with `files`; the recorded head before it, and the foreign one.
    private func foreign(_ f: GitFixture, _ files: [String: String]) throws -> (recorded: String, tip: String) {
        let recorded = try f.git(["rev-parse", "refs/heads/main"])
        for (path, text) in files { try f.write(path, text) }
        try f.git(["add", "-A"])
        try f.git(["commit", "--quiet", "-m", "a change outside the queue"])
        return (recorded, try f.git(["rev-parse", "refs/heads/main"]))
    }

    // MARK: What only an uncommitted `.gitignore` named

    /// The engine lists with the `.gitignore` in the checkout, so it never saves what that names; the reset puts `main`'s back.
    /// A clean after it deleted those files, without a word. `forced`: the owner also ran `git add -f`, so the old index holds
    /// the file and the reset itself deleted it.
    @Test(arguments: [false, true]) func quarantineKeepsWhatOnlyTheUncommittedIgnoreFileNamed(forced: Bool) throws {
        let f = try GitFixture(files: ["a.txt": "one"])
        let main = try f.git(["rev-parse", "main"])
        try f.write(".gitignore", "notes.txt\nlocal/\n")
        try f.write("notes.txt", "the owner's notes")
        try f.write("local/deep/settings", "the owner's settings")
        if forced { try f.git(["add", "-f", "notes.txt", "local"]) }
        let q = try #require(try f.ws.quarantineRoot(expectedMain: main, stamp: Self.stamp))
        #expect(try files(f, q.commit) == ["a.txt", ".gitignore"], "the two files were never saved")
        #expect(text(f, ".gitignore") == nil, "the saved file left the checkout")
        #expect(text(f, "notes.txt") == "the owner's notes")
        #expect(text(f, "local/deep/settings") == "the owner's settings")
    }

    @Test func restoreKeepsWhatOnlyTheForeignIgnoreFileNamed() throws {
        let f = try GitFixture(files: ["a.txt": "one"])
        try f.write("notes.txt", "the owner's notes")
        let (recorded, tip) = try foreign(f, [".gitignore": "notes.txt\n", "src/foreign.txt": "nobody reviewed this"])
        try f.write("draft.txt", "not committed")
        let restored = try #require(try f.ws.restoreMain(to: recorded, from: tip, stamp: Self.stamp, recordStillStands: { true }))
        #expect(restored.rootReset)
        #expect(try files(f, restored.savedCommit) == ["a.txt", ".gitignore", "src/foreign.txt", "draft.txt"])
        for path in [".gitignore", "src/foreign.txt", "draft.txt"] { #expect(text(f, path) == nil, "\(path) is still there") }
        #expect(text(f, "notes.txt") == "the owner's notes")
    }

    /// The owner's adopt of a commit whose `.gitignore` does not name the file yet.
    @Test func adoptKeepsWhatTheAdoptedCommitDoesNotIgnore() throws {
        let f = try GitFixture(files: ["a.txt": "one"])
        let (earlier, tip) = try foreign(f, [".gitignore": "notes.txt\n", "later.txt": "later"])
        try f.write("notes.txt", "the owner's notes")
        let ws = f.ws
        #expect(try ws.withMainLock { try ws.swapMainLocked(to: earlier, expecting: tip) })
        #expect(try f.git(["rev-parse", "refs/heads/main"]) == earlier)
        #expect(text(f, ".gitignore") == nil && text(f, "later.txt") == nil)
        #expect(text(f, "notes.txt") == "the owner's notes")
    }

    // MARK: What was saved goes, what changed since stays

    /// Everything saved leaves the checkout: nested, executable, a link inside the checkout, an empty file, and one the owner
    /// had staged; `main`'s own files are back. (Directories may stay, empty.)
    @Test func savedFilesLeaveTheCheckout() throws {
        let f = try GitFixture(files: ["a.txt": "one", "src/b.txt": "two"])
        let main = try f.git(["rev-parse", "main"])
        try f.write("a.txt", "edited")
        try f.write("new/deep/x.txt", "x")
        try f.write("src/empty.txt", "")
        let tool = try f.write("tool.sh", "#!/bin/sh\n")
        #expect(chmod(tool.path, 0o755) == 0)
        try FileManager.default.createSymbolicLink(atPath: f.root.appending(path: "alias").path, withDestinationPath: "a.txt")
        try f.write("staged.txt", "staged")
        try f.git(["add", "staged.txt"])
        let q = try #require(try f.ws.quarantineRoot(expectedMain: main, stamp: Self.stamp))
        #expect(try files(f, q.commit) == ["a.txt", "src/b.txt", "new/deep/x.txt", "src/empty.txt", "tool.sh", "alias", "staged.txt"])
        #expect(try f.git(["status", "--porcelain", "--ignored"]).split(separator: "\n").allSatisfy { $0.contains(".brahma") })
        #expect(text(f, "a.txt") == "one" && text(f, "src/b.txt") == "two")
        #expect(throws: (any Error).self) { try FileManager.default.attributesOfItem(atPath: f.root.appending(path: "alias").path) }
    }

    enum Change: String, CaseIterable, Sendable { case text, mode, link, directory, staged }

    /// Between the saving and the removal a saved file became another: it stays, whole, and the next look saves it again.
    @Test(arguments: Change.allCases) func aFileChangedAfterItWasSavedStays(_ change: Change) throws {
        let f = try GitFixture(files: ["a.txt": "one"])
        let main = try f.git(["rev-parse", "main"])
        let draft = try f.write("draft.txt", "first")
        try f.write("other.txt", "unchanged")
        if change == .staged { try f.git(["add", "draft.txt"]) }
        let seen = Seen()
        let ws = changing(f, seen) {
            switch change {
            case .text, .staged: try Data("second".utf8).write(to: draft)
            case .mode: _ = chmod(draft.path, 0o755)
            case .link:
                try FileManager.default.removeItem(at: draft)
                try FileManager.default.createSymbolicLink(atPath: draft.path, withDestinationPath: "a.txt")
            case .directory:
                try FileManager.default.removeItem(at: draft)
                try FileManager.default.createDirectory(at: draft, withIntermediateDirectories: false)
                try Data("second".utf8).write(to: draft.appending(path: "inner"))
            }
        }
        let q = try #require(try ws.quarantineRoot(expectedMain: main, stamp: Self.stamp))
        #expect(seen.times == 1)
        #expect(try f.git(["show", "\(q.commit):draft.txt"]) == "first")
        #expect(text(f, "other.txt") == nil, "an unchanged one goes")
        switch change {
        case .text, .staged: #expect(text(f, "draft.txt") == "second")
        case .mode: #expect(text(f, "draft.txt") == "first")
        case .link: #expect(try FileManager.default.destinationOfSymbolicLink(atPath: draft.path) == "a.txt")
        case .directory: #expect(text(f, "draft.txt/inner") == "second")
        }
        let next = try #require(try f.ws.quarantineRoot(expectedMain: main, stamp: "20261220-120100"))
        #expect(next.commit != q.commit && next.nameStatus.contains { $0.contains("draft.txt") }, "\(next.nameStatus)")
    }

    /// A directory on the way swapped for a link to one outside, with the same file in it: nothing is removed through it.
    @Test func removalFollowsNoLink() throws {
        let f = try GitFixture(files: ["a.txt": "one"])
        let main = try f.git(["rev-parse", "main"])
        try f.write("new/x.txt", "the same bytes")
        let outside = try tempDir()
        let twin = outside.appending(path: "x.txt")
        try Data("the same bytes".utf8).write(to: twin)
        let seen = Seen(), new = f.root.appending(path: "new")
        let ws = changing(f, seen) {
            try FileManager.default.removeItem(at: new)
            try FileManager.default.createSymbolicLink(at: new, withDestinationURL: outside)
        }
        _ = try #require(try ws.quarantineRoot(expectedMain: main, stamp: Self.stamp))
        #expect(seen.times == 1)
        #expect(FileManager.default.contents(atPath: twin.path) == Data("the same bytes".utf8))
    }

    // MARK: The queue

    /// As before: a quarantine the owner accepted and the merge after it leave exactly `main` in the root, and the owner's
    /// ignored file beside it.
    @Test func afterAnAcceptAndALandingTheRootIsMain() async throws {
        let m = try MergeFixture()
        let f = GitFixture(existing: m.root)
        try CheckPinTests.commitMain(m, [".gitignore": "notes.txt\n"])
        let i = try await m.approved()
        try f.write("notes.txt", "the owner's notes")
        try f.write("stray.txt", "the owner's file")
        try await m.cycle()
        let ref = try f.git(["for-each-ref", "--format=%(refname)", "refs/brahma/quarantine/"])
        #expect(GitWorkspace.isQuarantineRef(ref), "\(ref)")
        #expect(text(f, "stray.txt") == nil && text(f, "notes.txt") == "the owner's notes")
        _ = try m.store.acceptMainCommit(companyId: m.company.id, ref: ref, owner: .test)
        m.world.clock.advance(120)
        try await m.cycle()
        #expect(try m.fresh(i).status == .done)
        #expect(try f.git(["status", "--porcelain"]).isEmpty)
        #expect(text(f, "stray.txt") == "the owner's file" && text(f, "notes.txt") == "the owner's notes")
        #expect(text(f, "src/work.txt") != nil)
    }
}
