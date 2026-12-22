import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel

/// `AdoptLeavesMainTests`, with a git that fails or hangs (process tier).
@Suite(.scratch, .processTier) struct AdoptLeavesMainProcessTests {
    let a = AdoptLeavesMainTests(), t = EngineNameLandingTests()

    enum Broken: String, CaseIterable, Sendable { case ref = "update-ref", contains = "merge-base", count = "rev-list" }

    /// git that cannot save the head, or cannot say whether it leaves: nothing is adopted and nothing moves.
    @Test(.ownThread, arguments: Broken.allCases, CheckPinTests.Fault.allCases) func noRefNoAdopt(_ what: Broken, _ fault: CheckPinTests.Fault) throws {
        for asItStands in [false, true] {
            let m = try MergeFixture(), base = try t.main(m), landed = try a.commit(m, "landed.txt")
            try m.store.recordMainCommit(companyId: m.company.id, commit: landed)
            if asItStands { try a.git(m, "reset", "--quiet", "--hard", base) }
            let before = try t.main(m), seen = try tempDir().appending(path: "seen").path
            let act = fault == .hang ? "exec /bin/sleep 600" : "echo 'fatal: stand-in' >&2; exit 128"
            let dir = try CheckPinTests.standIn(cases: "*\" \(what.rawValue) \"*\(what == .ref ? "refs/brahma/*" : "")) echo x >> '\(seen)'; \(act);;")
            #expect(throws: (any Error).self) { try CheckPinTests().with(git: dir, m) { try a.adopt(m, asItStands ? nil : base) } }
            #expect(try String(contentsOfFile: seen, encoding: .utf8) == "x\n", "git was asked once, not for every free name")
            #expect(try t.main(m) == before && t.company(m).mainCommit == landed && a.told(m).isEmpty && a.refs(m).isEmpty)
        }
    }
}
