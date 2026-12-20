import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel

/// An owner's adopt whose new `main` does not contain what `main` had: each head that leaves is kept under a ref of its own, and the
/// owner reads which ref, how much, and the way back. The guard takes the new `main` for right, so nothing else would tell.
@Suite(.scratch) struct AdoptLeavesMainTests {
    let t = EngineNameLandingTests()

    @discardableResult
    func git(_ m: MergeFixture, _ arguments: String...) throws -> String { try GitFixture(existing: m.root).git(arguments) }
    func commit(_ m: MergeFixture, _ name: String) throws -> String {
        try m.write(name, name, in: m.root)
        try git(m, "add", name); try git(m, "commit", "--quiet", "-m", name)
        return try t.main(m)
    }
    func plumbed(_ m: MergeFixture, _ name: String, on parent: String) throws -> String {
        try GitFixture(existing: m.root).plantCommit(parent: parent, path: name, text: name, message: name)
    }
    func refs(_ m: MergeFixture) throws -> [String] { try git(m, "for-each-ref", "--format=%(refname)", "refs/brahma/foreign/").split(separator: "\n").map(String.init) }
    func told(_ m: MergeFixture) throws -> [String] { try t.alerts(m).filter { $0.contains(" left main ") } }
    @discardableResult
    func adopt(_ m: MergeFixture, _ commit: String?, told: (String) -> Void = { _ in }) throws -> String {
        try m.store.adoptMain(companyId: m.company.id, commit: commit, now: m.now, owner: .test, told: told)
    }

    enum Way: CaseIterable, Sendable { case anotherCommit, asItStands, byItsName, accept }

    @Test(arguments: Way.allCases) func theRecordedHeadIsKept(_ way: Way) throws {
        let m = try MergeFixture(), base = try t.main(m)
        _ = try commit(m, "one.txt")
        let landed = try commit(m, "two.txt")
        try m.store.recordMainCommit(companyId: m.company.id, commit: landed)
        if way != .anotherCommit { try git(m, "reset", "--quiet", "--hard", base) }
        var said: [String] = []
        switch way {
        case .anotherCommit: try adopt(m, base) { said.append($0) }
        case .asItStands: try adopt(m, nil) { said.append($0) }
        case .byItsName: try adopt(m, "main") { said.append($0) }
        case .accept: try m.store.acceptMainCommit(companyId: m.company.id, owner: .test) { said.append($0) }
        }
        let ref = try #require(try refs(m).first), alerts = try told(m)
        #expect(try refs(m).count == 1 && git(m, "rev-parse", ref) == landed && t.main(m) == base && t.company(m).mainCommit == base)
        #expect(GitWorkspace.engineManaged(ref, ownBranch: ""), "a plan turn's end leaves it alone")
        #expect(alerts.count == 1 && alerts == said, "\(alerts) \(said)")
        #expect(alerts.first?.contains("2 commits left main") == true && alerts.first?.contains("adopt-main \(m.company.slug) \(ref) ") == true, "\(alerts)")
        // The way back, which keeps in turn what it takes out.
        let after = try plumbed(m, "three.txt", on: base)
        try adopt(m, after)
        try adopt(m, ref)
        #expect(try t.main(m) == landed && t.company(m).mainCommit == landed && FileManager.default.fileExists(atPath: m.root.appending(path: "two.txt").path))
        #expect(try told(m).count == 2 && refs(m).contains { try git(m, "rev-parse", $0) == after })
    }

    /// `main` may stand ahead of the record (a commit of the owner's, a move that was not recorded) or beside it. `left`: what the
    /// adopted commit does not contain.
    enum Live: CaseIterable, Sendable { case ahead, aheadOfAKeptRecord, beside, behind }

    @Test(arguments: Live.allCases) func mainAsItStandsIsKeptToo(_ live: Live) throws {
        let m = try MergeFixture(), base = try t.main(m)
        let recorded = try commit(m, "recorded.txt")
        try m.store.recordMainCommit(companyId: m.company.id, commit: recorded)
        if live == .beside || live == .behind { try git(m, "reset", "--quiet", "--hard", base) }
        let standing = try live == .behind ? base : commit(m, "standing.txt")
        let start = try live == .behind ? git(m, "commit-tree", "\(base)^{tree}", "-m", "unrelated") : base
        try adopt(m, plumbed(m, "new.txt", on: live == .ahead ? recorded : start))
        let kept = Set(try refs(m).map { try git(m, "rev-parse", $0) })
        // One ref for a head that another kept head contains.
        #expect(kept == (live == .beside ? [recorded, standing] : live == .behind ? [recorded] : [standing]))
        let alerts = try told(m)
        #expect(try alerts.count == kept.count && refs(m).allSatisfy { ref in alerts.contains { $0.contains(ref) } }, "\(alerts)")
        #expect(alerts.contains { $0.contains(live == .aheadOfAKeptRecord || live == .behind ? "2 commits" : "1 commit ") }, "\(alerts)")
    }

    /// Three adopts in one second: every head has its ref, and no alert swallows another.
    @Test func noRefIsOverwritten() throws {
        let m = try MergeFixture(), base = try t.main(m)
        let heads = try ["one.txt", "two.txt", "three.txt"].map { try plumbed(m, $0, on: base) }
        for head in heads { try adopt(m, head) }
        #expect(try refs(m).map { try git(m, "rev-parse", $0) } == Array(heads.prefix(2)) && told(m).count == 2)
    }

    @Test func nothingIsSaidWhenNothingLeaves() throws {
        let m = try MergeFixture(), base = try t.main(m)
        try adopt(m, plumbed(m, "on.txt", on: base))
        try adopt(m, nil)
        #expect(try refs(m).isEmpty && told(m).isEmpty)
    }

    /// `main` as it stands, called by its name, is refused like `main` as it stands.
    @Test func aNameForMainIsNoWayRoundTheFoldersRule() throws {
        let m = try MergeFixture(), base = try t.main(m)
        try t.landedByAnOlderEngine(m)
        try m.store.recordMainCommit(companyId: m.company.id, commit: base)
        #expect(throws: WorkError.self) { try adopt(m, "main") }
        #expect(try t.company(m).mainCommit == base && refs(m).isEmpty)
    }

    /// With landing by pull requests the local `main` is the remote's.
    @Test func inPRModeTheWayBackIsAPullRequest() throws {
        var company = try MergeFixture().company
        company.landing = .pr
        let left = GitWorkspace.LeftMain(head: String(repeating: "a", count: 40), ref: "refs/brahma/foreign/20261220-120000-1", commits: 1, engineNames: [])
        let text = Store.leftMainText(left, now: String(repeating: "b", count: 40), company: company)
        #expect(text.contains("1 commit left main") && text.contains("git branch <name> \(left.ref)") && !text.contains("adopt-main"), "\(text)")
    }
}
