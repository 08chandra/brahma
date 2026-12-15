import Foundation
import Testing
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan O Task O1 (review item 3): `ask.taintedOrigin` is set when the ask is filed, from the requester's session taint and
/// the ask's item at that moment, on every filing path, and a later change of either never rewrites it.
@Suite(.scratch) struct AskTaintedOriginTests {
    struct Rig {
        let store: Store, company: Company, eng: Agent, cto: Agent
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        init() throws {
            store = try Store.inMemory()
            company = try store.createCompany(name: "Acme", goal: "g", workspacesRoot: try tempDir())
            eng = try store.hire(companyId: company.id, name: "eng-1", role: "engineer", model: "sonnet")
            cto = try store.hire(companyId: company.id, name: "cto", role: "cto", model: "sonnet")
        }
        func propose(_ by: Agent, itemId: String? = nil, kind: AskKind = .other) throws -> Ask {
            try store.propose(companyId: company.id, by: .agent(by.id), kind: kind, category: kind == .other ? "general" : nil,
                              title: "T", summary: "why", itemId: itemId, quotaExempt: .devHook, now: now)
        }
        func fresh(_ a: Ask) throws -> Ask { try #require(try store.ask(id: a.id)) }
        func item(tainted: Bool) throws -> WorkItem {
            let i = try store.createWorkItem(companyId: company.id, by: .owner, draft: WorkItemDraft(type: .task, title: "Item"), now: now)
            if tainted { try store.writer.write { db in try db.execute(sql: "UPDATE workItem SET taintedOrigin = 1 WHERE id = ?", arguments: [i.id]) } }
            return i
        }
    }

    @Test func proposeFromCleanSessionIsUntainted() throws {
        let r = try Rig()
        #expect(try r.fresh(try r.propose(r.eng)).taintedOrigin == false)
    }

    @Test func proposeFromTaintedSessionIsTainted() throws {
        let r = try Rig()
        try r.store.markTainted(agentId: r.eng.id, source: "WebFetch")
        #expect(try r.fresh(try r.propose(r.eng)).taintedOrigin)
    }

    @Test func taintedItemTaintsTheAsk() throws {
        let r = try Rig()
        let item = try r.item(tainted: true)
        #expect(try r.fresh(try r.propose(r.eng, itemId: item.id)).taintedOrigin)
        let clean = try r.item(tainted: false)
        #expect(try r.fresh(try r.propose(r.eng, itemId: clean.id)).taintedOrigin == false)
    }

    @Test func requestFromOwnerSetsIt() throws {
        let r = try Rig()
        let clean = try r.store.requestFromOwner(companyId: r.company.id, by: .agent(r.cto.id), title: "Q", question: "which?",
                                                 quotaExempt: .devHook, now: r.now)
        #expect(try r.fresh(clean).taintedOrigin == false)
        try r.store.markTainted(agentId: r.cto.id, source: "WebFetch")
        let dirty = try r.store.requestFromOwner(companyId: r.company.id, by: .agent(r.cto.id), title: "Q2", question: "which?",
                                                 quotaExempt: .devHook, now: r.now)
        #expect(try r.fresh(dirty).taintedOrigin)
    }

    @Test func failurePathBoostAndAccessSetIt() throws {
        let r = try Rig()
        let item = try r.item(tainted: true)
        let boost = try r.store.fileFailurePathBoost(companyId: r.company.id, itemId: item.id, reason: "failed 3 times", now: r.now)
        #expect(try r.fresh(boost).taintedOrigin)
        try r.store.markTainted(agentId: r.eng.id, source: "WebFetch")
        let access = try r.store.requestAccess(companyId: r.company.id, agentId: r.eng.id, kind: .webDomain, value: "docs.example.com",
                                               reason: "docs", now: r.now)
        let ask = try #require(try r.store.asks(companyId: r.company.id).first { $0.kind == .grant })
        _ = access
        #expect(ask.taintedOrigin)
    }

    @Test func engineAlertIsUntainted() throws {
        let r = try Rig()
        try EngineAlerts.raise(store: r.store, text: "an engine alert", now: r.now, reason: "test", scope: .company(r.company.id))
        let alert = try #require(try r.store.asks(companyId: r.company.id).first { $0.kind == .engineAlert })
        #expect(alert.taintedOrigin == false)
    }

    /// The column is the taint at filing: a later change of the requester's or the item's taint does not rewrite it.
    @Test func laterTaintDoesNotChangeTheColumn() throws {
        let r = try Rig()
        let clean = try r.propose(r.eng)
        try r.store.markTainted(agentId: r.eng.id, source: "WebFetch")
        #expect(try r.fresh(clean).taintedOrigin == false)
        let dirty = try r.propose(r.eng)
        #expect(try r.fresh(dirty).taintedOrigin)
        try r.store.writer.write { db in try db.execute(sql: "UPDATE agent SET sessionTainted = 0, taintSources = '' WHERE id = ?", arguments: [r.eng.id]) }
        #expect(try r.fresh(dirty).taintedOrigin)
    }
}
