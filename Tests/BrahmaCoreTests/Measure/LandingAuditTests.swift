import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan X6a Task 6: `LandingAudit.run` over a real repository's first-parent `main` (spawns git: the plan's `.processTier`;
/// Ruling X6a-R1), with the merge queue's records built by `MeasureFixtures`.
@Suite(.scratch) struct LandingAuditTests {
    /// A company whose workspace holds a root commit and two queue landings on `main` (L, then M).
    private func company(_ f: MeasureFixtures) throws -> (id: String, repo: GitFixture, landed: [String]) {
        let id = try f.company("Acme")
        let repo = try GitFixture(files: ["app.txt": "one\n"])
        try f.exec("UPDATE company SET workspacePath = ? WHERE id = ?", [repo.root.path, id])
        let b0 = try repo.git(["rev-parse", "HEAD"])
        try repo.write("app.txt", "two\n"); try repo.git(["commit", "-qam", "L"])
        let l = try repo.git(["rev-parse", "HEAD"])
        try repo.write("app.txt", "three\n"); try repo.git(["commit", "-qam", "M"])
        let m = try repo.git(["rev-parse", "HEAD"])
        try f.land(id, [try f.item(id), try f.item(id)], at: MeasureFixtures.at(daysAgo: 2), chain: (b0, [l, m]))
        return (id, repo, [l, m])
    }

    @Test func allQueueLandingsVerified() throws {
        let f = try MeasureFixtures()
        let (c, repo, _) = try company(f)
        let result = try LandingAudit.run(store: f.store, git: repo.ws, companyId: c)
        #expect(result.commits == 3)
        #expect(result.verified == 2)
        #expect(result.imported.count == 1, "the root commit")
        #expect(result.unverified.isEmpty)
        #expect(result.passed)
        #expect(result.summary.first == "landings verified: 100.0% (2/2); owner-accepted 0; imported 1")
    }

    @Test func outsideCommitIsUnverified() throws {
        let f = try MeasureFixtures()
        let (c, repo, _) = try company(f)
        try repo.write("app.txt", "four\n"); try repo.git(["commit", "-qam", "made on main outside Brahma"])
        let outside = try repo.git(["rev-parse", "HEAD"])
        let result = try LandingAudit.run(store: f.store, git: repo.ws, companyId: c)
        #expect(result.unverified == ["\(outside.prefix(12)) made on main outside Brahma"])
        #expect(!result.passed)
    }

    /// A pre-table short id counts only when it names exactly one commit in the whole repository; a ground collision (two
    /// commits with that prefix) explains nothing.
    @Test func legacyShortIdResolvedOnlyWhenUnique() throws {
        let f = try MeasureFixtures()
        let (c, repo, _) = try company(f)
        try repo.write("app.txt", "owner fix\n"); try repo.git(["commit", "-qam", "owner adopted this"])
        let adopted = try repo.git(["rev-parse", "HEAD"])
        try f.exec("UPDATE measureMeta SET value = ? WHERE key = 'linksSince'", [String(MeasureFixtures.now.timeIntervalSince1970)])
        try f.exec("INSERT INTO activityEvent (companyId, kind, text, createdAt) VALUES (?, 'merge', ?, ?)",
                   [c, "main adopted at \(adopted.prefix(7)) by the owner", MeasureFixtures.at(daysAgo: 1)])
        #expect(try repo.ws.commitsMatching(prefix: String(adopted.prefix(7))) == [adopted])
        let unique = try LandingAudit.run(store: f.store, git: repo.ws, companyId: c)
        #expect(unique.ownerAcceptedShortId == [String(adopted.prefix(12))])
        #expect(unique.passed)
        // A short id that two commits share (it can be ground to collide) names nothing; nor does one that names none.
        var records = try f.store.writer.read { db in try LandingAudit.records(db, companyId: c) }
        try LandingAudit.resolveLegacy(&records) { _ in [adopted, String(repeating: "f", count: 40)] }
        #expect(records.legacyResolved.isEmpty)
        try LandingAudit.resolveLegacy(&records) { _ in [] }
        #expect(records.legacyResolved.isEmpty)
        try LandingAudit.resolveLegacy(&records) { _ in [adopted] }
        #expect(records.legacyResolved == [adopted])
    }
}
