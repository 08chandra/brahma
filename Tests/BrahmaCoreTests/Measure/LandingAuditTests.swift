import Testing
import Foundation
@testable import BrahmaCore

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
        let result = try LandingAudit.run(store: f.store, git: repo.ws, companyId: c, since: nil)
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
        let result = try LandingAudit.run(store: f.store, git: repo.ws, companyId: c, since: nil)
        #expect(result.unverified == ["\(outside.prefix(12)) made on main outside Brahma"])
        #expect(!result.passed)
    }
}
