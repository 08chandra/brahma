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
        #expect(w.model.boardColumns.flatMap(\.rows).first { $0.key == plain.key }?.external == true)

        // No owner principal: the values are not read, the title is withheld (fail closed).
        w.model.owner = nil
        #expect(await w.model.gatedItemTitle(itemKey: plain.key) == RefBodies.withheldLine)
    }
}
