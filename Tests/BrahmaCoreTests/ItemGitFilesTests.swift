import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// What the engine writes beside an item's checkout (the index, the branch and its log, the checkout's record) is written there and
/// nowhere else, whatever is at those names (`GitWorkspace+ItemFiles.swift`).
@Suite(.scratch) struct ItemGitFilesTests {
    /// Something in the place of one of those files that leads to a file of the owner's, outside the workspace.
    enum Planted: String, CaseIterable, Sendable {
        case index, indexToNothing, indexHardLink, headLog, headLogFolder, branchLog, branchLogToNothing, branchLogHardLink, branchLogFolder

        /// Where it is, under `.git`.
        var place: String {
            switch self {
            case .index, .indexToNothing, .indexHardLink: "worktrees/K-1/index"
            case .headLog: "worktrees/K-1/logs/HEAD"
            case .headLogFolder: "worktrees/K-1/logs"
            case .branchLog, .branchLogToNothing, .branchLogHardLink: "logs/refs/heads/item/K-1"
            case .branchLogFolder: "logs/refs/heads/item"
            }
        }
    }

    enum Operation: String, CaseIterable, Sendable { case commit, reset }

    /// A workspace with the item K-1 one commit ahead of `main`, an uncommitted file in its checkout, and a folder of the owner's.
    struct World {
        let f: GitFixture, wt: URL, main: String, first: String, owner: URL
        let tampers = GitWorkspaceTests.TamperLog()
        var ws: GitWorkspace

        init() throws {
            f = try GitFixture(files: ["a.txt": "one"])
            wt = try f.ws.addWorktree(key: "K-1")
            main = try #require(try f.ws.head(of: GitWorkspace.mainRef))
            try f.write("b.txt", "two", in: wt)
            first = try #require(try f.ws.commitAll(in: wt, message: "first"))
            try f.write("c.txt", "three", in: wt)
            owner = try tempDir().appending(path: "owner", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: owner, withIntermediateDirectories: true)
            for name in ["doc", "HEAD", "K-1"] { try "OWNER\n".write(to: owner.appending(path: name), atomically: true, encoding: .utf8) }
            ws = f.ws
            let log = tampers
            ws.onWorktreeTamper = { key, detail in log.add("\(key): \(detail)") }
        }

        var git: URL { f.root.appending(path: ".git") }
        var branch: String? { get throws { try f.ws.head(of: "refs/heads/item/K-1") } }

        func plant(_ what: Planted) throws {
            let fm = FileManager.default, url = git.appending(path: what.place)
            try? fm.removeItem(at: url)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            switch what {
            case .index, .headLog, .branchLog: try fm.createSymbolicLink(atPath: url.path, withDestinationPath: owner.appending(path: "doc").path)
            case .indexToNothing, .branchLogToNothing:
                try fm.createSymbolicLink(atPath: url.path, withDestinationPath: owner.appending(path: "new").path)
            case .headLogFolder, .branchLogFolder: try fm.createSymbolicLink(atPath: url.path, withDestinationPath: owner.path)
            case .indexHardLink, .branchLogHardLink: try #require(link(owner.appending(path: "doc").path, url.path) == 0)
            }
        }

        /// The owner's folder: each name and what it holds.
        func owned() throws -> [String: String] {
            var out: [String: String] = [:]
            for name in try FileManager.default.contentsOfDirectory(atPath: owner.path) {
                out[name] = String(decoding: try Data(contentsOf: owner.appending(path: name)), as: UTF8.self)
            }
            return out
        }

        func run(_ operation: Operation) throws {
            switch operation {
            case .commit: _ = try ws.commitAll(in: wt, message: "work")
            case .reset: try ws.resetHard(in: wt, to: main)
            }
        }

        /// No lock file of the engine's stays behind.
        func locks() -> [String] {
            ["worktrees/K-1/index.lock", "refs/heads/item/K-1.lock"].filter { FileManager.default.fileExists(atPath: git.appending(path: $0).path) }
        }
    }

    static let ownersFolder = ["doc": "OWNER\n", "HEAD": "OWNER\n", "K-1": "OWNER\n"]

    /// Does `step` over and over beside the engine.
    private final class Beside: @unchecked Sendable {
        private let lock = NSLock(), done = DispatchSemaphore(value: 0)
        private var stopped = false
        init(_ step: @escaping @Sendable () -> Void) {
            Thread.detachNewThread { [self] in   // scope-escape: makes no scratch dirs
                while !lock.withLock({ stopped }) { step() }
                done.signal()
            }
        }
        func stop() { lock.withLock { stopped = true }; done.wait() }
    }

    @Test(arguments: Planted.allCases, Operation.allCases)
    func plantedFileIsRefusedReportedAndRemoved(_ what: Planted, _ operation: Operation) throws {
        let w = try World()
        try w.plant(what)
        #expect(throws: GitError.self) { try w.run(operation) }
        #expect(try w.owned() == Self.ownersFolder, "nothing of the owner's was written")
        #expect(try w.branch == w.first, "nothing was moved")
        #expect(w.tampers.all.count == 1 && w.tampers.all[0].hasPrefix("K-1: .git/\(what.place) "), "\(w.tampers.all)")
        // It is gone, so the next one works as ever.
        try w.run(operation)
        #expect(try w.owned() == Self.ownersFolder)
        #expect(try w.branch != w.first)
        #expect(w.tampers.all.count == 1, "one alert for one tamper: \(w.tampers.all)")
        #expect(try w.f.git(["status", "--porcelain"], in: w.wt) == "", "the checkout's own index follows the branch")
        #expect(w.locks().isEmpty)
    }

    /// Put there after the engine looked, while it works: still nothing is written through it.
    @Test(arguments: Planted.allCases, Operation.allCases)
    func filePlantedAfterTheCheckIsNotWrittenThrough(_ what: Planted, _ operation: Operation) throws {
        var w = try World()
        let planting = w
        w.ws.testHook = { stage in if stage == "checked" { try? planting.plant(what) } }
        try? w.run(operation)
        #expect(try w.owned() == Self.ownersFolder, "nothing of the owner's was written")
        #expect(w.locks().isEmpty)
        w.ws.testHook = nil
        // Whatever became of that one, the item goes on.
        try? w.run(operation)
        try w.f.write("d.txt", "four", in: w.wt)
        let sha = try #require(try w.ws.commitAll(in: w.wt, message: "after"))
        #expect(try w.branch == sha)
        #expect(try w.owned() == Self.ownersFolder)
        #expect(try w.f.git(["status", "--porcelain"], in: w.wt) == "")
    }

    /// The branch's log can be put in place before the item is.
    @Test func newItemsBranchLogIsNotWrittenThrough() throws {
        let w = try World()
        try FileManager.default.createSymbolicLink(atPath: w.git.appending(path: "logs/refs/heads/item/K-2").path,
                                                   withDestinationPath: w.owner.appending(path: "doc").path)
        try w.ws.addWorktree(key: "K-2")
        #expect(try w.owned() == Self.ownersFolder)
        #expect(try w.f.ws.head(of: "refs/heads/item/K-2") == w.main)
    }

    /// An index that keeps a part of itself in another file: that file is not touched.
    @Test func splitIndexIsNotFollowed() throws {
        let w = try World(), fm = FileManager.default, record = w.git.appending(path: "worktrees/K-1")
        try w.f.git(["update-index", "--split-index"], in: w.wt)
        let shared = try #require(try fm.contentsOfDirectory(atPath: record.path).first { $0.hasPrefix("sharedindex.") })
        let kept = w.owner.appending(path: "shared"), old = Date(timeIntervalSince1970: 1_000_000_000)
        try fm.moveItem(at: record.appending(path: shared), to: kept)
        try fm.setAttributes([.modificationDate: old], ofItemAtPath: kept.path)
        try fm.createSymbolicLink(at: record.appending(path: shared), withDestinationURL: kept)
        try w.run(.reset)
        #expect(try fm.attributesOfItem(atPath: kept.path)[.modificationDate] as? Date == old)
        #expect(try w.branch == w.main)
        #expect(try w.f.git(["status", "--porcelain"], in: w.wt) == "")
    }

    /// A path that ends like the name of that part of an index is none, wherever it ends: the reset goes by the checkout's own index.
    @Test(arguments: 0..<8) func pathThatEndsInLinkIsNoSplitIndex(_ length: Int) throws {
        let w = try World(), name = String(repeating: "k", count: length) + "link"
        try w.f.write(name, "x", in: w.wt)
        let tip = try #require(try w.ws.commitAll(in: w.wt, message: "work"))
        let exclude = w.git.appending(path: "info/exclude")
        try (String(contentsOf: exclude, encoding: .utf8) + "*.log\n").write(to: exclude, atomically: true, encoding: .utf8)
        try w.f.write("0.log", "staged", in: w.wt)
        try w.f.git(["add", "-f", "0.log"], in: w.wt)
        try w.ws.resetHard(in: w.wt, to: tip)
        #expect(!FileManager.default.fileExists(atPath: w.wt.appending(path: "0.log").path))
        #expect(try w.f.git(["status", "--porcelain"], in: w.wt) == "")
    }

    /// The branch goes with its log, which git removes by its path.
    @Test(arguments: [Planted.branchLog, .branchLogToNothing, .branchLogHardLink, .branchLogFolder])
    func deletedBranchTakesNothingElseWithIt(_ what: Planted) throws {
        let w = try World()
        try w.ws.removeWorktree(key: "K-1", keepIf: { false })
        try w.plant(what)
        try w.ws.deleteBranch(key: "K-1")
        #expect(try w.branch == nil && w.owned() == Self.ownersFolder)
        #expect(w.tampers.all.count == 1 && w.tampers.all[0].hasPrefix("K-1: .git/\(what.place) "), "\(w.tampers.all)")
    }

    /// An empty folder at the name of a new item's branch goes, as git has it; one with a branch in it stays.
    @Test func folderAtANewBranch() throws {
        let w = try World(), refs = w.git.appending(path: "refs/heads/item")
        try FileManager.default.createDirectory(at: refs.appending(path: "K-2"), withIntermediateDirectories: false)
        try w.ws.addWorktree(key: "K-2")
        #expect(try w.ws.head(of: "refs/heads/item/K-2") == w.main)
        #expect(w.tampers.all == ["K-2: .git/refs/heads/item/K-2 is a folder"])
        try w.f.git(["branch", "item/K-3/more", "main"])
        #expect(throws: GitError.self) { try w.ws.addWorktree(key: "K-3") }
        #expect(try w.ws.head(of: "refs/heads/item/K-3/more") == w.main)
    }

    // MARK: The checkout's record

    /// The engine makes the record itself: it holds what the engine wrote, and git takes it for its own.
    @Test func checkoutsRecordIsTheEnginesOwn() throws {
        let w = try World(), fm = FileManager.default
        let made = try w.ws.addWorktree(key: "K-2"), record = w.git.appending(path: "worktrees/K-2")
        #expect(try Set(fm.contentsOfDirectory(atPath: record.path)) == ["HEAD", "commondir", "gitdir", "index"])
        #expect(try w.f.git(["status", "--porcelain", "--branch"], in: made) == "## item/K-2")
        #expect(try w.f.git(["worktree", "list", "--porcelain"]).contains("branch refs/heads/item/K-2"))
        #expect(try w.f.git(["fsck", "--no-dangling"], in: made, allowFailure: true) == "")
        // An agent's own git works there, its logs begun by it.
        try w.f.write("d.txt", "four", in: made)
        try w.f.git(["add", "d.txt"], in: made); try w.f.git(["commit", "-qm", "the agent's"], in: made)
        #expect(try w.f.git(["reflog", "show", "--format=%gs", "HEAD"], in: made).hasPrefix("commit: the agent's"))
        // It goes with the checkout, locked or not, and the item can be taken up again where it was.
        let tip = try w.f.ws.head(of: "refs/heads/item/K-2")
        try Data().write(to: record.appending(path: "locked"))
        try w.ws.removeWorktree(key: "K-2", keepIf: { false })
        #expect(!fm.fileExists(atPath: record.path))
        try w.ws.addWorktree(key: "K-2")
        #expect(try w.f.git(["rev-parse", "HEAD"], in: made) == tip)
        #expect(try w.f.git(["status", "--porcelain"], in: made) == "")
        #expect(w.tampers.all.isEmpty)
    }

    /// A branch that is checked out elsewhere is not taken from there.
    @Test func branchInUseElsewhereIsRefused() throws {
        let w = try World(), side = try tempDir().appending(path: "side")
        try w.f.git(["worktree", "add", "-q", "-b", "item/K-2", side.path])
        #expect(throws: GitError.self) { try w.ws.addWorktree(key: "K-2") }
        #expect(!FileManager.default.fileExists(atPath: w.ws.worktreePath(key: "K-2").path))
        // The same for a checkout that was moved there.
        try w.f.git(["worktree", "add", "-q", "-b", "other", try tempDir().appending(path: "K-3").path])
        #expect(throws: GitError.self) { try w.ws.addWorktree(key: "K-3") }
        #expect(try w.f.git(["worktree", "list"]).split(separator: "\n").count == 4, "nobody's record went")
    }

    /// Every record of the owner's worktrees stays, also of one whose folder is not there: a claim takes away the item's own only.
    @Test func ownersWorktreesAreKept() throws {
        let w = try World(), fm = FileManager.default, dir = try tempDir()
        for name in ["here", "gone", "away", "relative"] { try w.f.git(["worktree", "add", "-q", "--detach", dir.appending(path: name).path]) }
        try w.f.git(["worktree", "lock", dir.appending(path: "away").path])
        for name in ["gone", "away"] { try fm.removeItem(at: dir.appending(path: name)) }
        let records = w.git.appending(path: "worktrees"), pointer = records.appending(path: "relative/gitdir")
        let there = try String(contentsOf: pointer, encoding: .utf8)
        try (String(repeating: "../", count: 60) + there.dropFirst()).write(to: pointer, atomically: true, encoding: .utf8)
        try w.ws.addWorktree(key: "K-2")
        #expect(try Set(fm.contentsOfDirectory(atPath: records.path)) == ["K-1", "K-2", "here", "gone", "away", "relative"])
    }

    /// A checkout whose making was cut off before its record named its place is swept like every other that nobody holds.
    @Test func unfinishedCheckoutIsSweptWhateverItsRecordSays() throws {
        let w = try World(), fm = FileManager.default
        let place = try w.ws.addWorktree(key: "K-2"), record = w.git.appending(path: "worktrees/K-2")
        try w.ws.markUnfinished(key: "K-2")
        for named in [true, false] {
            if !named { try fm.removeItem(at: record.appending(path: "gitdir")) }
            #expect(!w.ws.hasCheckout(key: "K-2"))
            #expect(try w.ws.itemWorktrees().map(\.key) == ["K-1", "K-2"], "named: \(named)")
        }
        #expect(try w.ws.removeWorktree(key: "K-2", keepIf: { false }) == nil)
        for url in [place, record] { #expect(!fm.fileExists(atPath: url.path)) }
        #expect(try w.ws.itemWorktrees().map(\.key) == ["K-1"])
        try w.ws.addWorktree(key: "K-2")
        #expect(try w.ws.hasCheckout(key: "K-2") && w.f.git(["status", "--porcelain"], in: place) == "")
    }

    /// Made and taken away, over and over, beside another writer: nothing is written or removed outside the record.
    @Test func recordIsMadeAndRemovedBesideAnotherWriter() throws {
        let w = try World(), record = w.git.appending(path: "worktrees/K-1").path, owner = w.owner.path
        let beside = Beside {
            mkdir(record, 0o755)
            for (name, target) in [("locked", "doc"), ("index", "doc"), ("ORIG_HEAD", "doc"), ("logs", "")] { symlink("\(owner)/\(target)", "\(record)/\(name)") }
            for n in 0..<8 {
                mkdir("\(record)/d\(n)", 0o755); symlink(owner, "\(record)/l\(n)")
                renamex_np("\(record)/d\(n)", "\(record)/l\(n)", UInt32(RENAME_SWAP))
            }
        }
        for _ in 0..<12 {
            _ = try? w.ws.removeWorktree(key: "K-1", keepIf: { false })
            _ = try? w.ws.addWorktree(key: "K-1")
        }
        beside.stop()
        #expect(try w.owned() == Self.ownersFolder)
        try? w.ws.resetHard(in: w.wt, to: w.first)
        _ = try? w.ws.removeWorktree(key: "K-1", keepIf: { false })
        try w.ws.addWorktree(key: "K-1")
        #expect(try w.f.git(["status", "--porcelain"], in: w.wt) == "" && w.owned() == Self.ownersFolder)
    }

    /// The branch moved by a landing that rebases it.
    @Test(arguments: [Planted.branchLog, .branchLogToNothing, .branchLogHardLink, .branchLogFolder])
    func landingWritesNothingThroughTheBranchLog(_ what: Planted) throws {
        let w = try World()
        try w.f.write("m.txt", "main moves on")
        try w.f.git(["add", "m.txt"]); try w.f.git(["commit", "-qm", "main moves on"])
        let head = try #require(try w.f.ws.head(of: GitWorkspace.mainRef))
        try w.plant(what)
        guard case .rebased(let rebased) = try w.ws.landVerified(key: "K-1", verified: w.first, expectedMain: head, recordPending: { _ in }) else {
            Issue.record("not rebased"); return
        }
        #expect(try w.branch == rebased)
        #expect(try w.owned() == Self.ownersFolder)
    }

    /// The branch put back by the plan barrier.
    @Test func barrierWritesNothingThroughTheBranchLog() throws {
        let w = try World()
        try w.f.git(["clean", "-fdq"], in: w.wt)
        let before = try w.ws.planBarrier(key: "K-1", in: w.wt)
        try w.f.git(["update-ref", "refs/heads/item/K-1", w.main])
        try w.plant(.branchLog)
        #expect(throws: GitWorkspace.PlanBarrierError.self) { try w.ws.enforcePlanBarrier(before, key: "K-1", in: w.wt) }
        #expect(try w.owned() == Self.ownersFolder)
        #expect(try w.ws.enforcePlanBarrier(before, key: "K-1", in: w.wt).contains("moved ref refs/heads/item/K-1"))
        #expect(try w.branch == w.first)
        #expect(try w.owned() == Self.ownersFolder)
    }

    /// The barrier puts back the repository's refs, never through a folder of the checkout's record, and leaves the root checkout its own.
    @Test func barrierMovesNoRefThroughTheRecord() throws {
        let w = try World()
        try w.f.git(["clean", "-fdq"], in: w.wt)
        let refs = w.git.appending(path: "worktrees/K-1/refs")
        try FileManager.default.createDirectory(at: refs, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: refs.appending(path: "worktree"), withDestinationURL: w.git.appending(path: "refs/heads"))
        let before = try w.ws.planBarrier(key: "K-1", in: w.wt)
        try w.f.write("m.txt", "main moves on")
        try w.f.git(["add", "m.txt"]); try w.f.git(["commit", "-qm", "main moves on"])
        try w.f.git(["update-ref", "refs/bisect/bad", w.first])
        let head = try w.f.ws.head(of: GitWorkspace.mainRef)
        #expect(try w.ws.enforcePlanBarrier(before, key: "K-1", in: w.wt).isEmpty)
        #expect(try w.f.ws.head(of: GitWorkspace.mainRef) == head)
        #expect(try w.f.ws.head(of: "refs/bisect/bad") == w.first)
    }

    /// The branch comes back whatever a plan turn made of it.
    @Test(arguments: ["0000000000000000000000000000000000000000\n", "nothing\n", "", nil])
    func barrierPutsTheBranchBack(_ text: String?) throws {
        let w = try World(), ref = w.git.appending(path: "refs/heads/item/K-1")
        let before = try w.ws.planBarrier(key: "K-1", in: w.wt)
        try FileManager.default.removeItem(at: ref)
        try text?.write(to: ref, atomically: false, encoding: .utf8)
        #expect(try w.ws.enforcePlanBarrier(before, key: "K-1", in: w.wt) == ["removed ref refs/heads/item/K-1"])
        #expect(try w.branch == w.first)
    }

    // MARK: What git makes of what the engine wrote

    @Test func gitReadsTheBranchItsLogAndTheIndex() throws {
        let w = try World()
        let second = try #require(try w.ws.commitAll(in: w.wt, message: "K-1: second\n\n  and more"))
        try w.ws.resetHard(in: w.wt, to: w.first)
        let log = try w.f.git(["reflog", "show", "--format=%H %gs", "item/K-1"]).split(separator: "\n").map(String.init)
        #expect(log == ["\(w.first) reset: moving to \(w.first)", "\(second) K-1: second and more", "\(w.first) first",
                        "\(w.main) branch: Created from refs/heads/main"])
        #expect(try w.f.git(["rev-parse", "item/K-1@{1}"]) == second)
        #expect(try w.f.git(["fsck", "--no-dangling"], allowFailure: true) == "")
        #expect(try w.f.git(["status", "--porcelain"], in: w.wt) == "")
        // An agent's own git goes on from there, and the engine from what it left, packed or not.
        try w.f.write("d.txt", "four", in: w.wt)
        try w.f.git(["add", "d.txt"], in: w.wt); try w.f.git(["commit", "-qm", "the agent's"], in: w.wt)
        try w.f.git(["pack-refs", "--all", "--prune"])
        try w.f.write("e.txt", "five", in: w.wt)
        let last = try #require(try w.ws.commitAll(in: w.wt, message: "last"))
        #expect(try w.branch == last)
        #expect(try w.f.git(["log", "--format=%s", "main..item/K-1"]) == "last\nthe agent's\nfirst")
        #expect(w.tampers.all.isEmpty)
    }

    /// The item's branch or index held by another git: nothing moves, and that git's lock stays its own.
    @Test func locksOfAnotherGitAreKept() throws {
        let w = try World()
        let ref = w.git.appending(path: "refs/heads/item/K-1.lock"), index = w.git.appending(path: "worktrees/K-1/index.lock")
        try "held".write(to: ref, atomically: true, encoding: .utf8)
        #expect(throws: GitError.self) { try w.ws.commitAll(in: w.wt, message: "work") }
        #expect(try w.branch == w.first && String(contentsOf: ref, encoding: .utf8) == "held")
        try FileManager.default.removeItem(at: ref)
        try "held".write(to: index, atomically: true, encoding: .utf8)
        #expect(throws: GitError.self) { try w.ws.resetHard(in: w.wt, to: w.main) }
        #expect(try w.branch == w.first && String(contentsOf: index, encoding: .utf8) == "held")
        #expect(FileManager.default.fileExists(atPath: w.wt.appending(path: "c.txt").path), "nothing was reset")
        // A landing that finds the branch held moves nothing, and it is not the company's fault.
        try w.f.write("m.txt", "main moves on")
        try w.f.git(["add", "m.txt"]); try w.f.git(["commit", "-qm", "main moves on"])
        let head = try #require(try w.f.ws.head(of: GitWorkspace.mainRef))
        try "held".write(to: ref, atomically: true, encoding: .utf8)
        #expect(try w.ws.landVerified(key: "K-1", verified: w.first, expectedMain: head, recordPending: { _ in }) == .branchMoved(head: w.first))
        try FileManager.default.removeItem(at: ref)
        // One that lets go in time is waited for.
        var ws = w.ws
        ws.gitRetryProbe = { _ in try? FileManager.default.removeItem(at: index) }
        try ws.resetHard(in: w.wt, to: w.main)
        #expect(try w.branch == w.main && w.locks().isEmpty)
    }

    // MARK: A process of the engine that was stopped on the way (`ItemGitFilesProcessTests`)

    /// The engine's own git lock while its process is still there (or its git, which holds the descriptor on): it is not taken from it.
    @Test func lockOfAProcessAtWorkIsKept() throws {
        let w = try World(), index = w.git.appending(path: "worktrees/K-1/index.lock")
        try "brahma\n".write(to: index, atomically: true, encoding: .utf8)
        var ws = w.ws
        ws.lockTimeout = 0.3
        let held = open(ws.lockDirectory.appending(path: "K-1.git.lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        try #require(held >= 0 && flock(held, LOCK_EX | LOCK_NB) == 0)
        for step in [{ try ws.resetHard(in: w.wt, to: w.main) }, { _ = try ws.addWorktree(key: "K-1") }] {
            #expect(throws: GitError.self) { try step() }
        }
        #expect(try w.branch == w.first && FileManager.default.fileExists(atPath: index.path))
        close(held)
        try ws.resetHard(in: w.wt, to: w.main)
        #expect(try w.branch == w.main && w.locks().isEmpty)
    }

    /// The engine's own git lock on an item's index says that the index is still to follow the branch, however old it is: the merge
    /// queue's self-heal, which takes away what others left, leaves it to the item's next claim. Only that one.
    @Test func selfHealLeavesTheEnginesOwnIndexLock() throws {
        let w = try World(), index = w.git.appending(path: "worktrees/K-1/index"), before = try Data(contentsOf: index)
        #expect(try w.ws.commitAll(in: w.wt, message: "second") != nil)
        // As a process leaves it that is stopped between the branch and the index.
        try before.write(to: index)
        let own = w.git.appending(path: "worktrees/K-1/index.lock"), other = w.git.appending(path: "refs/heads/item/K-1.lock")
        for lock in [own, other] { try Data("brahma\n".utf8).write(to: lock); Kept.date(lock, ago: 3600) }
        #expect(try w.ws.healWorkspace() == ["refs/heads/item/K-1.lock"])
        #expect(w.ws.needsWorktree(key: "K-1"))
        try w.ws.addWorktree(key: "K-1")
        #expect(try w.f.git(["status", "--porcelain"], in: w.wt) == "", "the index follows the branch")
        #expect(w.locks().isEmpty && !w.ws.needsWorktree(key: "K-1"))
    }

    /// A claim that fails leaves no word of an unfinished checkout, and one that was not begun is none.
    @Test func claimThatFailedCanBeRepeated() throws {
        let w = try World()
        try w.ws.removeWorktree(key: "K-1", keepIf: { false })
        var ws = w.ws
        ws.checkoutProbe = { try? FileManager.default.moveItem(at: $0, to: $0.deletingLastPathComponent().appending(path: "K-7")) }
        #expect(throws: GitError.self) { try ws.addWorktree(key: "K-1") }
        #expect(try FileManager.default.contentsOfDirectory(atPath: ws.lockDirectory.path).filter { !$0.hasSuffix(".lock") }.isEmpty)
        try w.ws.addWorktree(key: "K-1")
        #expect(try w.ws.hasCheckout(key: "K-1") && w.f.git(["status", "--porcelain"], in: w.wt) == "")
    }

    /// Neither index nor logs, as after a cleaning: nothing odd, and the engine goes on.
    @Test(arguments: Operation.allCases)
    func missingIndexAndLogsAreOrdinary(_ operation: Operation) throws {
        let w = try World()
        for place in ["worktrees/K-1/index", "worktrees/K-1/logs", "logs/refs/heads/item/K-1"] {
            try? FileManager.default.removeItem(at: w.git.appending(path: place))
        }
        try w.run(operation)
        #expect(try w.branch != w.first && w.f.git(["status", "--porcelain"], in: w.wt) == "")
        #expect(try w.f.git(["reflog", "show", "item/K-1"]).split(separator: "\n").count == 1)
        #expect(w.tampers.all.isEmpty)
    }
}
