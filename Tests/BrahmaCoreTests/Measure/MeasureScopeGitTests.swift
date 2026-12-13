import Testing
import Foundation
@testable import BrahmaCore

/// Plan X6a Task 4, Review Focus 5 (git leg): `measure acme` reads only acme's workspace repository. Spawns git (the plan's
/// `.processTier`; Ruling X6a-R1).
@Suite(.scratch) struct MeasureScopeGitTests {
    /// A company whose workspace holds L (a change) and M (its exact inverse), both landed in the window.
    private func company(_ f: MeasureFixtures, _ name: String) throws -> (id: String, root: URL) {
        let id = try f.company(name)
        let repo = try GitFixture(files: ["app.txt": "one\ntwo\n"])
        try f.exec("UPDATE company SET workspacePath = ? WHERE id = ?", [repo.root.path, id])
        let b0 = try repo.git(["rev-parse", "HEAD"])
        try repo.write("app.txt", "one\nTWO\n"); try repo.git(["commit", "-qam", "L"])
        let l = try repo.git(["rev-parse", "HEAD"])
        try repo.write("app.txt", "one\ntwo\n"); try repo.git(["commit", "-qam", "M"])
        let m = try repo.git(["rev-parse", "HEAD"])
        try f.land(id, [try f.item(id)], at: MeasureFixtures.at(daysAgo: 3), chain: (b0, [l]))
        try f.land(id, [try f.item(id)], at: MeasureFixtures.at(daysAgo: 2), chain: (l, [m]))
        return (id, repo.root)
    }

    @Test func otherWorkspaceNeverRead() throws {
        let f = try MeasureFixtures()
        try f.linksSince(MeasureFixtures.at(daysAgo: 365))
        let acme = try company(f, "Acme")
        let zeta = try company(f, "Zeta")
        // Zeta's repository is gone: acme's report never needs it.
        try FileManager.default.removeItem(at: zeta.root)
        let report = try Measure.report(store: f.store, companyId: acme.id, window: MeasureFixtures.window, now: MeasureFixtures.now)
        let revert = try #require(report.metric(.revertRate))
        #expect(revert.numerator == 1); #expect(revert.denominator == 2)
        #expect(revert.detail.map(\.display) == ["ACME-2 reverts ACME-1 (exact inverse)"])
        // Zeta's report says its scan could not read a repository; it never reads acme's.
        let z = try #require(try Measure.report(store: f.store, companyId: zeta.id, window: MeasureFixtures.window, now: MeasureFixtures.now)
            .metric(.revertRate))
        #expect(z.numerator == 0)
        #expect(z.basis.contains("exact-inverse detection not run"))
    }
}
