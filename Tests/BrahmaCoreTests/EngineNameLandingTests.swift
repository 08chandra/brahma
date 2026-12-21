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
    func events(_ m: MergeFixture) throws -> [String] {
        try m.store.writer.read { db in try ActivityEvent.fetchAll(db) }.map(\.text)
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
    /// What an older engine left: `main` is, and is recorded at, a commit that tracks `path`.
    @discardableResult
    func landedByAnOlderEngine(_ m: MergeFixture, path: String = ".brahma/hooks/post-checkout") throws -> String {
        let old = try main(m), commit = try planted(m, path: path), f = GitFixture(existing: m.root)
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
        var pending: [String] = []
        let accept = refusal {
            _ = try m.ws.mergeQuarantine(ref: ref, commit: commit, expectedMain: before, recordPending: { pending.append($0) }, recordMerged: { _ in })
        }
        try GitFixture(existing: m.root).git(["update-ref", m.ws.branchRef(key: "LAND-1"), commit])
        let verified = refusal { _ = try m.ws.landVerified(key: "LAND-1", verified: commit, expectedMain: before, recordPending: { pending.append($0) }) }
        #expect(pending.isEmpty, "a refused commit was recorded as the next main")
        for text in [landing, adopt, accept, verified] { #expect(text.contains("own folder and never part of main"), "\(text)") }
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
            #"GitWorkspace+Queue.swift: try main.run(["update-ref", "--no-deref", Self.mainRef, recorded, foreignTip], allowFailure: true)"#,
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

    /// The owner's other way out: adopting a commit without it. One that differs in more than that has the root judged like any other, with
    /// a file of the owner's kept, the planted file leaves the engine's folder, and the queue goes on.
    @Test func theOwnerCanAdoptACommitWithoutIt() async throws {
        let m = try MergeFixture()
        let i = try await m.approved(file: "src/a.txt")
        let f = GitFixture(existing: m.root), clean = try f.plantCommit(parent: main(m), path: "other.txt", text: "other", message: "other")
        _ = try landedByAnOlderEngine(m)
        try f.write("notes.txt", "the owner's")
        #expect(throws: WorkError.self) { try m.store.adoptMain(companyId: m.company.id, commit: clean, now: m.now, owner: .test) }
        try f.write(".git/info/exclude", String(contentsOf: m.root.appending(path: ".git/info/exclude"), encoding: .utf8) + "\nnotes.txt\n")
        #expect(try m.store.adoptMain(companyId: m.company.id, commit: clean, now: m.now, owner: .test) == clean)
        #expect(try String(contentsOf: m.root.appending(path: "notes.txt"), encoding: .utf8) == "the owner's")
        #expect(try !isPlanted(.forced, m))
        let claimed = try company(m)
        let out = try #require(await queue(m).runNextBatch(company: claimed))
        #expect(try out.merged == [request(m, i).id], "\(out)")
    }

    enum Stand: String, CaseIterable, Sendable { case branch, detached, main }

    /// The owner's own mend in the main checkout, with git: there the file stays on disk, and no commit names it after the adopt. `main`: the owner commits on `main` after all, and adopts it as it stands.
    @Test(arguments: Stand.allCases, [false, true]) func theOwnersMendInTheRootTakesTheFileOut(_ stand: Stand, changed: Bool) throws {
        let m = try MergeFixture(), hook = m.root.appending(path: ".brahma/hooks/post-checkout")
        try landedByAnOlderEngine(m)
        if changed { try "echo changed\n".write(to: hook, atomically: true, encoding: .utf8) }
        func git(_ arguments: String...) throws -> String {
            try GitFixture.plainGit(["-c", "core.hooksPath=/dev/null"] + arguments, in: m.root)
        }
        switch stand {
        case .branch: _ = try git("switch", "--quiet", "-c", "mend")
        case .detached: _ = try git("switch", "--quiet", "--detach")
        case .main: break
        }
        _ = try git("rm", "-r", "--quiet", "--cached", "--", ".brahma")
        _ = try git("commit", "--quiet", "-m", "take it out")
        let mend = try git("rev-parse", "HEAD")
        #expect(FileManager.default.fileExists(atPath: hook.path), "the fixture holds: git leaves the file")
        let adopted = try m.store.adoptMain(companyId: m.company.id, commit: stand == .main ? nil : mend, now: m.now, owner: .test)
        #expect(try adopted == mend && main(m) == mend && company(m).mainCommit == mend)
        #expect(FileManager.default.fileExists(atPath: hook.path) == changed)
        let told = try alerts(m).filter { $0.contains("Brahma did not remove them: \"\(hook.path)\". ") }
        #expect(told.count == (changed ? 1 : 0), "\(told)")
        _ = try git("switch", "--quiet", "main")
        #expect(FileManager.default.fileExists(atPath: hook.path) == changed)
        #expect(try !m.ws.isDirty(in: m.root))
    }

    /// The owner mends on `main` by hand and adopts another commit: the recorded head is the last that names the file.
    @Test(arguments: [false, true]) func anotherCommitAdoptedAfterAMendOnMain(changed: Bool) throws {
        let m = try MergeFixture(), f = GitFixture(existing: m.root), hook = m.root.appending(path: ".brahma/hooks/post-checkout")
        try landedByAnOlderEngine(m)
        if changed { try "echo changed\n".write(to: hook, atomically: true, encoding: .utf8) }
        try f.git(["rm", "-r", "--quiet", "--cached", "--", ".brahma"])
        try f.git(["commit", "--quiet", "-m", "mend on main"])
        try f.git(["switch", "--quiet", "-c", "more"])
        try f.git(["commit", "--quiet", "--allow-empty", "-m", "more"])
        try m.store.adoptMain(companyId: m.company.id, commit: "more", now: m.now, owner: .test)
        #expect(FileManager.default.fileExists(atPath: hook.path) == changed)
        #expect(try alerts(m).filter { $0.contains("Brahma did not remove them: \"\(hook.path)\". ") }.count == (changed ? 1 : 0))
    }

    /// An adopt that is refused for the owner's edit has removed nothing and moved no record; the next one still finds the file.
    /// `mended`: `main` itself was mended by hand first.
    @Test(arguments: [false, true]) func aRefusedAdoptLosesNothing(mended: Bool) throws {
        let m = try MergeFixture(), f = GitFixture(existing: m.root)
        let clean = try f.plantCommit(parent: main(m), path: "other.txt", text: "other", message: "other"), old = try landedByAnOlderEngine(m)
        if mended {
            try f.git(["rm", "-r", "--quiet", "--cached", "--", ".brahma"])
            try f.git(["commit", "--quiet", "-m", "mend on main"])
        }
        let edit = try f.write("notes.txt", "the owner's")
        #expect(throws: WorkError.self) { try m.store.adoptMain(companyId: m.company.id, commit: clean, now: m.now, owner: .test) }
        #expect(try company(m).mainCommit == old && isPlanted(.forced, m))
        try FileManager.default.removeItem(at: edit)
        try m.store.adoptMain(companyId: m.company.id, commit: clean, now: m.now, owner: .test)
        #expect(try company(m).mainCommit == clean && !isPlanted(.forced, m))
    }

    /// The command of an alert, run as the owner would: its words after `brahma merge take-out` are the company's slug and perhaps a commit.
    @discardableResult
    func runCommand(of alert: String, _ m: MergeFixture) throws -> MainTakeOut {
        let after = try #require(alert.components(separatedBy: "brahma merge take-out ").dropFirst().first, "\(alert)")
        let words = after.split(separator: " ").prefix(2).map(String.init), slug = m.company.slug
        try #require(words[0] == slug || words[0] == slug + ":", "\(alert)")
        return try m.store.takeOutOfMain(companyId: m.company.id, ref: words[0] == slug ? words[1] : nil, now: m.now, owner: .test)
    }

    /// The alert about `main` at `old`.
    func alert(_ m: MergeFixture, _ old: String) throws -> String {
        m.store.alertMainTracksEngineNames(try m.ws.engineNames(trackedBy: old), commit: old, company: m.company, now: m.now)
        return try #require(try alerts(m).first { $0.contains("main at \(old.prefix(7)) has ") })
    }

    /// The alert's command, whatever the folder is called there: the planted file is gone after it, and the engine's own hook in its place stays.
    @Test(arguments: [".brahma/hooks/pre-commit", ".BRAHMA/hooks/post-checkout", ".bra\u{200C}hma/hooks/post-checkout"])
    func theAlertsCommandTakesItOut(_ path: String) throws {
        let m = try MergeFixture(), old = try landedByAnOlderEngine(m, path: path), file = m.root.appending(path: path)
        #expect(try runCommand(of: alert(m, old), m) == .adopted(head: main(m)))
        #expect(try main(m) != old && m.ws.engineNames(trackedBy: main(m)).isEmpty && !m.ws.isDirty(in: m.root))
        if path.hasSuffix("pre-commit") {
            #expect(try String(contentsOf: file, encoding: .utf8) == CompanyHooks.preCommit)
        } else {
            #expect(!FileManager.default.fileExists(atPath: file.path))
        }
    }

    enum Root: CaseIterable, Sendable { case main, featureTracksIt, featureWithout, detachedWithout }

    /// Wherever the root stands, the command takes the folder out of `main` and nothing else: work that landed later stays in it, the owner's
    /// feature stays out of it. Run again after more work landed, it changes nothing.
    @Test(arguments: Root.allCases) func theAlertsCommandKeepsLandedWork(_ root: Root) throws {
        let m = try MergeFixture(), f = GitFixture(existing: m.root)
        let base = try main(m), bad = try landedByAnOlderEngine(m)
        try f.write("landed.txt", "landed later")
        try f.git(["add", "landed.txt"]); try f.git(["commit", "--quiet", "-m", "landed later"])
        let old = try main(m)
        try m.store.recordMainCommit(companyId: m.company.id, commit: old)
        if root != .main {
            try f.git(["switch", "--quiet", "-c", "feature", root == .featureTracksIt ? bad : base])
            try f.write("mine.txt", "the owner's")
            try f.git(["add", "mine.txt"]); try f.git(["commit", "--quiet", "-m", "the owner's feature"])
            if root == .detachedWithout { try f.git(["switch", "--quiet", "--detach"]) }
        }
        let alert = try alert(m, old), head = try f.git(["rev-parse", "HEAD"])
        try runCommand(of: alert, m)
        let now = try main(m), left = try m.ws.engineNames(trackedBy: now)
        #expect(try f.git(["ls-tree", "--name-only", now]) == f.git(["ls-tree", "--name-only", old]).replacingOccurrences(of: ".brahma\n", with: ""))
        #expect(try left.isEmpty && m.ws.isAncestor(old, of: now) && company(m).mainCommit == now)
        #expect(try root == .main || (f.git(["rev-parse", "HEAD"]) == head && f.git(["ls-tree", "--name-only", "feature", "mine.txt"]) == "mine.txt"))
        #expect(!FileManager.default.fileExists(atPath: m.root.appending(path: ".brahma/hooks/post-checkout").path))
        let more = try f.git(["commit-tree", "\(now)^{tree}", "-p", now, "-m", "more"])
        try m.store.adoptMain(companyId: m.company.id, commit: more, now: m.now, owner: .test)
        #expect(try runCommand(of: alert, m) == .nothing(head: more) && main(m) == more)
        #expect(try m.store.takeOutOfMain(companyId: m.company.id, ref: old, now: m.now, owner: .test) == .nothing(head: more) && main(m) == more)
    }

    /// The guard's restore took the names out of the index before the owner runs the command.
    @Test func theAlertsCommandWorksAfterARestore() throws {
        let m = try MergeFixture(), f = GitFixture(existing: m.root)
        let old = try landedByAnOlderEngine(m)
        try f.git(["commit", "--quiet", "--allow-empty", "-m", "foreign"])
        guard case .restored = try MainGuardTests().check(m) else { Issue.record("not restored"); return }
        #expect(try f.git(["ls-files", "--", ".brahma"]).isEmpty && isPlanted(.forced, m), "the fixture holds")
        try runCommand(of: alert(m, old), m)
        #expect(try m.ws.engineNames(trackedBy: main(m)).isEmpty && !isPlanted(.forced, m))
    }

    /// A recorded head that is no longer in the repository does not stop the owner's adopt.
    @Test(arguments: [false, true]) func aRecordedHeadThatIsGoneStopsNoAdopt(another: Bool) throws {
        let m = try MergeFixture(), head = try main(m)
        let next = try GitFixture(existing: m.root).git(["commit-tree", "\(head)^{tree}", "-p", head, "-m", "next"])
        try m.store.recordMainCommit(companyId: m.company.id, commit: String(repeating: "1", count: 40))
        let adopted = try m.store.adoptMain(companyId: m.company.id, commit: another ? next : nil, now: m.now, owner: .test)
        #expect(try adopted == (another ? next : head) && main(m) == adopted && company(m).mainCommit == adopted)
    }

    enum Mend: CaseIterable, Sendable { case onMain, onABranch, onABranchWithMainCheckedOut }

    /// The owner force-added the engine's own files on `main` and mends that. `main` was never the engine's there: they stay,
    /// the owner reads which, and no later reset takes them.
    @Test(arguments: Mend.allCases) func filesForceAddedByHandStay(_ mend: Mend) throws {
        let m = try MergeFixture(), f = GitFixture(existing: m.root)
        let notes = (10..<35).map { ".brahma/notes/n\($0).md" }
        for note in notes { try f.write(note, "a note") }
        try f.git(["add", "-f", "--", ".brahma/notes"])
        try f.git(["commit", "--quiet", "-m", "everything"])
        #expect(throws: WorkError.self) { try m.store.adoptMain(companyId: m.company.id, now: m.now, owner: .test) }
        if mend != .onMain { try f.git(["switch", "--quiet", "-c", "fix"]) }
        try f.git(["rm", "-r", "--quiet", "--cached", "--", ".brahma"])
        try f.git(["commit", "--quiet", "-m", "mend"])
        // git itself takes a file of `main`'s back in when it is switched to; the adopt then has it in the index.
        if mend == .onABranchWithMainCheckedOut { try f.git(["switch", "--quiet", "main"]) }
        try m.store.adoptMain(companyId: m.company.id, commit: mend == .onMain ? nil : "fix", now: m.now, owner: .test)
        func left() -> Int { notes.filter { FileManager.default.fileExists(atPath: m.root.appending(path: $0).path) }.count }
        #expect(left() == 25)
        try f.git(["switch", "--quiet", "main"])
        try f.git(["reset", "--hard", "--quiet"])
        #expect(left() == 25)
        let told = try alerts(m).filter { $0.contains("\(m.root.path)/.brahma/notes/n10.md") }
        #expect(told.count == (mend == .onMain ? 0 : 1) && told.allSatisfy { $0.contains("main goes on without them, and Brahma removes none") }, "\(told)")
    }

    /// An approved item whose commit takes every engine name out of `main`.
    func mending(_ m: MergeFixture) async throws -> WorkItem {
        let i = try m.item("Mend")
        _ = try m.tools(m.eng3).call(name: "claim_lease", arguments: ["key": .string(i.key)]).text
        let wt = m.ws.worktreePath(key: i.key), names = try m.ws.engineNames(trackedBy: main(m))
        try GitFixture.plainGit(["rm", "-r", "--cached", "--quiet", "--"] + names, in: wt)
        try GitFixture.plainGit(["commit", "--quiet", "--no-verify", "-m", "take it out"], in: wt)
        _ = try m.tools(m.eng3).call(name: "submit_for_review", arguments: ["key": .string(i.key), "summary": .string("took it out")]).text
        try await m.cycle()
        try m.approve(try m.fresh(i))
        return try m.fresh(i)
    }

    enum Since: String, CaseIterable, Sendable { case ownHook, plantedHook, mode, text, folder, temporary, link }

    /// What became of the planted file since never blocks the change that takes it out. It goes while its bytes are the
    /// planted ones; another stays, and the owner reads its path; the engine's own hook and folder stay, and nobody is told.
    @Test(arguments: Since.allCases) func theMendingChangeLandsWhateverBecameOfTheFile(_ since: Since) async throws {
        let m = try MergeFixture(), fm = FileManager.default
        let path = switch since {
        case .ownHook, .plantedHook: ".brahma/hooks/pre-commit"
        case .mode, .text, .link: ".brahma/hooks/post-checkout"
        case .folder: ".brahma"
        case .temporary: ".brahma-tmp/planted"
        }
        try landedByAnOlderEngine(m, path: path)
        let file = m.root.appending(path: path), outside = try tempDir().appending(path: "outside")
        switch since {
        case .ownHook: try CompanyHooks.preCommit.write(to: file, atomically: true, encoding: .utf8)
        case .mode: try FakeTools.fixtureMode(0o744, at: file)
        case .text: try "echo changed\n".write(to: file, atomically: true, encoding: .utf8)
        case .folder:
            try fm.removeItem(at: file)
            try m.write(".brahma/notes/kept.md", "a note", in: m.root)
        case .temporary, .plantedHook: break
        case .link:
            try fm.removeItem(at: file)
            try "#!/bin/sh\necho planted\n".write(to: outside, atomically: true, encoding: .utf8)
            try fm.createSymbolicLink(at: file, withDestinationURL: outside)
        }
        let i = try await mending(m)
        let claimed = try company(m)
        let out = try #require(await queue(m).runNextBatch(company: claimed))
        #expect(try out.merged == [request(m, i).id], "\(out)")
        let left = try m.ws.engineNames(trackedBy: main(m))
        #expect(left.isEmpty)
        #expect(try GitFixture(existing: m.root).git(["ls-files", "--", ".brahma", ".brahma-tmp"]).isEmpty, "the root's index")
        let told = try alerts(m).filter { $0.contains("Brahma did not remove them") }
        switch since {
        case .ownHook, .plantedHook: #expect(try String(contentsOf: file, encoding: .utf8) == CompanyHooks.preCommit && told.isEmpty, "\(told)")
        case .mode, .temporary: #expect(!fm.fileExists(atPath: file.path) && told.isEmpty)
        case .text: #expect(try String(contentsOf: file, encoding: .utf8) == "echo changed\n" && told.count == 1 && told[0].contains("\"\(file.path)\". "), "\(told)")
        case .folder: #expect(try String(contentsOf: file.appending(path: "notes/kept.md"), encoding: .utf8) == "a note" && told.isEmpty)
        case .link: #expect(try fm.destinationOfSymbolicLink(atPath: file.path) == outside.path && fm.fileExists(atPath: outside.path) && told.count == 1)
        }
        let gone = try events(m).filter { $0.contains("removed, unchanged as they were: \"\(file.path)\"") }
        #expect(gone.count == ([.plantedHook, .mode, .temporary].contains(since) ? 1 : 0), "\(gone)")
        #expect(try !m.ws.isDirty(in: m.root))
    }

    /// The files go before the ref moves. A ref that then cannot be moved leaves `main` naming files that are gone, which nobody
    /// takes for a change: the next batch runs as ever, and lands.
    @Test(arguments: [".brahma/hooks/post-checkout", ".brahma-tmp/planted"])
    func aMoveThatFailsAfterTheFilesWentIsTriedAgain(_ path: String) async throws {
        let m = try MergeFixture()
        let old = try landedByAnOlderEngine(m, path: path)
        let i = try await mending(m)
        let lock = m.root.appending(path: ".git/refs/heads/main.lock")
        try Data().write(to: lock)
        let claimed = try company(m)
        let first = try #require(await queue(m).runNextBatch(company: claimed))
        #expect(try first.requeued == [request(m, i).id] && request(m, i).requeues == 0, "\(first)")
        #expect(try main(m) == old && !FileManager.default.fileExists(atPath: m.root.appending(path: path).path))
        #expect(try !m.ws.isDirty(in: m.root) && !m.ws.rootSnapshot(over: old).differs)
        try FileManager.default.removeItem(at: lock)
        let second = try #require(await queue(m).runNextBatch(company: claimed))
        #expect(try second.merged == [request(m, i).id], "\(second)")
        #expect(try m.store.asks(companyId: m.company.id).filter { $0.title == Store.quarantineTitle }.isEmpty)
    }

    /// The quarantine's reset does not put a file back that has left the folder, its ask says what else the merge does, and the
    /// accept takes out a planted file that still stands.
    @Test(arguments: [false, true]) func aQuarantineTakesItOutToo(gone: Bool) throws {
        let m = try MergeFixture()
        let old = try landedByAnOlderEngine(m), git = m.store.gitWorkspace(root: m.root, companyId: m.company.id)
        let hook = m.root.appending(path: ".brahma/hooks/post-checkout")
        if gone { try FileManager.default.removeItem(at: hook) }
        try m.write("stray.txt", "the owner's", in: m.root)
        try m.store.quarantineRoot(company: m.company, git: git, expectedMain: old, now: m.now)
        #expect(FileManager.default.fileExists(atPath: hook.path) == !gone)
        #expect(!FileManager.default.fileExists(atPath: m.root.appending(path: "stray.txt").path), "saved and reset")
        let ask = try #require(try m.store.asks(companyId: m.company.id).first { $0.title == Store.quarantineTitle })
        #expect(ask.summary.contains("Merging them also takes .brahma out of main"), "\(ask.summary)")
        let ref = try #require(Store.quarantineRef(of: ask))
        let head = try m.store.acceptMainCommit(companyId: m.company.id, ref: ref, owner: .test).head
        let left = try m.ws.engineNames(trackedBy: head)
        #expect(try left.isEmpty && main(m) == head)
        #expect(!FileManager.default.fileExists(atPath: hook.path))
        #expect(try String(contentsOf: m.root.appending(path: "stray.txt"), encoding: .utf8) == "the owner's")
    }

    /// A foreign `main` that tracks files there: it may be the engine's own that somebody force-added. The guard puts `main` back
    /// and deletes none of them, from no branch, the index forgets them, and the owner reads the paths, hooks first.
    @Test(arguments: [true, false]) func aRestoreDeletesNothingThere(onMain: Bool) throws {
        let m = try MergeFixture(), f = GitFixture(existing: m.root)
        let before = try main(m)
        for n in 10..<35 { try f.write(".brahma/notes/n\(n).md", "note \(n)") }
        try GitFixture.plainGit(["add", "-f", "--", ".brahma/notes"], in: m.root)
        let tip = try Way.forced.commit(in: m.root)
        #expect(try main(m) == tip && isPlanted(.forced, m), "the fixture holds")
        if !onMain { try GitFixture.plainGit(["switch", "--quiet", "-c", "elsewhere"], in: m.root) }
        guard case .restored = try MainGuardTests().check(m) else { Issue.record("not restored"); return }
        #expect(try main(m) == before && isPlanted(.forced, m))
        for n in 10..<35 { #expect(try String(contentsOf: m.root.appending(path: ".brahma/notes/n\(n).md"), encoding: .utf8) == "note \(n)") }
        let told = try alerts(m).filter { $0.contains("main was moved to \(tip.prefix(7)) outside Brahma") }
        let root = m.root.path
        #expect(told.count == 1 && told[0].contains("may be its own: \"\(root)/.brahma/hooks/post-checkout\", \"\(root)/.brahma/notes/n10.md\", "), "\(told)")
        #expect(told.first?.contains("n28.md\" and 6 more. ") == true, "\(told)")
        guard onMain else { return }
        #expect(try f.git(["ls-files", "--", ".brahma"]).isEmpty, "the root's index")
        #expect(try !m.ws.isDirty(in: m.root))
        try f.git(["reset", "--hard", "--quiet"])
        #expect(FileManager.default.fileExists(atPath: m.root.appending(path: ".brahma/notes/n10.md").path))
    }

    enum Hidden: CaseIterable, Sendable { case amongHooks, otherCase, link }

    /// What git can run is in the list however many files are beside it, and whatever sorts before it.
    @Test(arguments: Hidden.allCases) func whatRunsIsNamedFirst(_ way: Hidden) throws {
        let m = try MergeFixture(), f = GitFixture(existing: m.root), hooks = m.root.appending(path: ".brahma/hooks")
        for n in 10..<35 { try f.write(way == .amongHooks ? ".brahma/hooks/!a\(n)" : ".brahma/!a/n\(n)", "x") }
        var name = ".brahma/hooks/post-checkout"
        switch way {
        case .amongHooks: try f.write(name, "planted")
        case .otherCase:
            try f.write(name, "planted")
            name = ".brahma/HOOKS/post-checkout"
            try f.git(["update-index", "--add", "--cacheinfo", "100755,\(f.git(["hash-object", "-w", ".brahma/hooks/post-checkout"])),\(name)"])
        case .link:
            name = ".brahma/hooks"
            if FileManager.default.fileExists(atPath: hooks.path) { try FileManager.default.removeItem(at: hooks) }
            try FileManager.default.createSymbolicLink(atPath: hooks.path, withDestinationPath: "../tools")
        }
        if way != .otherCase { try f.git(["add", "-f", "--", name]) }
        try f.git(["add", "-f", "--", way == .amongHooks ? ".brahma/hooks" : ".brahma/!a"])
        try f.git(["commit", "--quiet", "--no-verify", "-m", "foreign"])
        guard case .restored = try MainGuardTests().check(m) else { Issue.record("not restored"); return }
        let all = try alerts(m)
        #expect(all.filter { $0.contains("may be its own: \"\(m.root.path)/\(name)\", ") && $0.contains(" and 6 more. ") }.count == 1, "\(all)")
    }

    @Test func theOrderOfTheListIsByWhatGitRuns() {
        #expect(GitWorkspace.whatRunsFirst([
            ".brahma-tmp/hooks/post-merge", ".brahma/a/hooks/post-merge", ".brahma/hooks/zz", ".brahma/hooks/sub/post-merge", ".brahma/hooks/POST-Merge",
            ".bra\u{200C}hma/hooks/update", ".BRAHMA/Hooks", ".brahma",
        ]) == [
            ".BRAHMA/Hooks", ".brahma", ".brahma/hooks/POST-Merge", ".bra\u{200C}hma/hooks/update", ".brahma/hooks/zz", ".brahma/hooks/sub/post-merge",
            ".brahma-tmp/hooks/post-merge", ".brahma/a/hooks/post-merge",
        ])
    }

    /// A top level too long to read is the request's own doing: that request goes back, with the reason.
    @Test func aTopLevelTooLongToListIsSentBack() async throws {
        let m = try MergeFixture()
        let i = try m.item()
        _ = try m.tools(m.eng).call(name: "claim_lease", arguments: ["key": .string(i.key)]).text
        for n in 0..<60 { try m.write("\(n)-" + String(repeating: "x", count: 150), "x", in: m.ws.worktreePath(key: i.key)) }
        _ = try m.tools(m.eng).call(name: "submit_for_review", arguments: ["key": .string(i.key), "summary": .string("many")]).text
        try await m.cycle()
        try m.approve(try m.fresh(i))
        m.store.planBarrierOutputLimit.bytes = 4096
        let claimed = try company(m)
        let out = try #require(await queue(m).runNextBatch(company: claimed))
        #expect(try out.bounced == [request(m, i).id] && request(m, i).detail?.contains("too many top-level files") == true, "\(out)")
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
        #expect(told.count == 1 && told.first?.contains("Acme: main at \(old.prefix(7)) has .brahma among its files") == true, "\(told)")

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
