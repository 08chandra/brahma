import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// X6a fix round 1, MUST 1: the revert scan runs git outside the store read. A repository whose config git refuses (an agent
/// wrote it) makes the store file an owner alert, which writes; inside a read that write would trip GRDB's non-reentrancy
/// precondition and crash `brahma measure`. Spawns git (the plan's `.processTier`; Ruling X6a-R1).
@Suite(.scratch) struct MeasureGitRefusalTests {
    @Test func refusedRepositoryConfigIsStatedNotFatal() throws {
        let f = try MeasureFixtures()
        let c = try f.company("Acme")
        try f.linksSince(MeasureFixtures.at(daysAgo: 365))
        let repo = try GitFixture(files: ["app.txt": "one\ntwo\n"])
        try f.exec("UPDATE company SET workspacePath = ? WHERE id = ?", [repo.root.path, c])
        let b0 = try repo.git(["rev-parse", "HEAD"])
        try repo.write("app.txt", "one\nTWO\n"); try repo.git(["commit", "-qam", "L"])
        let l = try repo.git(["rev-parse", "HEAD"])
        try f.land(c, [try f.item(c)], at: MeasureFixtures.at(daysAgo: 3), chain: (b0, [l]))
        // What an agent might write: a filter git would run.
        try repo.git(["config", "filter.evil.clean", "cat"])

        let report = try Measure.report(store: f.store, companyId: c, window: MeasureFixtures.window, now: MeasureFixtures.now)
        let revert = try #require(report.metric(.revertRate))
        #expect(revert.basis.contains("exact-inverse detection not run (git:"), "\(revert.basis)")
        #expect(revert.denominator == 1)
        // X6a final review minor: `measure` is read-only; the refusal is stated in the basis and writes no owner alert (the
        // engine's own git calls raise it).
        let alerts = try f.store.writer.read { db in
            try Int.fetchOne(db, sql: "SELECT count(*) FROM ask WHERE companyId = ? AND kind = ?", arguments: [c, AskKind.engineAlert.rawValue]) ?? 0
        }
        #expect(alerts == 0)
    }
}
