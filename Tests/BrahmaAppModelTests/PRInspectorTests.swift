import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaAppModel

/// Task 10 fix round 1 (X8-51, X8-53): the item inspector and the backlog mark outside content, and draw imported text through
/// the stored-value gate.
@MainActor @Suite(.scratch) struct PRInspectorTests {
    typealias World = PRModelTests.World
    static let secret = PRModelTests.secret

    /// Task 10 fix round 1 (X8-51), Plan G: the inspector header draws the card's title, a line through the company's gate
    /// (withheld when it holds a stored value, or when the values can't be read), and a backlog row whose item is outside
    /// content (`WorkItem.untrustedMarker`) carries the EXTERNAL chip; the item's own work does not.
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
        await w.model.refreshDisplayGates(force: true)

        func title(_ item: WorkItem) throws -> Shown {
            w.model.itemCard(try #require(w.model.item(key: item.key)), detail: nil, merge: nil).row.title
        }
        #expect(try title(plain).text == "Fix the login page")
        #expect(try title(leaking) == .withheldLine)
        #expect(try title(own).text == "Own work")

        let rows = Dictionary(uniqueKeysWithValues: w.model.backlogRows.map { ($0.actionKey, $0) })
        #expect(rows[plain.key]?.external == true && rows[leaking.key]?.external == true)
        #expect(rows[own.key]?.external == false)
        #expect(rows[leaking.key]?.title == .withheldLine, "the backlog row's title is the same gated line")
        // The narrow row's icon says what the chip says (tooltip and accessibility label).
        #expect(EngineLabels.externalHelp.text == ItemRow.externalHelp)
        #expect(ItemRow.externalHelp == "External: imported from outside, untrusted")
        #expect(w.model.boardColumns.flatMap(\.rows).first { $0.actionKey == plain.key }?.external == true)

        // The values can't be read: the title is withheld (fail closed).
        let card = ShownRows.itemCard(item: plain, row: ItemRows.row(plain, handles: [:], run: nil), detail: nil, merge: nil,
                                      gate: .unread, timeZone: .current)
        #expect(card.row.title == .withheldLine)
    }

    /// Task 10 fix round 2 (Ruling 5), Plan G: the backlog row titles and the inspector's "Waits for" titles are lines through
    /// the same gate as the header — withheld when one holds a stored value, every one withheld when the values can't be read.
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
        await w.model.refreshDisplayGates(force: true)

        let titles = Dictionary(uniqueKeysWithValues: w.model.backlogRows.map { ($0.actionKey, $0.title) })
        #expect(titles[leaking.key] == .withheldLine)
        #expect(titles[plain.key]?.text == "Plain dependency" && titles[waiting.key]?.text == "Waits on both")
        #expect(!titles.values.contains { $0.text.contains(Self.secret) })

        let detail = try #require(await w.model.itemDetail(key: waiting.key))
        let card = w.model.itemCard(try #require(w.model.item(key: waiting.key)), detail: detail, merge: nil)
        let deps = Dictionary(uniqueKeysWithValues: (card.detail?.dependencies ?? []).map { ($0.id, $0.title) })
        #expect(deps[leaking.key] == .withheldLine && deps[plain.key]?.text == "Plain dependency", "\(deps)")

        // The values can't be read: every title is withheld (fail closed).
        let unread = ShownRows.itemCard(item: waiting, row: ItemRows.row(waiting, handles: [:], run: nil), detail: detail, merge: nil,
                                        gate: .unread, timeZone: .current)
        #expect(unread.row.title == .withheldLine)
        #expect(unread.detail?.dependencies.allSatisfy { $0.title == .withheldLine } == true)
    }

    /// Task 10 fix round 1 (X8-53): GitHub's words in the inspector carry the EXTERNAL chip beside "GitHub said:", with the
    /// same note the LANDING panel's row gives; the engine's own hold does not.
    @Test func gitHubWordsInTheInspectorAreMarkedExternal() async throws {
        let s = try await World.make()
        let own = try s.w.item("Own work")
        var landing = PRLanding(itemId: own.id, companyId: s.w.company.id, branch: "brahma/\(own.key)-own", pushedSHA: String(repeating: "a", count: 40),
                                prNumber: 3, prURL: "https://github.com/acme/app/pull/3", state: .checksFailed, lastError: "lint failed",
                                updatedAt: Date(), holdOrigin: .remote)
        let gate = PRModelTests.gate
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
        await w.model.refreshDisplayGates(force: true)
        let lines = try #require(await w.model.itemPRLines(itemKey: item.key))
        #expect(lines.heldComments.map(\.id) == [EntityID("\(item.id)-picked-up"), EntityID("\(item.id)-pr-3")])
        #expect(lines.heldComments.first?.note.text == "Issue comment held: issue #7 has more than 10 pages of comments")
        #expect(lines.heldComments.last?.note == .withheldLine, "a stored value is withheld")
        #expect(!lines.isEmpty)

        let owner = w.model.owner
        w.model.owner = nil
        #expect(await w.model.skipIssueComment(requestId: EntityID("\(item.id)-picked-up")) == false)
        #expect(w.model.errorMessage != nil)
        #expect(try w.store.issueComments(itemId: item.id).first { $0.kind == .pickedUp }?.state == .pending)
        w.model.owner = owner
        #expect(await w.model.skipIssueComment(requestId: EntityID("\(item.id)-picked-up")))
        #expect(try w.store.issueComments(itemId: item.id).first { $0.kind == .pickedUp }?.state == .skipped)
        #expect(try #require(await w.model.itemPRLines(itemKey: item.key)).heldComments.map(\.id) == [EntityID("\(item.id)-pr-3")])
    }
}
