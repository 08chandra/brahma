import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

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
        // Safety audit (fix round 2): the one recursive delete X6a's tests make is of a fixture strictly below this process's
        // scratch root, never the root itself or anything above it.
        let scratch = Scratch.root.standardizedFileURL.path
        try #require(zeta.root.standardizedFileURL.path.hasPrefix(scratch + "/") && zeta.root.lastPathComponent == "ws")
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

    /// Safety audit (fix round 2): the scan reads a repository only at an absolute workspace path whose `.git` is a real
    /// directory. An empty or relative path would resolve against the working directory (under `swift test`, a worktree of the
    /// Brahma repository itself, whose `.git` is a `gitdir:` file pointing into the owner's real repository).
    @Test func scanReadsOnlyARealRepositoryAtAnAbsolutePath() throws {
        for path in ["", ".", "./", "relative/ws", "/"] {
            #expect(Measure.repositoryRoot(path) == nil, "\(path)")
        }
        let real = try GitFixture(files: ["app.txt": "one\n"])
        // As stored, never standardized (`/private/var` stays itself: the workspace's `core.hooksPath` names that spelling).
        #expect(Measure.repositoryRoot(real.root.path).map { PathBytes.equal($0.path, real.root.path) } == true)
        #expect(Measure.repositoryRoot(real.root.path + "/../" + real.root.lastPathComponent) == nil, "a `..` part is refused")
        // A `gitdir:` file (a linked worktree) and a symlinked `.git` are refused.
        let linked = try tempDir()
        try "gitdir: \(real.root.appending(path: ".git").path)\n".write(to: linked.appending(path: ".git"), atomically: true, encoding: .utf8)
        #expect(Measure.repositoryRoot(linked.path) == nil)
        let symlinked = try tempDir()
        try FileManager.default.createSymbolicLink(at: symlinked.appending(path: ".git"), withDestinationURL: real.root.appending(path: ".git"))
        #expect(Measure.repositoryRoot(symlinked.path) == nil)
        // A company whose workspace path is empty: no git runs, and the basis says so.
        let f = try MeasureFixtures()
        let c = try f.company("Acme")
        try f.exec("UPDATE company SET workspacePath = '' WHERE id = ?", [c])
        let revert = try #require(try Measure.report(store: f.store, companyId: c, window: MeasureFixtures.window, now: MeasureFixtures.now)
            .metric(.revertRate))
        #expect(revert.basis.contains("exact-inverse detection not run (no repository)"), "\(revert.basis)")
    }
}
