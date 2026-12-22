import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaSafety

/// The scripts of a check are pinned from git objects (`GitWorkspace.blobs`). A git that fails, or is stopped at its bound, says
/// nothing about them: no claim, submit or merge goes on as if there were none.
///
/// git is a stand-in here that passes every command on to the real one, except the listing `blobs` asks for.
@Suite(.scratch, .processTier) struct CheckPinTests {
    enum Fault: String, CaseIterable, Sendable { case fail, hang }

    static let script = "scripts/check.sh"
    static let strict = "test ! -e src/bad.txt\n", weak = "exit 0\n"
    /// Enough for every other command on a busy Mac; only the stand-in's hang lasts as long.
    static let bound: TimeInterval = 5

    /// The stand-in's directory, a `PATH` entry.
    static func standIn(_ fault: Fault) throws -> String {
        let act = fault == .hang ? "exec /bin/sleep 600" : "echo 'fatal: stand-in' >&2; exit 128"
        return try standIn(cases: "*\" ls-tree -z --full-tree \"*) \(act);;")
    }

    /// One that passes every command on to the real git, except what `cases` (of a shell `case` over the arguments) catches.
    static func standIn(cases: String) throws -> String {
        let real = try ToolPaths.engine().get().git
        return try FakeTools.bin(["git": """
            case " $* " in \(cases) esac
            exec '\(real)' "$@"
            """]).path
    }

    static var path: String { ProcessInfo.processInfo.environment["PATH"] ?? "" }

    /// `body` with the stand-in as the engine's git, on this thread only.
    func with<T>(_ fault: Fault, _ m: MergeFixture, _ body: () throws -> T) throws -> T {
        try with(git: Self.standIn(fault), m, body)
    }

    func with<T>(git dir: String, _ m: MergeFixture, _ body: () throws -> T) throws -> T {
        m.store.gitTimeout.seconds = Self.bound
        defer { m.store.gitTimeout.seconds = GitCommand.timeout }
        return try ToolPaths.withIsolatedSlot {
            let tools = try ToolPaths.install(forbiddenRoots: [], path: "\(dir):\(Self.path)").get()
            try #require(tools.git.hasSuffix("/\(URL(fileURLWithPath: dir).lastPathComponent)/git"), "the stand-in was not taken: \(tools.git)")
            return try body()
        }
    }

    /// What the call was refused with; nil when it was not.
    func refusal(_ body: () throws -> Void) -> String? {
        do { try body(); return nil } catch let e as ToolError { return e.message } catch { return "\(error)" }
    }

    static func commitMain(_ m: MergeFixture, _ files: [String: String]) throws {
        for (path, text) in files { try m.write(path, text, in: m.root) }
        try GitFixture.plainGit(["add", "-A"], in: m.root)
        try GitFixture.plainGit(["commit", "-m", "base"], in: m.root)
        try m.store.recordMainCommit(companyId: m.company.id, commit: try GitFixture.plainGit(["rev-parse", "refs/heads/main"], in: m.root))
    }

    func item(_ m: MergeFixture) throws -> WorkItem {
        try Self.commitMain(m, [Self.script: Self.strict])
        return try m.store.createWorkItem(companyId: m.company.id, by: .owner, draft: WorkItemDraft(
            type: .task, title: "Do it", checkSpec: CheckSpec(command: "sh \(Self.script)"), tier: .m, reviewerId: m.rev.id, status: .ready), now: m.now)
    }

    func claim(_ m: MergeFixture, _ i: WorkItem) throws {
        _ = try m.tools(m.eng).call(name: "claim_lease", arguments: ["key": .string(i.key)]).text
    }

    func alerts(_ m: MergeFixture, open: Bool) throws -> Int {
        let reason = Store.engineAlertKey(Store.worktreeSetupAlertReason(m.company.id))
        return try m.store.writer.read { db in
            let all = try Ask.filter(Column("kind") == AskKind.engineAlert && Column("subjectId") == reason).fetchAll(db)
            return open ? all.filter { $0.status == .pendingOwner }.count : all.count
        }
    }

    func expectNamed(_ fault: Fault, _ refusal: String?) {
        let says = fault == .hang ? "git ls-tree did not finish in time" : "fatal: stand-in"
        #expect(refusal?.contains(says) == true, "\(refusal ?? "not refused")")
    }

    /// The claim is undone and leaves no baseline, which would be kept for good; the next one takes the real one.
    @Test(.ownThread, arguments: Fault.allCases) func aClaimWithoutTheScriptsIsUndone(_ fault: Fault) throws {
        let m = try MergeFixture()
        let i = try item(m)
        expectNamed(fault, try with(fault, m) { refusal { try claim(m, i) } })
        #expect(try m.store.checkSnapshot(itemId: i.id, revision: 0) == nil, "an empty baseline was saved")
        #expect(!FileManager.default.fileExists(atPath: CheckPaths(workspace: m.root).snapshotDir(key: i.key, revision: 0).path))
        #expect(try m.store.lease(itemId: i.id) == nil)
        let after = try m.fresh(i)
        #expect(after.status == .ready && after.ownerId == nil)
        // One git that was slow is no news for the owner; one that failed is, until the next checkout succeeds.
        #expect(try alerts(m, open: false) == (fault == .hang ? 0 : 1))

        try claim(m, i)
        #expect(try m.store.checkSnapshot(itemId: i.id, revision: 0)?.manifest == [Self.script: StableHash.fnv1a64(Self.strict)])
        #expect(try alerts(m, open: true) == 0)
    }

    /// Nor is a baseline saved when git names no commit to take the scripts from: neither where the branch began nor `main`.
    @Test func aClaimWithoutACommitToPinFromIsUndone() throws {
        let m = try MergeFixture()
        let i = try item(m)
        // `main` is found while the repository and the worktree are prepared, and no longer once the branch's start was asked for.
        let asked = try tempDir().appending(path: "asked").path
        let dir = try Self.standIn(cases: """
            *" merge-base refs/heads/main refs/heads/item/"*) : > '\(asked)'; exit 128;;
            *" rev-parse --verify --quiet refs/heads/main^{commit} "*) [ ! -e '\(asked)' ] || exit 128;;
            """)
        let refused = try with(git: dir, m) { refusal { try claim(m, i) } }
        #expect(refused?.contains("git named no commit") == true, "\(refused ?? "not refused")")
        #expect(FileManager.default.fileExists(atPath: asked))
        #expect(try m.store.checkSnapshot(itemId: i.id, revision: 0) == nil, "an empty baseline was saved")
        #expect(try m.store.lease(itemId: i.id) == nil && m.fresh(i).status == .ready)

        try claim(m, i)
        #expect(try m.store.checkSnapshot(itemId: i.id, revision: 0)?.manifest == [Self.script: StableHash.fnv1a64(Self.strict)])
    }

    /// The submit is refused and records nothing: no flag (the script is not gone), no run. The next one finds the change.
    @Test(.ownThread, arguments: Fault.allCases) func aSubmitWithoutTheScriptsRecordsNothing(_ fault: Fault) throws {
        let m = try MergeFixture()
        let i = try item(m)
        try claim(m, i)
        try m.write(Self.script, Self.weak, in: m.ws.worktreePath(key: i.key))
        func submit() throws {
            _ = try m.tools(m.eng).call(name: "submit_for_review", arguments: ["key": .string(i.key), "summary": .string("did the work")]).text
        }
        let events = try m.kinds(i)
        expectNamed(fault, try with(fault, m) { refusal { try submit() } })
        let after = try m.fresh(i)
        #expect(after.status == .inProgress && after.reviewFlags == [])
        #expect(try m.store.latestVerification(itemId: i.id) == nil)
        #expect(try m.kinds(i) == events)
        #expect(try m.store.lease(itemId: i.id)?.agentId == m.eng.id)

        try submit()
        #expect(try m.fresh(i).reviewFlags == ["check script modified: \(Self.script)"])
        #expect(try m.store.latestVerification(itemId: i.id) != nil)
    }

    /// A candidate that weakened the main check's own script, and fails the real one, never lands while git cannot say what the
    /// real one is: it goes back as often as that happens, uncounted, and is judged by the real script afterwards.
    ///
    /// In a process of its own: the queue's git runs on other threads, which see the process's tools.
    @Test(arguments: Fault.allCases) func noCandidateLandsOnItsOwnMainCheck(_ fault: Fault) async throws {
        await #expect(processExitsWith: .success) { [fault = fault.rawValue as String] in
            let scope = ScratchScope()
            try await ScratchScope.$current.withValue(scope) {
                try await CheckPinTests.weakenedMainCheck(try #require(Fault(rawValue: fault)))
            }
            await scope.runEndings()
            scope.finish()
        }
    }

    static func weakenedMainCheck(_ fault: Fault) async throws {
        let m = try MergeFixture(), tests = MergeQueueTests()
        try commitMain(m, [script: strict])
        try await m.store.writer.write { db in
            var c = try #require(try Company.fetchOne(db, key: m.company.id))
            c.mainCheck = CheckSpec(command: "sh \(script)")
            try c.update(db)
        }
        let i = try m.item()
        try tests.submit(m, i, files: [script: tests.text(weak), "src/bad.txt": tests.text("bad\n")])
        try await m.cycle()
        try m.approve(try m.fresh(i))
        // What the two scripts would say of the tree they lie in.
        m.world.checks.onRun { call in
            guard call.command == "sh \(script)" else { return nil }
            let text = try? String(contentsOf: call.workingDirectory.appending(path: script), encoding: .utf8)
            let bad = FileManager.default.fileExists(atPath: call.workingDirectory.appending(path: "src/bad.txt").path)
            return text == weak || text == strict && !bad ? FakeCheckRunner.pass : FakeCheckRunner.fail("bad.txt is there")
        }
        let before = try tests.main(m), queue = tests.queue(m)

        let dir = try standIn(fault)
        m.store.gitTimeout.seconds = bound
        _ = try ToolPaths.install(forbiddenRoots: [], path: "\(dir):\(path)").get()
        let mark = m.world.checks.calls.count
        for n in 1...MergeQueue.maxAttempts {
            let outcome = try #require(try await tests.batch(queue, m))
            let r = try tests.request(m, i)
            #expect(outcome.merged == [] && outcome.failed == [] && outcome.bounced == [] && outcome.requeued == [r.id], "batch \(n): \(outcome)")
            #expect(r.status == .queued, "batch \(n)")
        }
        #expect(try tests.main(m) == before, "the weakened check let its own candidate land")
        #expect(m.world.checks.calls.count == mark, "a check ran without its pins")

        m.store.gitTimeout.seconds = GitCommand.timeout
        _ = try ToolPaths.install(forbiddenRoots: [], path: path).get()
        let outcome = try #require(try await tests.batch(queue, m))
        let r = try tests.request(m, i)
        #expect(outcome.bounced == [r.id] && r.failure == .mainCheckFailed, "\(outcome)")
        #expect(try tests.main(m) == before)
    }
}
