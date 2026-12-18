import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan O Task O15 (spec §6.7, decision 9): the setup checklist, derived from the store on every read. Six stages, each
/// done or not by the table in §6.7; the first not done is next; a stage done out of order shows done.
@Suite(.scratch) struct SetupChecklistTests {
    struct Rig {
        let store: Store
        let c: Company
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        init(goal: String = "Build a habit app", agents: Int = 0) throws {
            store = try Store.inMemory()
            c = try store.createCompany(name: "Acme", goal: goal, workspacesRoot: try tempDir())
            let roles = ["ceo", "cto", "engineer", "engineer", "qa"]
            for i in 0..<agents { _ = try store.hire(companyId: c.id, name: "a\(i)", role: roles[i % roles.count], model: "sonnet") }
            // A new company already has its first commit; the rig starts without one so "Repo" has a not-done leg.
            let id = c.id
            try store.writer.write { db in try db.execute(sql: "UPDATE company SET mainCommit = NULL WHERE id = ?", arguments: [id]) }
        }

        func stages() throws -> [SetupStage] { try SetupChecklist.derive(store: store, companyId: c.id) }
        func stage(_ id: SetupStageID) throws -> SetupStage { try #require(try stages().first { $0.id == id }) }

        func exec(_ sql: String, _ args: StatementArguments = []) throws { try store.writer.write { db in try db.execute(sql: sql, arguments: args) } }

        @discardableResult
        func ask(_ kind: AskKind, by agent: Agent? = nil) throws -> Ask {
            let by = try agent ?? #require(try store.agents(companyId: c.id).first)
            return try store.propose(companyId: c.id, by: .agent(by.id), kind: kind, risk: .high, category: "general", title: "t",
                                     summary: "s", viaOwner: true, quotaExempt: .devHook)
        }

        func approve(_ ask: Ask) throws {
            try exec("UPDATE ask SET status = 'approved' WHERE id = ?", [ask.id])
        }

        func setMain() throws { try exec("UPDATE company SET mainCommit = 'abc123' WHERE id = ?", [c.id]) }
        func smoke(_ status: String) throws {
            try exec("INSERT INTO mainSmokeRun (id, companyId, \"commit\", status, reason, createdAt) VALUES (?, ?, ?, ?, 'merge', ?)",
                     [UUID().uuidString, c.id, UUID().uuidString, status, now])
        }
        func preview(everRan: Bool) throws {
            let setter = try #require(try store.agents(companyId: c.id).first)
            try exec("""
                INSERT INTO previewSurface (id, companyId, name, kind, position, setById, createdAt, updatedAt, everRan)
                VALUES (?, ?, ?, 'web', 0, ?, ?, ?, ?)
                """, [UUID().uuidString, c.id, "web-\(UUID().uuidString.prefix(6).lowercased())", setter.id, now, now, everRan])
        }
        @discardableResult
        func release(_ status: String) throws -> String {
            let id = UUID().uuidString
            try exec("""
                INSERT INTO release (id, companyId, number, version, status, provider, project, "commit", plan, commandsHash, rollbackPlan,
                                     proposedById, createdAt)
                VALUES (?, ?, (SELECT COALESCE(MAX(number), 0) + 1 FROM release), ?, ?, 'vercel', 'p', 'abc', '{}', 'h', '{}', 'x', ?)
                """, [id, c.id, id, status, now])
            return id
        }
        func everythingDone() throws {
            try approve(try ask(.prd))
            try setMain(); try smoke("passed"); try preview(everRan: true); try release("deployed")
        }
    }

    // MARK: One done leg and one not-done leg per stage

    @Test func goalStage() throws {
        let empty = try Rig(goal: "", agents: 9)
        #expect(try empty.stage(.goal).state == .next)
        #expect(try empty.stage(.goal).actor == .you)
        #expect(try empty.stage(.goal).action == .settings)
        let big = try Rig(agents: 9)
        #expect(try big.stage(.goal).state != .done, "a big company (over 8 agents) needs its PRD approved")
        let prd = try big.ask(.prd)
        #expect(try big.stage(.goal).actor == .yourApproval)
        #expect(try big.stage(.goal).action == .ask(prd.ref))
        try big.approve(prd)
        #expect(try big.stage(.goal).state == .done)
        let small = try Rig(agents: 1)
        #expect(try small.stage(.goal).state == .done, "a small company needs only the goal")
    }

    @Test func repoStage() throws {
        let r = try Rig(agents: 1)
        #expect(try r.stage(.repo).state != .done)
        #expect(try r.stage(.repo).actor == .agents)
        try r.setMain()
        #expect(try r.stage(.repo).state == .done)
    }

    @Test func teamStage() throws {
        let none = try Rig()
        #expect(try none.stage(.team).state != .done)
        #expect(try none.stage(.team).actor == .you)
        let r = try Rig(agents: 1)
        #expect(try r.stage(.team).state == .done)
        let staffing = try r.ask(.staffing)
        #expect(try r.stage(.team).state != .done, "a pending staffing ask holds the team")
        #expect(try r.stage(.team).actor == .yourApproval)
        #expect(try r.stage(.team).action == .ask(staffing.ref))
        try r.exec("UPDATE agent SET state = 'killed' WHERE companyId = ?", [r.c.id])
        try r.approve(staffing)
        #expect(try r.stage(.team).state != .done, "killed agents don't count")
    }

    @Test func firstCheckStage() throws {
        let r = try Rig(agents: 1)
        try r.smoke("failed")
        #expect(try r.stage(.firstCheck).state != .done)
        #expect(try r.stage(.firstCheck).actor == .agents)
        try r.smoke("passed")
        #expect(try r.stage(.firstCheck).state == .done)
        // A passed verification of a merged item also counts.
        let v = try Rig(agents: 1)
        let item = try v.store.createWorkItem(companyId: v.c.id, by: .owner, draft: WorkItemDraft(type: .task, title: "x"))
        try v.exec("""
            INSERT INTO verificationRun (id, companyId, itemId, checkRevision, "commit", command, timeoutSeconds, purpose, status, createdAt)
            VALUES (?, ?, ?, 1, 'abc', 'make test', 60, 'merge', 'passed', ?)
            """, [UUID().uuidString, v.c.id, item.id, v.now])
        #expect(try v.stage(.firstCheck).state != .done, "not merged yet")
        _ = try v.store.writer.write { db in
            try v.store.recordItemEvent(db: db, item: item, actor: "owner", kind: .merged, text: "merged", now: v.now)
        }
        #expect(try v.stage(.firstCheck).state == .done)
    }

    @Test func firstPreviewStage() throws {
        let r = try Rig(agents: 1)
        try r.preview(everRan: false)
        #expect(try r.stage(.firstPreview).state != .done)
        #expect(try r.stage(.firstPreview).action == .preview)
        try r.preview(everRan: true)
        #expect(try r.stage(.firstPreview).state == .done)
    }

    /// O19 final review: "First preview" reads the evidence a run already left, not only the new `everRan` flag (which the
    /// upgrade leaves 0 on every surface, and a preview running since then never set): the runner's activity line
    /// (`Preview <name> running at …`, a CLI surface's `ran at …`), or a state that is running or ran now. Lines that only name a
    /// preview (a failure, a restart, the owner's Simulator answer) are no evidence that one ran.
    @Test func firstPreviewReadsTheEvidenceARunLeft() throws {
        for evidence in ["running line", "ran line", "running state", "ran state"] {
            let r = try Rig(agents: 1)
            try r.preview(everRan: false)
            let surface = try #require(try r.store.previewSurfaces(companyId: r.c.id).first)
            let (id, name) = (surface.id, surface.name)
            func activity(_ text: String) throws {
                try r.exec("INSERT INTO activityEvent (companyId, kind, text, createdAt) VALUES (?, 'preview', ?, ?)", [r.c.id, text, r.now])
            }
            try activity("Preview \(name) failed at abc1234: exit 1 running at x")
            try activity("requested a restart of preview \(name)")
            try activity("owner allowed the iOS Simulator preview \(name) (A-1)")
            try activity("Preview other running at http://127.0.0.1:4100")   // no surface of this company by that name
            #expect(try r.stage(.firstPreview).state != .done, "\(evidence)")
            switch evidence {
            case "running line": try activity("Preview \(name) running at http://127.0.0.1:4100")
            case "ran line": try activity("Preview \(name) ran at abc1234")
            default:
                try r.exec("INSERT INTO previewState (surfaceId, companyId, status, updatedAt) VALUES (?, ?, ?, ?)",
                           [id, r.c.id, evidence == "running state" ? "running" : "ran", r.now])
            }
            #expect(try r.stage(.firstPreview).state == .done, "\(evidence)")
        }
    }

    @Test func firstDeployStage() throws {
        let r = try Rig(agents: 1)
        try r.release("failed")
        #expect(try r.stage(.firstDeploy).state != .done)
        #expect(try r.stage(.firstDeploy).actor == .you)
        try r.release("deployed")
        #expect(try r.stage(.firstDeploy).state == .done)
    }

    @Test func everRanSetOnFirstRunning() throws {
        let r = try Rig(agents: 1)
        try r.preview(everRan: false)
        let id = try #require(try r.store.previewSurfaces(companyId: r.c.id).first?.id)
        try r.store.updatePreviewState(surfaceId: id, now: r.now) { $0.status = .starting }
        #expect(try r.stage(.firstPreview).state != .done)
        try r.store.updatePreviewState(surfaceId: id, now: r.now) { $0.status = .running }
        try r.store.updatePreviewState(surfaceId: id, now: r.now) { $0.status = .stopped }
        #expect(try r.stage(.firstPreview).state == .done, "ever ran stays set after it stops")
    }

    // MARK: Order, actors, dismissal

    @Test func actorTags() throws {
        let r = try Rig(agents: 9)
        let prd = try r.ask(.prd)
        #expect(try r.stage(.goal).actor == .yourApproval)
        #expect(try r.stage(.goal).detail == "Approve \(prd.ref) (Idea / PRD)")
        let deploy = try r.ask(.deploy)
        #expect(try r.stage(.firstDeploy).actor == .yourApproval)
        #expect(try r.stage(.firstDeploy).action == .ask(deploy.ref))
        #expect(SetupActor.yourApproval.label == "Needs your approval")
    }

    @Test func outOfOrderShownHonestly() throws {
        let r = try Rig(agents: 1)
        try r.preview(everRan: true)
        let states = try r.stages().map(\.state)
        #expect(states[0] == .done, "small company with a goal")
        #expect(states[1] == .next, "repo: the first not done")
        #expect(states[2] == .done)
        #expect(states[3] == .later)
        #expect(states[4] == .done, "a later stage already done shows done")
        #expect(states[5] == .later)
        // A later stage waiting on the owner says so.
        let deploy = try r.ask(.deploy)
        #expect(try r.stage(.firstDeploy).state == .waiting("\(deploy.ref) needs your approval"))
    }

    @Test func dismissAndRestore() throws {
        let r = try Rig(agents: 1)
        #expect(try r.store.setupCard(companyId: r.c.id, now: r.now).visibility == .full)
        try r.store.dismissSetup(companyId: r.c.id, now: r.now, owner: .test)
        #expect(try r.store.setupCard(companyId: r.c.id, now: r.now).visibility == .hidden)
        try r.store.restoreSetup(companyId: r.c.id, owner: .test)
        #expect(try r.store.setupCard(companyId: r.c.id, now: r.now).visibility == .full)
    }

    @Test func completeLineThenHidden() throws {
        let r = try Rig(agents: 1)
        try r.everythingDone()
        #expect(try r.store.setupCard(companyId: r.c.id, now: r.now).visibility == .completeLine)
        #expect(try r.store.setupCard(companyId: r.c.id, now: r.now.addingTimeInterval(6 * 86_400)).visibility == .completeLine)
        #expect(try r.store.setupCard(companyId: r.c.id, now: r.now.addingTimeInterval(8 * 86_400)).visibility == .hidden)
    }

    // MARK: Round 2

    /// A refresh that changes nothing writes nothing; only the first complete read stamps `completedAt`.
    @Test func setupCardWritesOnlyOnChange() throws {
        let r = try Rig(agents: 1)
        func changes() throws -> Int { try r.store.writer.writeWithoutTransaction { db in db.totalChangesCount } }
        let before = try changes()
        _ = try r.store.setupCard(companyId: r.c.id, now: r.now)
        _ = try r.store.setupCard(companyId: r.c.id, now: r.now)
        #expect(try changes() == before, "a read of an unfinished checklist writes nothing")
        try r.everythingDone()
        let done = try changes()
        // One row written counts 2: the row and its change-topic counter (the `ct_setupDismissal_*` trigger, Plan P Task 5).
        let oneRow = 2
        _ = try r.store.setupCard(companyId: r.c.id, now: r.now)
        #expect(try changes() == done + oneRow, "the first complete read stamps once")
        _ = try r.store.setupCard(companyId: r.c.id, now: r.now)
        #expect(try changes() == done + oneRow)
        #expect(SetupChecklist.completeShownFor == 7 * 86_400)
    }

    /// "Show setup checklist" after the complete line expired shows the complete line again for its full span.
    @Test func restoreAfterTheCompleteLineExpired() throws {
        let r = try Rig(agents: 1)
        try r.everythingDone()
        _ = try r.store.setupCard(companyId: r.c.id, now: r.now)
        let later = r.now.addingTimeInterval(10 * 86_400)
        #expect(try r.store.setupCard(companyId: r.c.id, now: later).visibility == .hidden)
        try r.store.restoreSetup(companyId: r.c.id, owner: .test)
        #expect(try r.store.setupCard(companyId: r.c.id, now: later).visibility == .completeLine)
        #expect(try r.store.setupCard(companyId: r.c.id, now: later.addingTimeInterval(6 * 86_400)).visibility == .completeLine)
    }

    /// The first-check blocker is an owner-pending staffing or role ask, even when a lower-numbered one is internal.
    @Test func firstCheckBlockerSkipsInternalAsks() throws {
        let r = try Rig(agents: 1)
        let internalAsk = try r.ask(.role)
        try r.exec("UPDATE ask SET status = 'pendingInternal' WHERE id = ?", [internalAsk.id])
        let owners = try r.ask(.role)
        try r.exec("UPDATE ask SET status = 'pendingOwner' WHERE id = ?", [owners.id])
        let stage = try r.stage(.firstCheck)
        #expect(stage.actor == .yourApproval)
        #expect(stage.action == .ask(owners.ref))
    }

    @Test func derivedNotStored() throws {
        let r = try Rig(agents: 1)
        try r.everythingDone()
        #expect(try r.stages().allSatisfy { $0.state == .done })
        let tables = try r.store.writer.read { db in try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table'") }
        #expect(!tables.contains { $0.lowercased().contains("setupstage") || $0.lowercased().contains("checklist") })
        try r.exec("DELETE FROM release WHERE companyId = ?", [r.c.id])
        #expect(try r.stage(.firstDeploy).state == .next)
        // Undone after completing: the card comes back in full.
        _ = try r.store.setupCard(companyId: r.c.id, now: r.now)
        #expect(try r.store.setupCard(companyId: r.c.id, now: r.now.addingTimeInterval(30 * 86_400)).visibility == .full)
    }

    @Test func linesFormat() throws {
        let r = try Rig(agents: 1)
        let lines = SetupChecklist.lines(try r.stages())
        #expect(lines.count == 6)
        #expect(lines[0] == "[done]   Goal           You                  Goal set")
    }
}
