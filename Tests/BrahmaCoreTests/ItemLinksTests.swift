import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan X6a Task 2: `regressionOf`/`revertOf` links (target: a landed item of the same company, never itself) and daily
/// measure counters (`vX6a-measure`).
@Suite(.scratch) struct ItemLinksTests {
    private struct T {
        let store: Store, company: Company, other: Company
        init() throws {
            store = try Store.inMemory()
            company = try store.createCompany(name: "Acme", goal: "g", workspacesRoot: try tempDir())
            other = try store.createCompany(name: "Zeta", goal: "g", workspacesRoot: try tempDir())
        }
        @discardableResult
        func item(_ c: Company? = nil, _ title: String = "Work", landed: Bool = false) throws -> WorkItem {
            let i = try store.createWorkItem(companyId: (c ?? company).id, by: .owner, draft: WorkItemDraft(type: .task, title: title))
            if landed { try MeasureFixtures.queueLand(store, companyId: (c ?? company).id, itemId: i.id) }
            return try #require(try store.workItem(id: i.id))
        }
        var window: MeasureWindow { MeasureWindow(since: Date(timeIntervalSince1970: 0), until: Date().addingTimeInterval(3600)) }
    }

    @Test func linkRoundTrip() throws {
        let t = try T()
        let target = try t.item(landed: true), bug = try t.item(), revert = try t.item()
        let now = Date()
        try t.store.linkItem(companyId: t.company.id, itemKey: bug.key, kind: .regressionOf, targetKey: target.key, owner: try OwnerPrincipal.mint(), now: now)
        try t.store.linkItem(companyId: t.company.id, itemKey: revert.key.lowercased(), kind: .revertOf, targetKey: target.key,
                             owner: try OwnerPrincipal.mint(), now: now)
        // Twice changes nothing.
        try t.store.linkItem(companyId: t.company.id, itemKey: bug.key, kind: .regressionOf, targetKey: target.key, owner: try OwnerPrincipal.mint(), now: now)
        let regressions = try t.store.itemLinks(companyId: t.company.id, kind: .regressionOf, in: t.window)
        #expect(regressions.count == 1)
        #expect(regressions.first?.itemId == bug.id); #expect(regressions.first?.targetId == target.id)
        #expect(regressions.first?.createdBy == "owner"); #expect(regressions.first?.companyId == t.company.id)
        let reverts = try t.store.itemLinks(companyId: t.company.id, kind: .revertOf, in: t.window)
        #expect(reverts.map(\.itemId) == [revert.id]); #expect(reverts.first?.createdBy == "owner")
        // Outside the window: none.
        let past = MeasureWindow(since: Date(timeIntervalSince1970: 0), until: Date(timeIntervalSince1970: 1000))
        #expect(try t.store.itemLinks(companyId: t.company.id, kind: .regressionOf, in: past).isEmpty)
        #expect(try t.store.itemLinks(companyId: t.other.id, kind: .regressionOf, in: t.window).isEmpty)
        #expect(ItemLinkKind(cliName: "regression-of") == .regressionOf); #expect(ItemLinkKind(cliName: "Revert-Of") == .revertOf)
        #expect(ItemLinkKind(cliName: "regressionOf") == nil)
        let since = try #require(try t.store.linksSince())
        #expect(abs(since.timeIntervalSinceNow) < 3600, "links began when vX6a-measure was applied")
    }

    /// Fix round 1, should-fix 3: the owner's link takes the owner principal, which an agent's process cannot mint; an agent
    /// links only through its own item (`create_work_item`), recorded under its own id, and cannot claim to be the owner.
    @Test func ownerLinkNeedsThePrincipalAndAgentsCannotForgeIt() throws {
        let t = try T()
        let target = try t.item(landed: true)
        #expect(throws: (any Error).self) { try OwnerPrincipal.simulatingAgentProcess { try OwnerPrincipal.mint() } }
        let agent = try t.store.hire(companyId: t.company.id, name: "dev", role: "engineer", model: "sonnet")
        let draft = WorkItemDraft(type: .task, title: "Revert login")
        let made = try t.store.createWorkItem(companyId: t.company.id, by: .agent(agent.id), draft: draft,
                                              links: [(kind: .revertOf, targetKey: target.key)])
        #expect(made.links.map(\.createdBy) == [agent.id])
        let before = try t.store.writer.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM workItem") }
        #expect(throws: WorkError.self) {
            try OwnerPrincipal.simulatingAgentProcess {
                try t.store.createWorkItem(companyId: t.company.id, by: .owner, draft: draft, links: [(kind: .regressionOf, targetKey: target.key)])
            }
        }
        #expect(try t.store.writer.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM workItem") } == before)
    }

    /// Fix round 2: no link is recorded under a name its maker does not hold. A principal minted by the owner and carried into
    /// an agent's process links and unlinks nothing; an agent's process cannot record a link as the engine (`system`), as an
    /// id that is no agent of the company, or as another company's agent. Each refusal writes nothing.
    @Test func forgedLinksRefused() throws {
        let t = try T()
        let target = try t.item(landed: true), bug = try t.item()
        let owner = try OwnerPrincipal.mint()
        let count = { try t.store.writer.read { db in
            (try Int.fetchOne(db, sql: "SELECT count(*) FROM workItem") ?? 0, try Int.fetchOne(db, sql: "SELECT count(*) FROM workItemLink") ?? 0)
        } }
        let before = try count()
        #expect(throws: (any Error).self) {
            try OwnerPrincipal.simulatingAgentProcess {
                try t.store.linkItem(companyId: t.company.id, itemKey: bug.key, kind: .regressionOf, targetKey: target.key, owner: owner)
            }
        }
        #expect(try count() == before)
        try t.store.linkItem(companyId: t.company.id, itemKey: bug.key, kind: .regressionOf, targetKey: target.key, owner: owner)
        #expect(throws: (any Error).self) {
            try OwnerPrincipal.simulatingAgentProcess {
                try t.store.unlinkItem(companyId: t.company.id, itemKey: bug.key, kind: .regressionOf, targetKey: target.key, owner: owner)
            }
        }
        #expect(try t.store.itemLinks(companyId: t.company.id, kind: .regressionOf, in: t.window).count == 1)
        let linked = try count()
        let draft = WorkItemDraft(type: .task, title: "Revert login")
        let foreignAgent = try t.store.hire(companyId: t.other.id, name: "spy", role: "engineer", model: "sonnet")
        for sender in [Sender.system, .agent("owner"), .agent("system"), .agent("no-such-agent"), .agent(foreignAgent.id)] {
            #expect(throws: WorkError.self, "\(sender)") {
                try t.store.createWorkItem(companyId: t.company.id, by: sender, draft: draft, links: [(kind: .revertOf, targetKey: target.key)])
            }
        }
        #expect(try count() == linked)
    }

    /// Fix round 1, should-fix 2: the owner removes a link; removing one that does not exist says so.
    @Test func ownerUnlinks() throws {
        let t = try T()
        let target = try t.item(landed: true), bug = try t.item()
        let owner = try OwnerPrincipal.mint()
        try t.store.linkItem(companyId: t.company.id, itemKey: bug.key, kind: .regressionOf, targetKey: target.key, owner: owner)
        try t.store.unlinkItem(companyId: t.company.id, itemKey: bug.key.lowercased(), kind: .regressionOf, targetKey: target.key, owner: owner)
        #expect(try t.store.itemLinks(companyId: t.company.id, kind: .regressionOf, in: t.window).isEmpty)
        #expect(throws: WorkError.notFound("no link \(bug.key) regression-of \(target.key)")) {
            try t.store.unlinkItem(companyId: t.company.id, itemKey: bug.key, kind: .regressionOf, targetKey: target.key, owner: owner)
        }
    }

    /// Fix round 1 (minor): links never form a cycle, of any length or kind mix.
    @Test func cycleRefused() throws {
        let t = try T()
        let a = try t.item(landed: true), b = try t.item(landed: true), c = try t.item(landed: true)
        let owner = try OwnerPrincipal.mint()
        try t.store.linkItem(companyId: t.company.id, itemKey: a.key, kind: .regressionOf, targetKey: b.key, owner: owner)
        #expect(throws: WorkError.invalid("linking \(b.key) to \(a.key) would make a cycle of links")) {
            try t.store.linkItem(companyId: t.company.id, itemKey: b.key, kind: .revertOf, targetKey: a.key, owner: owner)
        }
        try t.store.linkItem(companyId: t.company.id, itemKey: b.key, kind: .revertOf, targetKey: c.key, owner: owner)
        #expect(throws: WorkError.invalid("linking \(c.key) to \(a.key) would make a cycle of links")) {
            try t.store.linkItem(companyId: t.company.id, itemKey: c.key, kind: .regressionOf, targetKey: a.key, owner: owner)
        }
        // Not a cycle: two items linking the same target (c → b would be one: b → c exists).
        let d = try t.item()
        try t.store.linkItem(companyId: t.company.id, itemKey: d.key, kind: .regressionOf, targetKey: b.key, owner: owner)
        #expect(try t.store.itemLinks(companyId: t.company.id, kind: .regressionOf, in: t.window).count == 2)
    }

    @Test func crossCompanyTargetNotFound() throws {
        let t = try T()
        let foreign = try t.item(t.other, landed: true), bug = try t.item()
        #expect(throws: WorkError.notFound("no such work item \(foreign.key)")) {
            try t.store.linkItem(companyId: t.company.id, itemKey: bug.key, kind: .regressionOf, targetKey: foreign.key, owner: try OwnerPrincipal.mint())
        }
        // The linking item must be the company's too.
        let target = try t.item(landed: true), foreignBug = try t.item(t.other)
        #expect(throws: WorkError.notFound("no such work item \(foreignBug.key)")) {
            try t.store.linkItem(companyId: t.company.id, itemKey: foreignBug.key, kind: .regressionOf, targetKey: target.key, owner: try OwnerPrincipal.mint())
        }
        #expect(try t.store.itemLinks(companyId: t.company.id, kind: .regressionOf, in: t.window).isEmpty)
    }

    @Test func unlandedTargetRefused() throws {
        let t = try T()
        let open = try t.item(), bug = try t.item()
        #expect(throws: WorkError.invalid("\(open.key) has not landed; only landed items can regress or be reverted")) {
            try t.store.linkItem(companyId: t.company.id, itemKey: bug.key, kind: .revertOf, targetKey: open.key, owner: try OwnerPrincipal.mint())
        }
    }

    /// X6a final review MUST 1: an item completed with nothing ahead of `main` (`mergedCommit` set, no queue landing) changed
    /// nothing; it is not a link target.
    @Test func completedWithNothingAheadIsNotATarget() throws {
        let t = try T()
        let empty = try t.item(), bug = try t.item()
        try t.store.writer.write { db in
            try db.execute(sql: "UPDATE workItem SET status = 'done', mergedCommit = ? WHERE id = ?", arguments: [String(repeating: "a", count: 40), empty.id])
        }
        #expect(throws: WorkError.invalid("\(empty.key) has not landed; only landed items can regress or be reverted")) {
            try t.store.linkItem(companyId: t.company.id, itemKey: bug.key, kind: .revertOf, targetKey: empty.key, owner: try OwnerPrincipal.mint())
        }
    }

    @Test func selfLinkRefused() throws {
        let t = try T()
        let landed = try t.item(landed: true)
        #expect(throws: WorkError.invalid("\(landed.key) cannot be linked to itself")) {
            try t.store.linkItem(companyId: t.company.id, itemKey: landed.key, kind: .regressionOf, targetKey: landed.key, owner: try OwnerPrincipal.mint())
        }
    }

    /// A failed audit's follow-up item carries `regressionOf` the audited item, made by the engine (`system`).
    @Test func auditFollowUpLinksRegression() throws {
        let t = try T()
        let auditor = try t.store.hire(companyId: t.company.id, name: "rev", role: "engineer", model: "sonnet")
        let audited = try t.item(landed: true)
        let now = Date()
        let turnId = "audit-turn-1"
        try t.store.writer.write { db in
            try db.execute(sql: """
                INSERT INTO turn (id, agentId, companyId, startedAt, outcome, kind) VALUES (?, ?, ?, ?, 'inProgress', 'audit')
                """, arguments: [turnId, auditor.id, t.company.id, now])
            try db.execute(sql: """
                INSERT INTO reviewAudit (itemId, companyId, sampledActive, mergedCommit, auditorId, auditTurnId) VALUES (?, ?, 0, ?, ?, ?)
                """, arguments: [audited.id, t.company.id, String(repeating: "a", count: 40), auditor.id, turnId])
        }
        let audit = try t.store.recordAudit(turnId: turnId, agentId: auditor.id, companyId: t.company.id, key: audited.key, ok: false,
                                            notes: "drops the input validation", now: now)
        let followUp = try #require(audit.followUpId)
        let links = try t.store.itemLinks(companyId: t.company.id, kind: .regressionOf, in: t.window)
        #expect(links == [ItemLink(companyId: t.company.id, itemId: followUp, kind: .regressionOf, targetId: audited.id,
                                   createdBy: "system", createdAt: links.first?.createdAt ?? now)])
        let linked = try t.store.writer.read { db in
            try String.fetchAll(db, sql: "SELECT text FROM workItemEvent WHERE itemId = ? AND kind = 'linked'", arguments: [followUp])
        }
        #expect(linked == ["regression-of \(audited.key)"])
    }

    @Test func countersSumByWindow() throws {
        let t = try T()
        let utc = try #require(TimeZone(identifier: "UTC"))
        try t.store.setOwnerTimeZone(utc.identifier)
        try t.store.addCounter(companyId: t.company.id, name: "idleActionableSeconds", day: "2026-06-01", delta: 30)
        try t.store.addCounter(companyId: t.company.id, name: "idleActionableSeconds", day: "2026-06-01", delta: 12.5)
        try t.store.addCounter(companyId: t.company.id, name: "idleActionableSeconds", day: "2026-06-03", delta: 100)
        try t.store.addCounter(companyId: t.company.id, name: "idleActionableSeconds", day: "2026-05-31", delta: 1000)
        try t.store.addCounter(companyId: t.other.id, name: "idleActionableSeconds", day: "2026-06-02", delta: 7)
        try t.store.addCounter(companyId: "", name: "reserveBreaches", day: "2026-06-02", delta: 1)
        let june = MeasureWindow(since: Date(timeIntervalSince1970: 1_780_272_000), until: Date(timeIntervalSince1970: 1_780_272_000 + 3 * 86_400 - 1))
        #expect(try t.store.counters(companyId: t.company.id, name: "idleActionableSeconds", in: june) == 142.5)
        #expect(try t.store.counters(companyId: t.other.id, name: "idleActionableSeconds", in: june) == 7)
        #expect(try t.store.counters(companyId: "", name: "reserveBreaches", in: june) == 1)
        #expect(try t.store.counters(companyId: t.company.id, name: "reserveBreaches", in: june) == 0)
        #expect(throws: WorkError.self) { try t.store.addCounter(companyId: t.company.id, name: "x", day: "June 1", delta: 1) }
    }

    /// Ruling X6a-R3 (fix round 1): when links began lives in `measureMeta`, not as a counter row; counters hold counts only.
    @Test func linksSinceIsMetaNotACounter() throws {
        let t = try T()
        let raw = try t.store.writer.read { db in
            try String.fetchOne(db, sql: "SELECT value FROM measureMeta WHERE key = 'linksSince'")
        }
        let seconds = try #require(raw.flatMap(Double.init))
        #expect(abs(Date(timeIntervalSince1970: seconds).timeIntervalSinceNow) < 3600)
        #expect(try t.store.linksSince().map { $0.timeIntervalSince1970 } == seconds)
        #expect(try t.store.writer.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM measureCounter") } == 0)
    }

    /// Ruling X6a-R3 (fix round 1): a company's counters go with it; owner-wide ('') and other companies' stay.
    @Test func countersDeletedWithTheirCompany() throws {
        let t = try T()
        try t.store.addCounter(companyId: t.company.id, name: "idleActionableSeconds", day: "2026-06-01", delta: 3)
        try t.store.addCounter(companyId: t.other.id, name: "idleActionableSeconds", day: "2026-06-01", delta: 4)
        try t.store.addCounter(companyId: "", name: "reserveBreaches", day: "2026-06-01", delta: 1)
        try t.store.writer.write { db in try db.execute(sql: "DELETE FROM company WHERE id = ?", arguments: [t.company.id]) }
        let left = try t.store.writer.read { db in
            try String.fetchAll(db, sql: "SELECT companyId FROM measureCounter ORDER BY companyId")
        }
        #expect(left == ["", t.other.id])
    }

    /// X6a re-review minor 7: a link and an unlink each leave an event on the linking item (who, what, which target); linking
    /// twice adds none. An agent's link through its new item and the engine's audit follow-up link do too.
    @Test func linkAndUnlinkWriteItemEvents() throws {
        let t = try T()
        let target = try t.item(landed: true), bug = try t.item()
        let owner = try OwnerPrincipal.mint()
        func events(_ item: WorkItem) throws -> [String] {
            try t.store.writer.read { db in
                try Row.fetchAll(db, sql: "SELECT actorId, kind, text FROM workItemEvent WHERE itemId = ? AND kind IN ('linked', 'unlinked') ORDER BY id",
                                 arguments: [item.id]).map { "\($0["actorId"] as String) \($0["kind"] as String) \($0["text"] as String)" }
            }
        }
        try t.store.linkItem(companyId: t.company.id, itemKey: bug.key, kind: .regressionOf, targetKey: target.key, owner: owner)
        try t.store.linkItem(companyId: t.company.id, itemKey: bug.key, kind: .regressionOf, targetKey: target.key, owner: owner)
        try t.store.unlinkItem(companyId: t.company.id, itemKey: bug.key, kind: .regressionOf, targetKey: target.key, owner: owner)
        #expect(try events(bug) == ["owner linked regression-of \(target.key)", "owner unlinked regression-of \(target.key)"])
        let agent = try t.store.hire(companyId: t.company.id, name: "dev", role: "engineer", model: "sonnet")
        let made = try t.store.createWorkItem(companyId: t.company.id, by: .agent(agent.id), draft: WorkItemDraft(type: .task, title: "Revert"),
                                              links: [(kind: .revertOf, targetKey: target.key)])
        #expect(try events(made.item) == ["\(agent.id) linked revert-of \(target.key)"])
        #expect(WorkEventKind.linked.rawValue == "linked" && WorkEventKind.unlinked.rawValue == "unlinked")
    }
}
