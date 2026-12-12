import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaAppModel

/// Task 10 fix round 1 (X8-51, X8-53): the item inspector and the backlog mark outside content, and draw imported text through
/// the stored-value gate.
@MainActor @Suite(.scratch) struct PRInspectorTests {
    typealias World = PRModelTests.World
    static let secret = PRModelTests.secret

    /// Task 10 fix round 1 (X8-51): the inspector header draws the title through the stored-value gate (withheld when it holds
    /// one, or when the values can't be read), and a backlog row whose item is outside content (`WorkItem.untrustedMarker`)
    /// carries the EXTERNAL chip; the item's own work does not.
    @Test func inspectorTitleIsGatedAndBacklogRowsMarkExternal() async throws {
        let s = try await World.make()
        let w = s.w
        try w.store.setSecret(companyId: w.company.id, name: "STRIPE_KEY", value: Self.secret, isTest: false, vault: w.model.secretVault)
        let repo = try #require(GitHubRepoRef.parse(slug: "acme/app"))
        func imported(_ number: Int, _ title: String) throws -> WorkItem {
            let source = IssueImport.taintSource(number: "\(number)", login: "mallory")
            let snapshot = IssueImport.Snapshot(number: number, url: IssueImport.originURL(repo: repo, number: number), author: "mallory",
                                                title: ExternalText(text: title, source: source), body: ExternalText(text: "b", source: source),
                                                trusted: false, editor: nil, hash: "h\(number)", updatedAt: Date())
            return try #require(try w.store.importIssue(companyId: w.company.id, snapshot: snapshot))
        }
        let plain = try imported(7, "Fix the login page")
        let leaking = try imported(8, "Use \(Self.secret) for the charge")
        let own = try w.item("Own work")
        await w.refresh()

        #expect(await w.model.gatedItemTitle(itemKey: plain.key) == "Fix the login page")
        #expect(await w.model.gatedItemTitle(itemKey: leaking.key) == RefBodies.withheldLine)
        #expect(await w.model.gatedItemTitle(itemKey: own.key) == "Own work")
        #expect(await w.model.gatedItemTitle(itemKey: "NOPE-1") == nil)

        let rows = Dictionary(uniqueKeysWithValues: w.model.backlogRows.map { ($0.key, $0) })
        #expect(rows[plain.key]?.external == true && rows[leaking.key]?.external == true)
        #expect(rows[own.key]?.external == false)
        // The narrow row's icon says what the chip says (tooltip and accessibility label).
        #expect(ItemRow.externalHelp == "External: imported from outside, untrusted")
        #expect(w.model.boardColumns.flatMap(\.rows).first { $0.key == plain.key }?.external == true)

        // No owner principal: the values are not read, the title is withheld (fail closed).
        w.model.owner = nil
        #expect(await w.model.gatedItemTitle(itemKey: plain.key) == RefBodies.withheldLine)
    }

    /// Task 10 fix round 2 (Ruling 5): the backlog row titles and the inspector's "Waits for" titles go through the same gate as
    /// the header — withheld when one holds a stored value, every one withheld when the values can't be read.
    @Test func backlogAndDependencyTitlesAreGated() async throws {
        let s = try await World.make()
        let w = s.w
        try w.store.setSecret(companyId: w.company.id, name: "STRIPE_KEY", value: Self.secret, isTest: false, vault: w.model.secretVault)
        let repo = try #require(GitHubRepoRef.parse(slug: "acme/app"))
        let source = IssueImport.taintSource(number: "8", login: "mallory")
        let snapshot = IssueImport.Snapshot(number: 8, url: IssueImport.originURL(repo: repo, number: 8), author: "mallory",
                                            title: ExternalText(text: "Use \(Self.secret) for the charge", source: source),
                                            body: ExternalText(text: "b", source: source), trusted: false, editor: nil, hash: "h8", updatedAt: Date())
        let leaking = try #require(try w.store.importIssue(companyId: w.company.id, snapshot: snapshot))
        let plain = try w.item("Plain dependency")
        let waiting = try w.item("Waits on both")
        try w.store.addDependency(itemId: waiting.id, dependsOn: leaking.id, by: .owner)
        try w.store.addDependency(itemId: waiting.id, dependsOn: plain.id, by: .owner)
        await w.refresh()

        let titles = await w.model.gatedRowTitles(w.model.backlogRows)
        #expect(titles[leaking.key] == RefBodies.withheldLine)
        #expect(titles[plain.key] == "Plain dependency" && titles[waiting.key] == "Waits on both")
        #expect(!titles.values.contains { $0.contains(Self.secret) })

        let detail = try #require(await w.model.itemDetail(key: waiting.key))
        let deps = Dictionary(uniqueKeysWithValues: detail.dependencies.map { ($0.key, $0.title) })
        #expect(deps[leaking.key] == RefBodies.withheldLine && deps[plain.key] == "Plain dependency", "\(deps)")

        // No owner principal: the values are not read, every title is withheld (fail closed).
        w.model.owner = nil
        #expect(await w.model.gatedRowTitles(w.model.backlogRows).values.allSatisfy { $0 == RefBodies.withheldLine })
        #expect(try #require(await w.model.itemDetail(key: waiting.key)).dependencies.allSatisfy { $0.title == RefBodies.withheldLine })
    }

    /// Task 10 fix round 1 (X8-53): GitHub's words in the inspector carry the EXTERNAL chip beside "GitHub said:", with the
    /// same note the LANDING panel's row gives; the engine's own hold does not.
    @Test func gitHubWordsInTheInspectorAreMarkedExternal() async throws {
        let s = try await World.make()
        let own = try s.w.item("Own work")
        var landing = PRLanding(itemId: own.id, companyId: s.w.company.id, branch: "brahma/\(own.key)-own", pushedSHA: String(repeating: "a", count: 40),
                                prNumber: 3, prURL: "https://github.com/acme/app/pull/3", state: .checksFailed, lastError: "lint failed",
                                updatedAt: Date(), holdOrigin: .remote)
        let gate = GlobalSearch.TextGate(knownValues: [("STRIPE_KEY", Self.secret)])
        let remote = ItemPRLines.make(item: own, landing: landing, gate: gate)
        #expect(remote.holdFromGitHub && remote.holdExternalNote == PRText.gitHubWordsNote)
        #expect(!remote.external, "the item itself is the company's own work")
        #expect(PRLandingRow.make(landing, item: own, gate: gate).externalNote == PRText.gitHubWordsNote)
        landing.holdOrigin = .engine
        #expect(ItemPRLines.make(item: own, landing: landing, gate: gate).holdExternalNote == nil)
    }

    /// Task 10 fix round 1 (X8-54): the inspector lists the item's held status comments (why, gated) and the owner's Skip drops
    /// one for good, with the principal; without one it is refused and nothing changes.
    @Test func heldCommentsShowAndTheOwnerSkipsOne() async throws {
        let s = try await World.make()
        let w = s.w
        try w.store.setSecret(companyId: w.company.id, name: "STRIPE_KEY", value: Self.secret, isTest: false, vault: w.model.secretVault)
        let item = try w.item("Flooded")
        let now = Store.now()
        func record(_ kind: IssueComment.Kind, _ pr: Int?, _ why: String?, _ state: IssueComment.State) throws {
            let id = try #require(IssueComment.requestId(itemId: item.id, kind: kind, prNumber: pr))
            try w.store.writer.write { db in
                try IssueComment(requestId: id, companyId: w.company.id, itemId: item.id, kind: kind, prNumber: pr, repo: "acme/app",
                                 issueNumber: 7, body: "b", state: state, lastError: why, createdAt: now, updatedAt: now).insert(db)
            }
        }
        try record(.pickedUp, nil, "issue #7 has more than 10 pages of comments", .pending)
        try record(.prOpened, 3, "GitHub said \(Self.secret)", .sending)
        try record(.prOpened, 4, nil, .posted)
        await w.refresh()
        let lines = try #require(await w.model.itemPRLines(itemKey: item.key))
        #expect(lines.heldComments.map(\.id) == ["\(item.id)-picked-up", "\(item.id)-pr-3"])
        #expect(lines.heldComments.first?.note == "Issue comment held: issue #7 has more than 10 pages of comments")
        #expect(lines.heldComments.last?.note == RefBodies.withheldLine, "a stored value is withheld")
        #expect(!lines.isEmpty)

        let owner = w.model.owner
        w.model.owner = nil
        #expect(await w.model.skipIssueComment(requestId: "\(item.id)-picked-up") == false)
        #expect(w.model.errorMessage != nil)
        #expect(try w.store.issueComments(itemId: item.id).first { $0.kind == .pickedUp }?.state == .pending)
        w.model.owner = owner
        #expect(await w.model.skipIssueComment(requestId: "\(item.id)-picked-up"))
        #expect(try w.store.issueComments(itemId: item.id).first { $0.kind == .pickedUp }?.state == .skipped)
        #expect(try #require(await w.model.itemPRLines(itemKey: item.key)).heldComments.map(\.id) == ["\(item.id)-pr-3"])
    }
}
