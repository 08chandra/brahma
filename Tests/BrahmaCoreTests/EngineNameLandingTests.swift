import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// No tree that tracks `.brahma` (or `.brahma-tmp`, or a spelling the disk folds to one of them) becomes `main`: the root's
/// checkout follows `main`, and `.brahma/hooks` there is the repository's `core.hooksPath`, so a landed
/// `.brahma/hooks/post-checkout` would run as the owner, in the owner's git and in every agent's turn.
@Suite(.scratch, .serialized) struct EngineNameLandingTests {
    /// The ways a commit of an item's own can track an engine name.
    enum Way: String, CaseIterable, Sendable {
        case forced, upper, temporary, link, plumbing

        /// Commits in `dir` with plain git, as the item's agent would; returns the commit.
        @discardableResult
        func commit(in dir: URL) throws -> String {
            func git(_ args: [String]) throws -> String { try GitFixture.plainGit(args, in: dir) }
            func hook(_ path: String) throws {
                let url = dir.appending(path: path)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try "#!/bin/sh\necho planted\n".write(to: url, atomically: true, encoding: .utf8)
                _ = try git(["add", "-f", "--", path])
            }
            switch self {
            case .forced: try hook(".brahma/hooks/post-checkout")
            case .upper: try hook(".Brahma/hooks/post-checkout")
            case .temporary: try hook(".brahma-tmp/planted")
            case .link:
                try FileManager.default.createSymbolicLink(atPath: dir.appending(path: ".brahma").path, withDestinationPath: "src")
                _ = try git(["add", "-f", "--", ".brahma"])
            case .plumbing:
                try "#!/bin/sh\necho planted\n".write(to: dir.appending(path: "tool.txt"), atomically: true, encoding: .utf8)
                let blob = try git(["hash-object", "-w", "tool.txt"])
                _ = try git(["update-index", "--add", "--cacheinfo", "100755,\(blob),.brahma/hooks/post-checkout"])
            }
            _ = try git(["commit", "--quiet", "--no-verify", "-m", "work"])
            return try git(["rev-parse", "HEAD"])
        }

        /// What would stand in the root if it landed.
        var planted: String {
            switch self {
            case .forced, .upper, .plumbing: ".brahma/hooks/post-checkout"
            case .temporary: ".brahma-tmp/planted"
            case .link: ".brahma"
            }
        }
    }

    // MARK: Helpers

    func isPlanted(_ way: Way, _ m: MergeFixture) throws -> Bool {
        let path = m.root.appending(path: way.planted).path
        guard way == .link else { return FileManager.default.fileExists(atPath: path) }
        return try FileManager.default.attributesOfItem(atPath: path)[.type] as? FileAttributeType != .typeDirectory
    }
    func queue(_ m: MergeFixture) -> MergeQueue {
        MergeQueue(store: m.store, paths: m.world.paths, checks: m.world.checks, knownValues: { _ in [] }, clock: { m.now })
    }
    func company(_ m: MergeFixture) throws -> Company { try #require(try m.store.company(id: m.company.id)) }
    func main(_ m: MergeFixture) throws -> String { try #require(try m.ws.head(of: GitWorkspace.mainRef)) }
    func request(_ m: MergeFixture, _ i: WorkItem) throws -> MergeRequest { try #require(try m.store.latestMergeRequest(itemId: i.id)) }
    func alerts(_ m: MergeFixture) throws -> [String] {
        try m.store.asks(companyId: m.company.id).filter { $0.kind == .engineAlert }.map(\.summary)
    }
    /// A commit on `main`'s tip that tracks an engine name, linked from no ref.
    func planted(_ m: MergeFixture, path: String = ".brahma/hooks/post-checkout") throws -> String {
        try GitFixture(existing: m.root).plantCommit(parent: try main(m), path: path, text: "#!/bin/sh\necho planted\n", message: "planted")
    }
    /// An approved item's commit is replaced by one that tracks an engine name, as an older engine would have approved it
    /// (a submit refuses it now).
    func poison(_ m: MergeFixture, _ i: WorkItem, _ way: Way = .forced) throws {
        let commit = try way.commit(in: m.ws.worktreePath(key: i.key))
        try m.exec("UPDATE workItem SET verifiedCommit = ? WHERE id = ?", [commit, i.id])
        try m.exec("UPDATE mergeRequest SET headCommit = ? WHERE itemId = ?", [commit, i.id])
    }
    /// What an older engine left: `main` is, and is recorded at, a commit that tracks `.brahma/hooks/post-checkout`.
    func landedByAnOlderEngine(_ m: MergeFixture) throws -> String {
        let old = try main(m), commit = try planted(m), f = GitFixture(existing: m.root)
        try f.git(["update-ref", "refs/heads/main", commit])
        try f.git(["read-tree", "-m", "-u", old, commit])
        try m.store.recordMainCommit(companyId: m.company.id, commit: commit)
        return commit
    }

    // MARK: Submit

    @Test(arguments: Way.allCases) func anItemsOwnCommitNeverReachesTheRoot(_ way: Way) async throws {
        let m = try MergeFixture()
        let i = try m.item()
        _ = try m.tools(m.eng).call(name: "claim_lease", arguments: ["key": .string(i.key)]).text
        let before = try main(m)
        try way.commit(in: m.ws.worktreePath(key: i.key))
        do {
            _ = try m.tools(m.eng).call(name: "submit_for_review", arguments: ["key": .string(i.key), "summary": .string("did the work")]).text
            try await m.cycle()
            try m.approve(try m.fresh(i))
            try await m.cycle()
            Issue.record("submitted: \(try m.fresh(i).status), main moved: \(try main(m) != before)")
        } catch let refused as ToolError {
            #expect(refused.message.contains("Brahma's own folders, which are never part of main"), "\(refused.message)")
        }
        #expect(try main(m) == before)
        #expect(try !isPlanted(way, m), "\(way.planted) is in the root")
        #expect(try m.fresh(i).status == .inProgress)
    }

    // MARK: The queue

    /// Only the request that brings it goes back; the ones before and after it land, and the company has no fault.
    @Test(arguments: Way.allCases) func theQueueSendsBackThatRequestAlone(_ way: Way) async throws {
        let m = try MergeFixture()
        let items = try await MergeBatchTests().threeApproved(m, [["src/a.txt": "a"], ["src/b.txt": "b"], ["src/c.txt": "c"]])
        let a = items[0], b = items[1], c = items[2]
        try poison(m, b, way)
        let claimed = try company(m)
        let out = try #require(await queue(m).runNextBatch(company: claimed))
        #expect(try out.merged == [request(m, a).id, request(m, c).id] && out.bounced == [request(m, b).id], "\(out)")
        let detail = try request(m, b).detail ?? ""
        #expect(detail.contains("Brahma's own folder"), "\(detail)")
        #expect(try m.fresh(b).status == .inProgress)
        #expect(try !isPlanted(way, m))
        for file in ["src/a.txt", "src/c.txt"] { #expect(FileManager.default.fileExists(atPath: m.root.appending(path: file).path)) }
        #expect(try alerts(m).isEmpty)
    }

    /// A batch an older engine had checked, stopped before its landing: recovery puts it back, and the queue sends it back.
    @Test func recoveryDoesNotLandIt() async throws {
        let m = try MergeFixture()
        let i = try await m.approved()
        let before = try main(m)
        m.store.journalProbe.set { $0 == MergeStep.landing.rawValue }
        let claimed = try company(m)
        _ = await queue(m).runNextBatch(company: claimed)
        m.store.journalProbe.set(nil)
        let open = try #require(try m.store.openMergeBatches(companyId: m.company.id).first)
        let commit = try planted(m)
        try m.exec("UPDATE mergeBatch SET landCommit = ? WHERE id = ?", [commit, open.id])
        try m.exec("UPDATE company SET pendingMainCommit = ? WHERE id = ?", [commit, m.company.id])
        try poison(m, i)
        let restarted = try company(m)
        #expect(await queue(m).recover(company: restarted) == 1)
        #expect(try main(m) == before && company(m).pendingMainCommit == nil)
        #expect(try request(m, i).status == .queued && m.store.openMergeBatches(companyId: m.company.id).isEmpty)
        let next = try #require(await queue(m).runNextBatch(company: restarted))
        #expect(next.merged.isEmpty && next.bounced.count == 1)
        #expect(try !isPlanted(.forced, m))
    }

    // MARK: The root

    /// The backstop: whatever asks for it, the root does not follow such a commit, and nothing has moved.
    @Test func theRootNeverFollowsSuchACommit() throws {
        let m = try MergeFixture()
        let before = try main(m), commit = try planted(m)
        func refusal(_ body: () throws -> Void) -> String {
            do { try body(); return "not refused" } catch { return "\(error)" }
        }
        let landing = refusal { _ = try m.ws.fastForwardMain(to: commit) }
        let adopt = refusal { try m.store.adoptMain(companyId: m.company.id, commit: commit, now: m.now, owner: .test) }
        let ref = GitWorkspace.quarantinePrefix + "20261220-120000"
        try GitFixture(existing: m.root).git(["update-ref", ref, commit])
        let accept = refusal {
            _ = try m.ws.mergeQuarantine(ref: ref, commit: commit, expectedMain: before, recordPending: { _ in }, recordMerged: { _ in })
        }
        for text in [landing, adopt, accept] { #expect(text.contains("own folder and never part of main"), "\(text)") }
        #expect(adopt.contains("could not adopt main of Acme"), "\(adopt)")
        #expect(try main(m) == before && company(m).mainCommit == before)
        #expect(try !isPlanted(.forced, m))
        // The owner's adopt of `main` as it stands moves nothing, and is refused all the same.
        try GitFixture(existing: m.root).git(["update-ref", "refs/heads/main", commit])
        let live = refusal { try m.store.adoptMain(companyId: m.company.id, now: m.now, owner: .test) }
        #expect(live.contains("own folder and never part of main"), "\(live)")
        #expect(try company(m).mainCommit == before)
    }

    /// A link under an ordinary name may point into `.brahma` (the import refuses one, the queue does not): git replaces the link
    /// when files of its name, or of a spelling the disk folds to it, land next, and never writes through it.
    @Test(arguments: ["src", "SRC"]) func theRootNeverWritesThroughALandedLink(_ link: String) throws {
        let m = try MergeFixture()
        let f = GitFixture(existing: m.root), hooks = m.root.appending(path: ".brahma/hooks")
        try f.write(".brahma/hooks/pre-commit", "the engine's")
        func commit(on parent: String, _ entries: [(mode: String, path: String, text: String)]) throws -> String {
            let dir = try tempDir(), env = ["GIT_INDEX_FILE": dir.appending(path: "index").path]
            for entry in entries {
                let blob = try f.git(["hash-object", "-w", "--stdin"], input: try f.write("blob", entry.text, in: dir))
                try f.git(["update-index", "--add", "--cacheinfo", "\(entry.mode),\(blob),\(entry.path)"], env: env)
            }
            return try f.git(["commit-tree", try f.git(["write-tree"], env: env), "-p", parent, "-m", "x"])
        }
        let first = try commit(on: try main(m), [("120000", link, ".brahma/hooks")])
        #expect(try m.ws.fastForwardMain(to: first) == .ok)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: m.root.appending(path: link).path) == ".brahma/hooks")
        let second = try commit(on: first, [("100644", "src/post-checkout", "planted"), ("100644", "src/pre-commit", "planted")])
        #expect(try m.ws.fastForwardMain(to: second) == .ok)
        #expect(try String(contentsOf: m.root.appending(path: "src/post-checkout"), encoding: .utf8) == "planted")
        #expect(try FileManager.default.contentsOfDirectory(atPath: hooks.path) == ["pre-commit"])
        #expect(try String(contentsOf: hooks.appending(path: "pre-commit"), encoding: .utf8) == "the engine's")
    }

    /// `main` goes on in one place only (`moveMainRef`). The exceptions: `restoreMain` puts it back to the recorded head, never on
    /// to a new one (the record passed `moveMainRef`, or is an older engine's, which the queue and the owner's adopt mend; a
    /// refusal there would leave an unreviewed `main` standing), and the import makes it from a tree that was checked whole.
    @Test func mainMovesInOnePlace() throws {
        var moves: [String] = []
        for file in try SourceCorpus.files(under: "Sources", root: EngineGitGuardTests.packageRoot) {
            for line in file.code.string.split(separator: "\n") where line.contains("\"update-ref\"") && line.contains("mainRef") {
                moves.append("\(file.path.split(separator: "/").last ?? ""): \(line.trimmingCharacters(in: .whitespaces))")
            }
        }
        #expect(moves.sorted() == [
            #"GitWorkspace+Queue.swift: let moved = try main.run(["update-ref", "--no-deref", Self.mainRef, recorded, foreignTip], allowFailure: true)"#,
            #"GitWorkspace.swift: return try main.run(["update-ref", "--no-deref", Self.mainRef, commit, current], allowFailure: true)"#,
            #"GitWorkspace.swift: try git.run(["update-ref", Self.mainRef, root])"#,
            #"GitWorkspace.swift: try git.run(["update-ref", Self.mainRef, upstream])"#,
        ], "a new way for main to move goes through moveMainRef: \(moves)")
    }

    /// A listing that is cut is never "none".
    @Test func aListingThatIsCutThrows() throws {
        let m = try MergeFixture()
        var ws = m.ws
        let commit = try planted(m)
        #expect(try ws.engineNames(trackedBy: commit) == [".brahma"])
        ws.planBarrierOutputLimit = 4
        #expect(throws: GitError.self) { _ = try ws.engineNames(trackedBy: commit) }
    }

    // MARK: A company whose main has one already

    /// The owner's other way out: adopting a commit without it. The root is judged like any other, with a file of the owner's kept,
    /// and the queue goes on. The planted file stays in the folder: a reset takes nothing out of the engine's own folders.
    @Test func theOwnerCanAdoptACommitWithoutIt() async throws {
        let m = try MergeFixture()
        let i = try await m.approved(file: "src/a.txt")
        let clean = try main(m), f = GitFixture(existing: m.root)
        _ = try landedByAnOlderEngine(m)
        try f.write("notes.txt", "the owner's")
        #expect(throws: WorkError.self) { try m.store.adoptMain(companyId: m.company.id, commit: clean, now: m.now, owner: .test) }
        try f.write(".git/info/exclude", String(contentsOf: m.root.appending(path: ".git/info/exclude"), encoding: .utf8) + "\nnotes.txt\n")
        #expect(try m.store.adoptMain(companyId: m.company.id, commit: clean, now: m.now, owner: .test) == clean)
        #expect(try String(contentsOf: m.root.appending(path: "notes.txt"), encoding: .utf8) == "the owner's")
        #expect(try isPlanted(.forced, m))
        let claimed = try company(m)
        let out = try #require(await queue(m).runNextBatch(company: claimed))
        #expect(try out.merged == [request(m, i).id], "\(out)")
    }

    /// Every change that keeps it is sent back with the way out, the owner is told once, and the change that takes it out lands.
    @Test func aMainThatHasOneIsMendedByAChangeThatTakesItOut() async throws {
        let m = try MergeFixture()
        let items = try await MergeBatchTests().threeApproved(m, [["src/a.txt": "a"], ["src/b.txt": "b"]])
        let old = try landedByAnOlderEngine(m)
        #expect(try isPlanted(.forced, m), "the fixture holds")
        let claimed = try company(m)
        let out = try #require(await queue(m).runNextBatch(company: claimed))
        #expect(try out.bounced == items.map { try request(m, $0).id } && out.merged.isEmpty, "\(out)")
        let told = try alerts(m)
        #expect(told.count == 1 && told.first?.contains("Acme: main has .brahma among its files") == true, "\(told)")

        let c = try m.item("C")
        _ = try m.tools(m.eng3).call(name: "claim_lease", arguments: ["key": .string(c.key)]).text
        let wt = m.ws.worktreePath(key: c.key)
        try m.write("src/c.txt", "work", in: wt)
        func submit() throws {
            _ = try m.tools(m.eng3).call(name: "submit_for_review", arguments: ["key": .string(c.key), "summary": .string("did it")]).text
        }
        #expect(throws: ToolError.self) { try submit() }
        // As the refusal says.
        try GitFixture.plainGit(["rm", "-r", "--cached", "--", ".brahma"], in: wt)
        try GitFixture.plainGit(["commit", "--quiet", "--no-verify", "-m", "take it out"], in: wt)
        try submit()
        try await m.cycle()
        try m.approve(try m.fresh(c))
        try await m.cycle()
        #expect(try m.fresh(c).status == .done)
        let now = try main(m), left = try m.ws.engineNames(trackedBy: now)
        #expect(now != old && left.isEmpty)
        #expect(try !isPlanted(.forced, m), "the planted hook is gone from the root")
        #expect(try m.store.asks(companyId: m.company.id).filter { $0.title == Store.quarantineTitle }.isEmpty, "the root was never taken for changed")
    }
}
