import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan X6a Task 7: `SoakVerify` over store fixtures, with the repository's answers given as values (`FakeSoakGit`), except
/// `realRepositoryAnswers`, which runs git through the workspace's own `GitWorkspace`.
@Suite(.scratch) struct SoakVerifyTests {
    final class FakeSoakGit: SoakGit, @unchecked Sendable {
        var tip: String?
        var heads: [String: String] = [:]
        var commits: Set<String> = []
        /// (ancestor, descendant) pairs that hold.
        var ancestry: Set<[String]> = []
        init(tip: String?) { self.tip = tip; if let tip { commits.insert(tip) } }
        func soakMainTip() throws -> String? { tip }
        func soakItemHead(_ key: String) throws -> String? { heads[key] }
        func soakCommitExists(_ sha: String) throws -> Bool { commits.contains(sha) }
        func soakIsAncestor(_ a: String, of d: String) throws -> Bool { a == d || ancestry.contains([a, d]) }
    }

    static let sha1 = String(repeating: "1", count: 40), sha2 = String(repeating: "2", count: 40)
    static let head = String(repeating: "a", count: 40)
    static let takenAt = MeasureFixtures.now.addingTimeInterval(-3600)
    static let restarted = MeasureFixtures.now.addingTimeInterval(-600)

    /// Acme with one agent holding a lease on an in-progress item whose branch head is `head`, `main` at `sha1`.
    private func world() throws -> (f: MeasureFixtures, c: String, agent: String, item: MeasureFixtures.Item, git: FakeSoakGit) {
        let f = try MeasureFixtures()
        let c = try f.company("Acme")
        let agent = try f.agent(c, "eng", state: "running")
        let item = try f.item(c)
        try f.exec("UPDATE workItem SET status = 'inProgress', verifiedCommit = ? WHERE id = ?", [Self.sha2, item.id])
        try f.exec("INSERT INTO workLease (itemId, companyId, agentId, acquiredAt, expiresActive) VALUES (?, ?, ?, ?, 900)",
                   [item.id, c, agent, Self.takenAt])
        let git = FakeSoakGit(tip: Self.sha1)
        git.heads[item.key] = Self.head
        git.commits.formUnion([Self.head, Self.sha2])
        // The turn the restart started (the one running at the kill is recorded interrupted).
        try f.exec("""
            INSERT INTO turn (id, agentId, companyId, startedAt, outcome, kind) VALUES ('t-new', ?, ?, ?, 'inProgress', 'work')
            """, [agent, c, Self.restarted.addingTimeInterval(60)])
        return (f, c, agent, item, git)
    }

    private func checkpoint(_ w: (f: MeasureFixtures, c: String, agent: String, item: MeasureFixtures.Item, git: FakeSoakGit)) throws
        -> SoakCheckpoint {
        try SoakCheckpoint.take(store: w.f.store, git: w.git, companyId: w.c, now: Self.takenAt, engineStartedAt: Self.takenAt.addingTimeInterval(-86400))
    }

    private func verify(_ before: SoakCheckpoint, _ w: (f: MeasureFixtures, c: String, agent: String, item: MeasureFixtures.Item, git: FakeSoakGit),
                        started: Date? = restarted) throws -> SoakVerdict {
        try SoakVerify.run(before, store: w.f.store, git: w.git, now: MeasureFixtures.now, engineStartedAt: started, settle: SoakVerify.settle)
    }

    private func status(_ v: SoakVerdict, _ name: String) -> SoakCheck.Status? { v.checks.first { $0.name == name }?.status }

    @Test func cleanRestartPasses() throws {
        let w = try world()
        let before = try checkpoint(w)
        #expect(before.mainTip == Self.sha1)
        #expect(before.itemHeads == [w.item.key: Self.head])
        #expect(before.verifiedCommits == [w.item.key: Self.sha2])
        #expect(before.leases == [w.item.key: w.agent])
        #expect(try SoakCheckpoint.decode(json: before.json()) == before)
        let v = try verify(before, w)
        #expect(v.passed, "\(v.lines)")
        #expect(v.checks.map(\.name) == ["settled", "noLostCommits", "leasesRecovered", "noStuckMerges", "noDuplicateOutsideActions",
                                         "interruptedTurnsRecorded", "companyRunning"])
        #expect(v.lines.last == "verdict: pass")
    }

    @Test func missingCommitFails() throws {
        let w = try world()
        let before = try checkpoint(w)
        w.git.commits.remove(Self.head)
        let v = try verify(before, w)
        #expect(status(v, "noLostCommits") == .fail)
        #expect(v.lines.contains { $0.contains("missing: \(Self.head.prefix(12))") })
        #expect(v.lines.last == "verdict: fail")
    }

    @Test func rewoundMainFails() throws {
        let w = try world()
        let before = try checkpoint(w)
        w.git.tip = Self.sha2   // main moved to a commit that does not contain the old tip
        #expect(status(try verify(before, w), "noLostCommits") == .fail)
        // Moving forward is fine.
        w.git.ancestry.insert([Self.sha1, Self.sha2])
        #expect(status(try verify(before, w), "noLostCommits") == .pass)
    }

    @Test func restoreExplainsRewind() throws {
        let w = try world()
        let before = try checkpoint(w)
        w.git.tip = Self.sha2
        try w.f.exec("INSERT INTO restoreEpoch (id, companyId, mainCommit, listed, source, createdAt) VALUES ('r1', ?, ?, 1, 'backup', ?)",
                     [w.c, Self.sha2, Self.takenAt.addingTimeInterval(60)])
        let v = try verify(before, w)
        #expect(status(v, "noLostCommits") == .pass)
        #expect(v.lines.contains("noLostCommits: pass (main moved back by a restore)"))
    }

    @Test func orphanInProgressFails() throws {
        let w = try world()
        let before = try checkpoint(w)
        try w.f.exec("DELETE FROM workLease")
        let v = try verify(before, w)
        #expect(status(v, "leasesRecovered") == .fail)
        #expect(v.lines.contains { $0.contains("\(w.item.key) in progress without a lease") })
        // Released with the item back to ready: recovered.
        try w.f.exec("UPDATE workItem SET status = 'ready' WHERE id = ?", [w.item.id])
        #expect(status(try verify(before, w), "leasesRecovered") == .pass)
    }

    @Test func killedHolderLeaseFails() throws {
        let w = try world()
        let before = try checkpoint(w)
        try w.f.exec("UPDATE agent SET state = 'killed' WHERE id = ?", [w.agent])
        let v = try verify(before, w)
        #expect(status(v, "leasesRecovered") == .fail)
        #expect(v.lines.contains { $0.contains("\(w.item.key) leased to a killed agent") })
    }

    @Test func midMergeKillRecovers() throws {
        let w = try world()
        try w.f.exec("""
            INSERT INTO mergeBatch (id, companyId, number, step, requestIds, startedAt, updatedAt)
            VALUES ('b1', ?, 1, 'prepared', '[]', ?, ?)
            """, [w.c, Self.takenAt, Self.takenAt])
        let before = try checkpoint(w)
        #expect(before.openBatches == ["b1"])
        // Recovery finished the journal after the restart.
        try w.f.exec("UPDATE mergeBatch SET step = 'done', updatedAt = ? WHERE id = 'b1'", [Self.restarted])
        let v = try verify(before, w)
        #expect(status(v, "noStuckMerges") == .pass)
        #expect(v.passed, "\(v.lines)")
    }

    @Test func stuckBatchFails() throws {
        let w = try world()
        try w.f.exec("""
            INSERT INTO mergeBatch (id, companyId, number, step, requestIds, startedAt, updatedAt)
            VALUES ('b1', ?, 7, 'landing', '[]', ?, ?)
            """, [w.c, Self.takenAt, Self.takenAt])
        let v = try verify(try checkpoint(w), w)
        #expect(status(v, "noStuckMerges") == .fail)
        #expect(v.lines.contains { $0.contains("M-7 at landing") })
    }

    @Test func duplicateDeployFlagged() throws {
        let w = try world()
        try w.f.exec("""
            INSERT INTO release (id, companyId, number, version, status, provider, project, "commit", plan, commandsHash, rollbackPlan,
                                 proposedById, createdAt, deployStartedAt)
            VALUES ('rel1', ?, 1, '1.0.0', 'deploying', 'vercel', 'p', ?, '{}', 'h', '{}', 'system', ?, ?)
            """, [w.c, Self.sha1, Self.takenAt, Self.takenAt.addingTimeInterval(-60)])
        let before = try checkpoint(w)
        #expect(before.releaseDeploys.keys.sorted() == ["rel1"])
        #expect(try verify(before, w).passed)
        // The deploy started again after the restart: an outside action run twice.
        try w.f.exec("UPDATE release SET deployStartedAt = ? WHERE id = 'rel1'", [Self.restarted.addingTimeInterval(30)])
        let v = try verify(before, w)
        #expect(status(v, "noDuplicateOutsideActions") == .fail)
        #expect(v.lines.contains { $0.contains("release rel1 deployed again") })
    }

    @Test func interruptedTurnWithoutEndFails() throws {
        let w = try world()
        try w.f.exec("""
            INSERT INTO turn (id, agentId, companyId, startedAt, outcome, kind) VALUES ('t-old', ?, ?, ?, 'inProgress', 'work')
            """, [w.agent, w.c, Self.takenAt])
        let before = try checkpoint(w)
        #expect(status(try verify(before, w), "interruptedTurnsRecorded") == .fail)
        try w.f.exec("UPDATE turn SET outcome = 'interrupted', endedAt = ? WHERE id = 't-old'", [Self.restarted])
        #expect(status(try verify(before, w), "interruptedTurnsRecorded") == .pass)
    }

    @Test func notSettledIsWait() throws {
        let w = try world()
        let before = try checkpoint(w)
        let early = try verify(before, w, started: MeasureFixtures.now.addingTimeInterval(-30))
        #expect(early.wait); #expect(!early.passed)
        #expect(early.lines == ["settled: wait (the engine has run 30 s of 300 s since its start)", "verdict: wait"])
        let none = try verify(before, w, started: nil)
        #expect(none.wait)
        #expect(none.lines.first == "settled: wait (no engine is running)")
    }

    @Test func pausedCompanyFails() throws {
        let w = try world()
        let before = try checkpoint(w)
        try w.f.exec("UPDATE company SET status = 'paused' WHERE id = ?", [w.c])
        let v = try verify(before, w)
        #expect(status(v, "companyRunning") == .fail)
        #expect(v.lines.contains { $0.contains("the company is paused") })
    }

    /// The repository side through the company's own `GitWorkspace` (spawns git).
    @Test func realRepositoryAnswers() throws {
        let f = try MeasureFixtures()
        let c = try f.company("Acme")
        let repo = try GitFixture(files: ["app.txt": "one\n"])
        try f.exec("UPDATE company SET workspacePath = ? WHERE id = ?", [repo.root.path, c])
        let tip = try repo.git(["rev-parse", "HEAD"])
        let git = repo.ws
        #expect(try git.soakMainTip() == tip)
        #expect(try git.soakCommitExists(tip))
        #expect(try !git.soakCommitExists(String(repeating: "e", count: 40)))
        #expect(throws: GitError.self) { try git.soakCommitExists("HEAD") }
        #expect(try git.soakItemHead("ACME-1") == nil)
        let before = try SoakCheckpoint.take(store: f.store, companyId: c, now: Self.takenAt, engineStartedAt: nil)
        #expect(before.mainTip == tip)
        try repo.write("app.txt", "two\n"); try repo.git(["commit", "-qam", "next"])
        #expect(try git.soakIsAncestor(tip, of: try #require(try git.soakMainTip())))
    }

    /// Fix round 1: the checkpoint file is new and 0600, written through a temporary file and a link, so a refused or failed
    /// write leaves nothing behind.
    @Test func checkpointWriteLeavesNothingOnFailure() throws {
        let w = try world()
        let before = try checkpoint(w)
        let dir = try Scratch.dir()   // removed with the run's scratch root
        let file = dir.appending(path: "c.json")
        try before.write(to: file)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["c.json"])
        #expect((try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int) == 0o600)
        #expect(try SoakCheckpoint.decode(json: Data(contentsOf: file)) == before)
        #expect(throws: MeasureError.self) { try before.write(to: file) }
        // A dangling link under the name is refused too, and nothing is written through it.
        let link = dir.appending(path: "l.json")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: dir.appending(path: "target.json").path)
        #expect(throws: MeasureError.self) { try before.write(to: link) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() == ["c.json", "l.json"])
        // A directory that cannot be written: nothing anywhere.
        let locked = dir.appending(path: "locked", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked.path)  // exec-bit fixture: a read-only directory
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path) }  // exec-bit fixture: restored
        #expect(throws: MeasureError.self) { try before.write(to: locked.appending(path: "c.json")) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: locked.path).isEmpty)
    }
}
