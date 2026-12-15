import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Final wave B4, item 6 (the ask-title display sweep; C5 re-review 3, Rulings 53-56): every owner and company surface shows an
/// ask's title as `Store.ownerShownTitle` builds it — one line, gated against the company's stored values as this process has
/// them loaded, `FileRequestCard.withheld` when it holds one, `Store.titleHeldText` while the values aren't loaded — never the
/// stored text. The ask here is filed before its value becomes a secret, so the stored title holds the value raw.
@Suite(.scratch) struct AskTitleSweepTests {
    /// A stored value (8+ characters; no provider key format) an agent put in a title.
    static let value = "zq8-plain-" + "token-77"
    static let utc = TimeZone(identifier: "UTC")!
    /// A fixed afternoon (16:00 UTC): outside any quiet hours, whatever the clock says.
    static let noon = Date(timeIntervalSince1970: 1_781_193_600)

    struct W {
        let store: Store
        let company: Company
        let eng: Agent
        let vault = MemoryVault()

        init() throws {
            store = try Store.inMemory()
            company = try store.createCompany(name: "Acme", goal: "Ship it", workspacesRoot: try tempDir())
            eng = try store.hire(companyId: company.id, name: "eng", role: "engineer", model: "sonnet")
        }

        /// An ask that waits for the owner, its title holding the value (filed while the value is no secret: stored raw).
        @discardableResult
        func ask(_ title: String = "Pay with \(AskTitleSweepTests.value) now", kind: AskKind = .other, risk: AskRisk = .high) throws -> Ask {
            try store.propose(companyId: company.id, by: .agent(eng.id), kind: kind, risk: risk, category: kind == .other ? "general" : nil,
                              title: title, summary: "why", payload: nil, viaOwner: true, quotaExempt: .devHook)
        }

        /// Stores the value and loads it into the redactor (the copy every gate in this process checks against).
        func storeSecret(reload: Bool = true) throws {
            try store.setSecret(companyId: company.id, name: "PAY_TOKEN", value: AskTitleSweepTests.value, isTest: false, vault: vault)
            if reload { _ = try store.reloadRedactorIfNeeded(vault: vault) }
        }

        func approvalLines() throws -> [String] {
            try store.writer.read { db in
                try ActivityEvent.filter(Column("kind") == ActivityKind.approval.rawValue).order(Column("id")).fetchAll(db).map(\.text)
            }
        }
    }

    @Test func desktopBannerAndPushPlanShowTheGatedTitle() throws {
        let w = try W()
        let hot = try w.ask()
        let clean = try w.ask("Pick a name")
        try w.storeSecret()
        let due = try w.store.dueAskNotices()
        #expect(due.count == 2)
        #expect(due.first { $0.ask.id == hot.id }?.ask.title == FileRequestCard.withheld)
        #expect(due.first { $0.ask.id == clean.id }?.ask.title == "Pick a name")
        let plan = NoticeDelivery.plan(dueAsks: due, notices: [], prefs: .defaults, now: Self.noon, tz: Self.utc)
        let bodies = plan.post.map(\.body)
        #expect(bodies.contains(FileRequestCard.withheld) && bodies.contains("Pick a name"), "\(bodies)")
        #expect(!bodies.joined().contains(Self.value))
        // The phone plan (titles mode) is built from the same gated titles.
        try w.store.setPush(provider: .ntfy, topic: "long-random-topic-9f3a")
        var prefs = try w.store.ownerPrefs()
        prefs.pushDetail = .titles
        let pushes = NoticeDelivery.pushPlan(dueAsks: try w.store.dueAskNotices(forPush: true), notices: [], prefs: prefs, now: Self.noon, tz: Self.utc)
        let pushed = pushes.map { $0.title + " " + $0.body }.joined(separator: "\n")
        #expect(pushed.contains(FileRequestCard.withheld) && !pushed.contains(Self.value), Comment(rawValue: pushed))
    }

    @Test func titlesAreHeldWhileTheSecretsAreNotLoaded() throws {
        let w = try W()
        try w.ask()
        try w.storeSecret(reload: false)     // the redactor's copy is stale: the values can't be checked
        let due = try w.store.dueAskNotices()
        #expect(due.map(\.ask.title) == [Store.titleHeldText])
        try #require(due.count > 0)
        #expect(try w.store.ownerShownTitles(companyId: w.company.id, asks: [due[0].ask]).values.first == Store.titleHeldText)
        _ = try w.store.reloadRedactorIfNeeded(vault: w.vault)
        #expect(try w.store.dueAskNotices().map(\.ask.title) == [FileRequestCard.withheld])
    }

    @Test func fyiLineShowsTheGatedTitle() throws {
        let w = try W()
        let ceo = try w.store.hire(companyId: w.company.id, name: "ceo", role: "ceo", model: "sonnet")
        try w.store.setAutonomy(companyId: w.company.id, .auto, owner: .test)
        let ask = try w.store.propose(companyId: w.company.id, by: .agent(w.eng.id), kind: .other, risk: .low, category: "general",
                                      title: "Rename to \(Self.value)", summary: "tidy")
        try w.storeSecret()
        let decided = try w.store.internalDecide(askId: ask.id, by: .agent(ceo.id), approve: true, note: "fine")
        #expect(decided.fyi && decided.status == .approved)
        let fyi = try #require(try w.approvalLines().last { $0.hasPrefix("FYI:") })
        #expect(fyi.hasSuffix(FileRequestCard.withheld) && !fyi.contains(Self.value), Comment(rawValue: fyi))
    }

    @Test func digestNeedsYouShowsTheGatedTitle() throws {
        let w = try W()
        try w.ask()
        try w.ask("Pick a *name*")
        try w.storeSecret()
        let now = Date()
        let digest = try DigestBuilder.build(store: w.store, companyId: w.company.id, since: now.addingTimeInterval(-86_400), now: now, tz: Self.utc)
        let lines = digest.needsYou.flatMap(\.lines)
        // The withheld marker is written in the digest's escaped form, as every title is (the line is gated after the escape).
        #expect(lines.contains { $0.contains(MarkdownEscape.inline(FileRequestCard.withheld)) }, "\(lines)")
        #expect(lines.contains { $0.contains("Pick a \\*name\\*") }, "the clean title is still escaped: \(lines)")
        #expect(!lines.joined().contains(Self.value))
    }

    @Test func humanTaskEventLinesShowTheGatedTitle() throws {
        let w = try W()
        let item = try w.store.createWorkItem(companyId: w.company.id, by: .owner, draft: WorkItemDraft(
            type: .task, title: "Take payments", checkSpec: CheckSpec(command: "true", paths: ["src"]), ownerId: w.eng.id, status: .ready))
        _ = try w.store.claimLease(itemId: item.id, agentId: w.eng.id)
        let tools = CompanyTools(store: w.store, companyId: w.company.id, agentId: w.eng.id)
        _ = try tools.call(name: "request_human_task", arguments: ["title": .string("Connect \(Self.value) analytics"), "reason": .string("metrics"),
                                                                    "item": .string(item.key.lowercased())]).text
        let ask = try #require(try w.store.asks(companyId: w.company.id).first { $0.kind == .humanTask })
        try w.storeSecret()
        _ = try w.store.declineHumanTask(companyId: w.company.id, askId: ask.id, note: "not now", owner: .test)
        let events = try w.store.writer.read { db in try WorkItemEvent.filter(Column("itemId") == item.id).order(Column("id")).fetchAll(db) }
        let declined = try #require(events.last { $0.kind == .humanTaskDeclined })
        #expect(declined.text == "\(ask.ref) declined by the owner: \(FileRequestCard.withheld) — not now", Comment(rawValue: declined.text))
    }

    /// The decisions page (company-visible, exportable): a recorded decision's agent-written line is gated against the stored
    /// values when the page is built, not only redacted when it was recorded. (An agent's ask never reaches this page — its
    /// memory scope names its parties only — but the row it would make is built the same way.)
    @Test func handbookDecisionsShowTheGatedTitle() throws {
        let w = try W()
        try w.store.recordMechanicalDecision(companyId: w.company.id, by: .agent(w.eng.id), kind: .other, category: "tooling",
                                             title: "Rotate \(Self.value) weekly", summary: "s", now: Self.noon)
        try w.store.recordMechanicalDecision(companyId: w.company.id, by: .agent(w.eng.id), kind: .other, category: "tooling",
                                             title: "Ship *it* [now]", summary: "s", now: Self.noon.addingTimeInterval(60))
        let before = try AutoPages.render(.decisionLog, store: w.store, companyId: w.company.id, now: Self.noon, tz: Self.utc)
        #expect(before.contains("Rotate \(Self.value) weekly"), Comment(rawValue: before))
        try w.storeSecret()
        let page = try AutoPages.render(.decisionLog, store: w.store, companyId: w.company.id, now: Self.noon, tz: Self.utc)
        let withheld = MarkdownEscape.inline(FileRequestCard.withheld)
        #expect(page.contains("recorded · @eng — \(withheld)") && !page.contains(Self.value), Comment(rawValue: page))
        // The clean line is still written in the page's escaped form.
        #expect(page.contains("Ship \\*it\\* \\[now\\]"), Comment(rawValue: page))
        try w.store.refreshAutoPages(companyId: w.company.id)
        let stored = try #require(try w.store.writer.read { db in try Store.kbPage(db: db, companyId: w.company.id, path: AutoPageKind.decisionLog.rawValue) })
        #expect(!stored.body.contains(Self.value) && stored.body.contains(withheld))
        // (An ask's row is built through `Store.ownerShownLine` with the page's escape: `ownerShownLineGatesTheAssembledLine`.)
    }

    @Test func ownerShownLineGatesTheAssembledLine() throws {
        let w = try W()
        // A transform after the title (a markdown escape here) can't bring a value back: the whole line is checked again.
        let ask = try w.ask("x")
        let known = [(name: "K", value: "sekret-value-9")]
        let line = Store.ownerShownLine(ask, knownValues: known) { "\(ask.ref) \($0) sekret-value-9" }
        #expect(line == "\(ask.ref) \(FileRequestCard.withheld) sekret-value-9")
        #expect(Store.ownerShownLine(ask, knownValues: nil) { "<\($0)>" } == "<\(Store.titleHeldText)>")
        #expect(Store.ownerShownLine(ask, knownValues: known) { "<\($0)>" } == "<x>")
    }
}
