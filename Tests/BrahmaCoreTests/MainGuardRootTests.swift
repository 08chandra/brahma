import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaSafety

/// The owner's git goes on while the engine puts the root checkout back. By the time the engine gets to the files, `HEAD` may name another
/// branch, or `main` another commit: neither is the engine's to move. Real git throughout; the owner acts right before one of the engine's calls.
@Suite(.scratch) struct MainGuardRootTests {
    static let stamp = "20261221-120000"
    enum Owner: String, CaseIterable, Sendable { case switches, commitsDetached, commitsOnMain }
    enum Engine: String, CaseIterable, Sendable { case restore, adopt, quarantine }

    /// The owner's one step, run by the git call it is due at.
    private final class Step: @unchecked Sendable {
        private let lock = NSLock()
        private var calls = 0, done = false
        let due: (Int) -> Bool, act: () throws -> Void
        init(due: @escaping (Int) -> Bool, act: @escaping () throws -> Void) { self.due = due; self.act = act }
        var taken: Bool { lock.withLock { done } }
        func call() {
            let now = lock.withLock { () -> Bool in
                calls += 1
                guard !done, due(calls) else { return false }
                done = true
                return true
            }
            guard now else { return }
            do { try act() } catch { Issue.record("the owner's step failed: \(error)") }
        }
        func watch(_ ws: GitWorkspace) -> GitWorkspace {
            var ws = ws
            ws.gitTempObserver = { [self] _ in call() }
            return ws
        }
    }

    /// `recorded` is the engine's `main`, `tip` where `main` stands, `feature` a commit that only the owner's branch of that name has.
    private struct Place {
        let f: GitFixture, recorded: String, tip: String, feature: String

        init(_ engine: Engine) throws {
            f = try GitFixture(files: ["a.txt": "one", "b.txt": "two"])
            recorded = try f.git(["rev-parse", "refs/heads/main"])
            try f.git(["switch", "-q", "-c", "feature"])
            feature = try Self.commit(f, "f.txt", "the feature's")
            try f.git(["switch", "-q", "main"])
            if engine == .quarantine {
                try f.write("stray.txt", "not committed")
                try f.write("gone.txt", "only staged"); try f.git(["add", "gone.txt"])
                try FileManager.default.removeItem(at: f.root.appending(path: "gone.txt"))
                tip = recorded
            } else {
                tip = try Self.commit(f, "own.txt", "on main by mistake")
            }
        }
        /// The same place again, in a folder of its own.
        init(copy p: Place) throws {
            let root = try tempDir().appending(path: "ws", directoryHint: .isDirectory)
            try FileManager.default.copyItem(at: p.f.root, to: root)
            f = GitFixture(existing: root); recorded = p.recorded; tip = p.tip; feature = p.feature
        }

        @discardableResult
        static func commit(_ f: GitFixture, _ path: String, _ text: String) throws -> String {
            try f.write(path, text)
            try f.git(["add", path]); try f.git(["-c", "core.hooksPath=/dev/null", "commit", "-q", "-m", path])
            return try f.git(["rev-parse", "HEAD"])
        }
        func restore(_ ws: GitWorkspace) throws -> GitWorkspace.ForeignRestore? {
            try ws.restoreMain(to: recorded, from: f.git(["rev-parse", "refs/heads/main"]), stamp: MainGuardRootTests.stamp, recordStillStands: { true })
        }
        func run(_ engine: Engine, _ ws: GitWorkspace, behind: (any Error) -> Void = { _ in }) throws {
            switch engine {
            case .restore: _ = try restore(ws)
            case .adopt: _ = try ws.withMainLock { try ws.swapMainLocked(to: recorded, expecting: tip, recorded: tip, rootBehind: behind) }
            case .quarantine: _ = try ws.quarantineRoot(expectedMain: recorded, stamp: MainGuardRootTests.stamp)
            }
        }
        var head: String { get throws { try f.git(["symbolic-ref", "-q", "HEAD"], allowFailure: true) } }
        var movedBack: Bool {
            (try? String(contentsOf: f.root.appending(path: ".git/refs/heads/main"), encoding: .utf8))?.hasPrefix(recorded) == true
        }
    }

    /// Whatever call the owner's step comes before: their branch names its commit still, a detached `HEAD` too, and a commit they make on
    /// `main` is in a ref. (`reset --hard <commit>` moves the branch `HEAD` names at that moment.)
    @Test(arguments: Owner.allCases, Engine.allCases) func noCommitOfTheOwnersLosesItsName(_ owner: Owner, _ engine: Engine) throws {
        let first = try Place(engine)
        var k = 0
        while try autoreleasepool(invoking: { try walk(owner, engine, first, before: k + 1) }) { k += 1 }
        #expect(k > 10, "the walk went through the calls: \(k)")
    }

    /// One round, with the owner's step before the `k`th call. False when there are fewer calls.
    private func walk(_ owner: Owner, _ engine: Engine, _ first: Place, before k: Int) throws -> Bool {
        let p = try Place(copy: first), made = Made()
        let step = Step(due: { $0 == k }) {
            switch owner {
            case .switches: try p.f.git(["switch", "-q", "feature"])
            case .commitsDetached: try p.f.git(["switch", "-q", "--detach"]); made.commit = try Place.commit(p.f, "walk.txt", "walked")
            case .commitsOnMain: made.commit = try Place.commit(p.f, "walk.txt", "walked")
            }
        }
        var result = "done"
        do { try p.run(engine, step.watch(p.f.ws)) } catch { result = "\(error)" }
        guard step.taken else { return false }
        let at: Comment = "before call \(k): \(result)"
        #expect(try p.f.git(["rev-parse", "refs/heads/feature"]) == p.feature, at)
        switch owner {
        case .switches: #expect(try p.head == "refs/heads/feature", at)
        case .commitsDetached: #expect(try p.head.isEmpty && p.f.git(["rev-parse", "HEAD"]) == made.commit, at)
        case .commitsOnMain: #expect(try !p.f.git(["for-each-ref", "--contains", made.commit]).isEmpty, at)
        }
        if engine != .quarantine {
            #expect(try !p.f.git(["for-each-ref", "--contains", p.tip]).isEmpty || engine == .adopt, at)
        }
        // The guard's next look brings `main` back, whatever became of this one, and keeps what it finds there.
        if engine == .restore {
            if try p.f.git(["rev-parse", "refs/heads/main"]) != p.recorded { #expect(try p.restore(p.f.ws) != nil, at) }
            #expect(try p.f.git(["rev-parse", "refs/heads/main"]) == p.recorded, at)
            if !made.commit.isEmpty, owner == .commitsOnMain { #expect(try !p.f.git(["for-each-ref", "--contains", made.commit]).isEmpty, at) }
        }
        return true
    }
    private final class Made: @unchecked Sendable { var commit = "" }

    /// The owner is gone from `main` once it has moved: the branch they are on keeps its files as they are, and nothing says that the root's
    /// files did not follow (that text asks for a reset to `main`, which would move their branch). (Their switch, with `main` moved and its
    /// index not yet, takes what that commit had along as staged; git does that by itself.)
    @Test func aRootThatLeftMainIsLeftAlone() throws {
        for engine in [Engine.restore, .adopt] {
            let p = try Place(engine), step = Step(due: { _ in p.movedBack }) { try p.f.git(["switch", "-q", "feature"]) }
            var behind = ""
            if engine == .restore {
                let done = try #require(try p.restore(step.watch(p.f.ws)))
                #expect(!done.rootReset && done.rootRef == "refs/heads/feature" && done.behind == nil, "\(done)")
            } else {
                try p.run(engine, step.watch(p.f.ws), behind: { behind = "\($0)" })
            }
            #expect(try step.taken && p.movedBack && p.f.git(["status", "--porcelain"]) == "A  own.txt" && behind.isEmpty, "\(engine): \(behind)")
            #expect(FileManager.default.fileExists(atPath: p.f.root.appending(path: "f.txt").path))
        }
    }

    /// Gone before `main` moves, the engine moves nothing yet: the guard looks again, and the owner's adopt says why.
    @Test func aRootThatLeavesBeforeTheMoveStopsIt() throws {
        let r = try Place(.restore), leaves = Step(due: { $0 == 8 }) { try r.f.git(["switch", "-q", "feature"]) }
        #expect(try r.restore(leaves.watch(r.f.ws)) == nil && leaves.taken)
        #expect(try r.f.git(["rev-parse", "refs/heads/main"]) == r.tip && r.f.git(["for-each-ref", "refs/brahma/"]).isEmpty)
        #expect(try r.restore(r.f.ws)?.rootRef == "refs/heads/feature")

        // (Gone before the engine looked at the files, their branch's are none of `main`'s: that is refused as uncommitted changes.)
        let first = try Place(.adopt)
        var said = ""
        for k in 5...40 where !said.contains("switched") {
            let a = try Place(copy: first), goes = Step(due: { $0 == k }) { try a.f.git(["switch", "-q", "feature"]) }
            said = ""
            do { try a.run(.adopt, goes.watch(a.f.ws)) } catch { said = "\(error)" }
            #expect(try said.isEmpty || a.f.git(["rev-parse", "refs/heads/main"]) == a.tip, "\(k): \(said)")
        }
        #expect(said.contains("the main checkout was switched to refs/heads/feature meanwhile; nothing was changed, try again"), "\(said)")
    }

    /// What the owner reads then: that the checkout is on another branch, as for one that was there from the start. Merges are not held.
    @Test func theOwnerReadsWhereTheRootIs() throws {
        let m = try MergeFixture(), f = GitFixture(existing: m.root), recorded = try #require(try m.store.company(id: m.company.id)?.mainCommit)
        try f.git(["switch", "-q", "-c", "feature"])
        let feature = try Place.commit(f, "f.txt", "the feature's")
        try f.git(["switch", "-q", "main"]); try Place.commit(f, "own.txt", "on main by mistake")
        let main = m.root.appending(path: ".git/refs/heads/main")
        let step = Step(due: { _ in (try? String(contentsOf: main, encoding: .utf8))?.hasPrefix(recorded) == true }) { try f.git(["switch", "-q", "feature"]) }
        let company = try #require(try m.store.company(id: m.company.id)), git = step.watch(m.store.gitWorkspace(root: m.root, companyId: company.id))
        guard case .restored = try MainGuard.check(company: company, store: m.store, git: git, paths: m.world.paths, now: m.now) else { Issue.record("not restored"); return }
        #expect(try step.taken && f.git(["rev-parse", "refs/heads/feature"]) == feature && f.git(["status", "--porcelain"]) == "A  own.txt")
        let guardTests = MainGuardTests()
        #expect(try guardTests.openAlerts(m, reason: Store.mainHeadAlertReason(company.id)).first?.summary.contains("refs/heads/feature") == true)
        #expect(try guardTests.openAlerts(m, reason: Store.rootFilesAlertReason(company.id)).isEmpty && m.store.company(id: company.id)?.mergeHold == nil)
    }

    // MARK: What is half done there

    enum Half: String, CaseIterable, Sendable { case merge, squash, cherryPick, longCherryPick, revert }

    /// The reset ends what was half done, or the owner's next commit would be a merge without the other side's work. What a merge had put
    /// aside is in the stash list, and the list of a longer cherry-pick stays, as `reset --hard` leaves them.
    @Test(arguments: Half.allCases) func nothingHalfDoneIsLeft(_ half: Half) throws {
        let f = try GitFixture(files: ["a.txt": "one", "b.txt": "two"])
        try f.git(["switch", "-q", "-c", "side"])
        for text in ["side one", "side two"] { try Place.commit(f, "a.txt", text) }
        try f.git(["switch", "-q", "main"])
        let recorded = try Place.commit(f, "a.txt", "main's"), tip = try Place.commit(f, "own.txt", "foreign")
        func stops(_ arguments: String...) throws { try f.git(arguments, allowFailure: true) }
        switch half {
        case .merge: try f.write("b.txt", "put aside"); try stops("merge", "--autostash", "side")
        case .squash: try stops("merge", "--squash", "side")
        case .cherryPick: try stops("cherry-pick", "side")
        case .longCherryPick: try stops("cherry-pick", "side~1", "side")
        case .revert: try stops("revert", "--no-edit", "\(recorded)~1")
        }
        let names = ["MERGE_HEAD", "MERGE_MSG", "MERGE_MODE", "MERGE_AUTOSTASH", "AUTO_MERGE", "SQUASH_MSG", "CHERRY_PICK_HEAD", "REVERT_HEAD"]
        func there() -> [String] { names.filter { FileManager.default.fileExists(atPath: f.root.appending(path: ".git/\($0)").path) } }
        try #require(!there().isEmpty, "the fixture holds")
        let done = try #require(try f.ws.restoreMain(to: recorded, from: tip, stamp: Self.stamp, recordStillStands: { true }))
        #expect(try done.rootReset && there().isEmpty && f.git(["status", "--porcelain"]).isEmpty, "\(there()) \(done)")
        #expect(try f.git(["rev-parse", "HEAD"]) == recorded)
        #expect(FileManager.default.fileExists(atPath: f.root.appending(path: ".git/sequencer/todo").path) == (half == .longCherryPick))
        if half == .merge { #expect(try f.git(["show", "refs/stash:b.txt"]) == "put aside") }
    }
}
