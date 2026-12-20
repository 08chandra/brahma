import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel

/// `AdoptLeavesMainTests`, with a real shell and with a git that fails or hangs (process tier).
@Suite(.scratch, .processTier) struct AdoptLeavesMainProcessTests {
    let a = AdoptLeavesMainTests(), t = EngineNameLandingTests()

    enum Planted: CaseIterable, Sendable { case hook, overTheEnginesOwn, link }

    /// A head that tracks the engine's folder cannot be adopted as it is. Its lines bring the work back without it, and nothing of
    /// it is written into the root meanwhile: the engine's own hook and the items' worktrees there stay.
    @Test(arguments: Planted.allCases, EngineNameLandingProcessTests.Shell.allCases)
    func theWayBackForAHeadThatTracksTheFolder(_ planted: Planted, _ shell: EngineNameLandingProcessTests.Shell) throws {
        let m = try MergeFixture(), base = try t.main(m)
        let path = planted == .hook ? ".brahma/hooks/post-checkout" : planted == .overTheEnginesOwn ? ".brahma/hooks/pre-commit" : ".brahma"
        let landed = try a.plumbed(m, "landed.txt", on: base)
        let index = ["GIT_INDEX_FILE": try tempDir().appending(path: "index").path]
        func git(_ arguments: String...) throws -> String { try GitFixture.plainGit(arguments, in: m.root, env: index) }
        _ = try git("read-tree", landed)
        _ = try git("update-index", "--add", "--cacheinfo", "\(planted == .link ? "120000" : "100755"),\(try git("rev-parse", "\(landed):landed.txt")),\(path)")
        let bad = try git("commit-tree", try git("write-tree"), "-p", landed, "-m", "planted")
        try m.store.recordMainCommit(companyId: m.company.id, commit: bad)
        for own in ["hooks/pre-commit", "wt/K-1/work.txt"] { try m.write(".brahma/\(own)", own, in: m.root) }

        try a.adopt(m, nil)
        let ref = try #require(try a.refs(m).first), alert = try #require(try a.told(m).first)
        #expect(throws: WorkError.self) { try a.adopt(m, ref) }
        #expect(alert.contains("2 commits left main") && alert.contains(ref) && alert.contains("an adopt too"), "\(alert)")
        let p = EngineNameLandingProcessTests(), text = p.lines(alert).joined(separator: "\n")
        for _ in 1...2 {
            let done = try p.paste(text, into: shell, m), now = try t.main(m)
            #expect(done.status == 0 && done.adopts.count == 1, "\(done)")
            #expect(try m.ws.isAncestor(bad, of: now) && m.ws.engineNames(trackedBy: now).isEmpty && t.company(m).mainCommit == now)
            #expect(try a.git(m, "symbolic-ref", "--short", "HEAD") == "main" && a.git(m, "status", "--porcelain").isEmpty)
        }
        #expect(FileManager.default.fileExists(atPath: m.root.appending(path: "landed.txt").path))
        for own in ["hooks/pre-commit", "wt/K-1/work.txt"] {
            #expect(try String(contentsOf: m.root.appending(path: ".brahma/\(own)"), encoding: .utf8) == own)
        }
        #expect(!FileManager.default.fileExists(atPath: m.root.appending(path: ".brahma/hooks/post-checkout").path))
    }

    enum Broken: String, CaseIterable, Sendable { case ref = "update-ref", contains = "merge-base", count = "rev-list" }

    /// git that cannot save the head, or cannot say whether it leaves: nothing is adopted and nothing moves.
    @Test(arguments: Broken.allCases, CheckPinTests.Fault.allCases) func noRefNoAdopt(_ what: Broken, _ fault: CheckPinTests.Fault) throws {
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
