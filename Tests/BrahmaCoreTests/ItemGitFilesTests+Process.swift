import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaSafety

/// `ItemGitFilesTests`, with processes of the engine that are stopped on the way and times git goes by (process tier).
@Suite(.scratch, .processTier) struct ItemGitFilesProcessTests {
    private typealias World = ItemGitFilesTests.World

    enum Step: String, CaseIterable, Sendable { case claim, commit, reset }

    /// `step` on K-1 in a process of its own, which its git stops (SIGKILL): `git` are the cases of the stand-in (`CheckPinTests.standIn`).
    private static func stopped(in step: Step, _ w: World, git cases: String) async throws {
        let git = try CheckPinTests.standIn(cases: cases)
        await #expect(processExitsWith: .signal(SIGKILL)) { [step = step.rawValue as String, root = w.f.root.path as String, git = git as String] in
            _ = toolPathsInstalled; _ = worktreeHelperInstalled
            _ = try ToolPaths.install(forbiddenRoots: [], path: "\(git):\(CheckPinTests.path)").get()
            let ws = GitWorkspace(root: URL(fileURLWithPath: root, isDirectory: true)), wt = ws.worktreePath(key: "K-1")
            switch try #require(Step(rawValue: step)) {
            case .claim: try ws.addWorktree(key: "K-1")
            case .commit: try ws.commitAll(in: wt, message: "work")
            case .reset: try ws.resetHard(in: wt, to: try #require(try ws.head(of: GitWorkspace.mainRef)))
            }
        }
    }

    /// K-1 given back, and its next claim stopped once its git was to fill the checkout. `goesOn`: that git then does so by itself, in its
    /// own time. What it leaves when it is done.
    private static func stoppedClaim(_ w: World, goesOn: Bool) async throws -> URL {
        try w.ws.removeWorktree(key: "K-1", keepIf: { false })
        let done = try tempDir().appending(path: "done"), real = try ToolPaths.engine().get().git
        let act = goesOn ? "/bin/sleep 1; '\(real)' \"$@\"; echo x > '\(done.path)'" : ":"
        try await stopped(in: .claim, w, git: "*\" read-tree \"*) kill -9 $PPID; \(act); exit;;")
        #expect(FileManager.default.fileExists(atPath: w.wt.appending(path: ".git").path), "the fixture holds: it was begun")
        return done
    }

    /// A checkout that was not finished is no checkout: nothing is committed or reset in it, and the next claim makes it anew.
    @Test(arguments: [false, true]) func checkoutThatWasNotFinishedIsMadeAnew(gitGoesOn: Bool) async throws {
        let w = try World(), fm = FileManager.default
        let done = try await Self.stoppedClaim(w, goesOn: gitGoesOn), tip = try w.branch
        #expect(!w.ws.hasCheckout(key: "K-1"))
        try w.ws.addWorktree(key: "K-1")
        #expect(fm.fileExists(atPath: done.path) == gitGoesOn, "a git that is still at work there is waited for")
        #expect(w.ws.hasCheckout(key: "K-1"))
        #expect(try w.branch == tip && w.f.git(["status", "--porcelain"], in: w.wt) == "")
        #expect(try Set(fm.contentsOfDirectory(atPath: w.wt.path)) == [".git", "a.txt", "b.txt", "c.txt"])
        #expect(try Set(fm.contentsOfDirectory(atPath: w.git.appending(path: "worktrees/K-1").path)) == ["HEAD", "commondir", "gitdir", "index"])
        // The agent works there, and the engine.
        try w.f.write("d.txt", "four", in: w.wt)
        try w.f.git(["add", "d.txt"], in: w.wt); try w.f.git(["commit", "-qm", "the agent's"], in: w.wt)
        #expect(try w.f.git(["show", "--format=", "--name-status", "item/K-1"]) == "A\td.txt")
        try w.f.write("e.txt", "five", in: w.wt)
        #expect(try w.ws.commitAll(in: w.wt, message: "more") == w.branch)
        #expect(try w.f.git(["show", "--format=", "--name-status", "item/K-1"]) == "A\te.txt")
        try w.ws.resetHard(in: w.wt, to: w.first)
        #expect(try w.branch == w.first && w.f.git(["status", "--porcelain"], in: w.wt) == "")
        #expect(w.tampers.all.isEmpty)
    }

    /// Before it is made anew nothing is taken from it: what is not there yet would be recorded as deleted.
    @Test func checkoutThatWasNotFinishedIsNotCommitted() async throws {
        let w = try World()
        _ = try await Self.stoppedClaim(w, goesOn: false)
        let tip = try w.branch
        #expect(throws: GitError.self) { try w.ws.commitAll(in: w.wt, message: "work") }
        #expect(throws: GitError.self) { try w.ws.resetHard(in: w.wt, to: w.main) }
        #expect(try w.ws.removeWorktree(key: "K-1", keepIf: { false }) == nil)
        #expect(try w.branch == tip)
        for place in [w.wt, w.git.appending(path: "worktrees/K-1")] { #expect(!FileManager.default.fileExists(atPath: place.path)) }
        try w.ws.addWorktree(key: "K-1")
        #expect(try w.ws.hasCheckout(key: "K-1") && w.f.git(["status", "--porcelain"], in: w.wt) == "")
    }

    /// Stopped while it took the item's record away, before each of its entries: the next claim has the branch, and nothing of that record
    /// is left. Those of the owner's worktrees stay, also where the folder is gone or has a name like the ones the engine gives.
    @Test(arguments: 0..<4) func recordWhoseRemovalWasCutOffIsCleared(before entry: Int) async throws {
        let w = try World(), fm = FileManager.default, dir = try tempDir(), records = w.git.appending(path: "worktrees")
        func names() throws -> Set<String> { try Set(fm.contentsOfDirectory(atPath: records.path)) }
        for name in ["here", "gone", "\(EngineFiles.removingPrefix)mine"] { try w.f.git(["worktree", "add", "-q", "--detach", dir.appending(path: name).path]) }
        try fm.removeItem(at: dir.appending(path: "gone"))
        let owners = try names().subtracting(["K-1"])
        #expect(owners.count == 3)
        await #expect(processExitsWith: .signal(SIGKILL)) { [entry = entry as Int, root = w.f.root.path as String] in
            _ = toolPathsInstalled; _ = worktreeHelperInstalled
            nonisolated(unsafe) var left = entry
            EngineFiles.removalProbe = { parent, _ in
                guard parent.contains("/.git/worktrees/\(EngineFiles.removingPrefix)") else { return }
                if left == 0 { kill(getpid(), SIGKILL) }
                left -= 1
            }
            try GitWorkspace(root: URL(fileURLWithPath: root, isDirectory: true)).removeWorktree(key: "K-1", keepIf: { false })
        }
        let cut = try #require(try names().subtracting(owners).first), tip = try w.branch
        #expect(try cut.hasPrefix(EngineFiles.removingPrefix) && fm.contentsOfDirectory(atPath: records.appending(path: cut).path).count == 4 - entry,
                "the fixture holds: it was stopped there")
        // Whoever holds the records' lock, in this process or another, may still be at that removal: nothing is taken from it.
        var ws = w.ws
        ws.lockTimeout = 0.2
        let held = open(ws.lockDirectory.appending(path: "+worktrees.lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        try #require(held >= 0 && flock(held, LOCK_EX | LOCK_NB) == 0)
        ws.forgetCutOff()
        #expect(throws: GitError.self) { try ws.addWorktree(key: "K-1") }
        #expect(try names() == owners.union([cut]))
        close(held)
        try ws.addWorktree(key: "K-1")
        #expect(try names() == owners.union(["K-1"]))
        #expect(try w.branch == tip && w.f.git(["status", "--porcelain", "--branch"], in: w.wt) == "## item/K-1")
        #expect(w.tampers.all.isEmpty)
    }

    /// Stopped while it held git's lock on the item's branch or index: whatever comes next there finds the way free.
    @Test(arguments: [(Step.commit, "refs/heads/item/K-1.lock"), (.commit, "worktrees/K-1/index.lock"), (.reset, "worktrees/K-1/index.lock")], Step.allCases)
    func lockOfAStoppedProcessIsLetGo(_ cut: (step: Step, lock: String), next: Step) async throws {
        let w = try World(), lock = w.git.appending(path: cut.lock).path
        try await Self.stopped(in: cut.step, w, git: "*) if [ -e '\(lock)' ]; then kill -9 $PPID; exit; fi;;")
        #expect(FileManager.default.fileExists(atPath: lock), "the fixture holds: it was stopped there")
        let committed = try w.branch != w.first
        #expect(committed == (cut.step == .commit && cut.lock.hasSuffix("index.lock")))
        switch next {
        case .claim:
            try w.ws.addWorktree(key: "K-1")
            #expect(try w.f.git(["status", "--porcelain"], in: w.wt) == (committed ? "" : "?? c.txt"), "the index follows the branch")
            try w.f.git(["add", "c.txt"], in: w.wt); try w.f.git(["commit", "-qm", "the agent's", "--allow-empty"], in: w.wt)
        case .commit:
            try w.f.write("d.txt", "four", in: w.wt)
            #expect(try w.ws.commitAll(in: w.wt, message: "more") == w.branch)
        case .reset:
            try w.ws.resetHard(in: w.wt, to: w.main)
            #expect(try w.branch == w.main)
        }
        #expect(try w.f.git(["status", "--porcelain"], in: w.wt) == "")
        #expect(w.locks().isEmpty && w.tampers.all.isEmpty)
    }

    /// A reset goes by the checkout's own index: what it staged goes, ignored or not, and a file that is as it should be is not written again.
    @Test func resetGoesByTheCheckoutsOwnIndex() throws {
        let w = try World()
        let exclude = w.git.appending(path: "info/exclude")
        try (String(contentsOf: exclude, encoding: .utf8) + "*.log\n").write(to: exclude, atomically: true, encoding: .utf8)
        try w.f.write("staged.log", "staged", in: w.wt); try w.f.write("kept.log", "ignored", in: w.wt)
        try w.f.git(["add", "-f", "staged.log"], in: w.wt)
        func inode(_ name: String) throws -> Int? { try FileManager.default.attributesOfItem(atPath: w.wt.appending(path: name).path)[.systemFileNumber] as? Int }
        // Changed right after git looked, to a text as long: only the index's own time tells git to look again.
        let b = w.wt.appending(path: "b.txt")
        try Data("two".utf8).write(to: b)
        try w.f.git(["update-index", "-q", "--refresh"], in: w.wt)
        try Data("2nd".utf8).write(to: b)
        let untouched = try inode("a.txt")
        Thread.sleep(forTimeInterval: 1.1)
        try w.ws.resetHard(in: w.wt, to: w.first)
        let left = Set(try FileManager.default.contentsOfDirectory(atPath: w.wt.path))
        #expect(left == [".git", "a.txt", "b.txt", "kept.log"])
        #expect(try String(contentsOf: b, encoding: .utf8) == "two")
        #expect(try inode("a.txt") == untouched)
        #expect(try w.f.git(["status", "--porcelain"], in: w.wt) == "")
    }
}
