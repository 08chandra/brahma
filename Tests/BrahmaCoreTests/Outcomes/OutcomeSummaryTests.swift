import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan O Task O17 (spec §6.8, decision 12): the Results numbers, from local tables only.
@Suite(.scratch) struct OutcomeSummaryTests {
    struct Rig {
        let store: Store
        let c: Company
        /// Friday 2027-01-15 08:00 UTC.
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let tz = TimeZone(identifier: "UTC")!

        init() throws {
            store = try Store.inMemory()
            c = try store.createCompany(name: "Acme", goal: "Build a habit app", workspacesRoot: try tempDir())
        }

        func exec(_ sql: String, _ args: StatementArguments = []) throws { try store.writer.write { db in try db.execute(sql: sql, arguments: args) } }

        @discardableResult
        func done(_ title: String, at: Date, tainted: Bool = false) throws -> WorkItem {
            let i = try store.createWorkItem(companyId: c.id, by: .owner, draft: WorkItemDraft(type: .task, title: title))
            try exec("UPDATE workItem SET status = 'done', doneAt = ?, taintedOrigin = ? WHERE id = ?", [at, tainted, i.id])
            return i
        }

        func release(project: String, version: String, status: String, deployedAt: Date?, commit: String = "abc",
                     rolledBackAt: Date? = nil) throws {
            try exec("""
                INSERT INTO release (id, companyId, number, version, status, provider, project, "commit", plan, commandsHash, rollbackPlan,
                                     proposedById, createdAt, deployedAt, rolledBackAt, productionURL, smokeStatus)
                VALUES (?, ?, (SELECT COALESCE(MAX(number), 0) + 1 FROM release), ?, ?, 'vercel', ?, ?, '{}', 'h', '{}', 'x', ?, ?, ?,
                        'https://example.test', 'passed')
                """, [UUID().uuidString, c.id, version, status, project, commit, now, deployedAt, rolledBackAt])
        }

        func smoke(_ commit: String, _ status: String, at: Date) throws {
            try exec("INSERT INTO mainSmokeRun (id, companyId, \"commit\", status, reason, createdAt) VALUES (?, ?, ?, ?, 'merge', ?)",
                     [UUID().uuidString, c.id, commit, status, at])
        }

        func summary(at: Date? = nil) throws -> OutcomeSummary {
            try OutcomeSummary.compute(store: store, companyId: c.id, now: at ?? now, tz: tz)
        }
    }

    @Test func shippedMatchesFactsShipped() throws {
        let r = try Rig()
        let week = DigestBuilder.weekStart(now: r.now, tz: r.tz)
        try r.done("before the week", at: week.addingTimeInterval(-60))
        let a = try r.done("first", at: week.addingTimeInterval(3600))
        let b = try r.done("second", at: week.addingTimeInterval(7200), tainted: true)
        try r.release(project: "web", version: "1.0", status: "deployed", deployedAt: week.addingTimeInterval(100))
        let s = try r.summary()
        #expect(s.shipped.weekStart == week)
        #expect(s.shipped.items == 2 && s.shipped.releases == 1)
        #expect(s.shipped.newest.map(\.key) == [b.key, a.key])
        #expect(s.shipped.newest.first?.title == "(untrusted)")
        // FactsResolver's "this week" window shows the same items.
        let answer = try #require(try FactsResolver(store: r.store).answer("what shipped this week", filters: SearchFilters(), companyId: r.c.id,
                                                                           reader: .owner, now: r.now, gate: GlobalSearch.TextGate(knownValues: [])))
        #expect(answer.title.contains("2 ITEMS"), "\(answer.title)")
        #expect(answer.title.contains("1 RELEASE,"), "\(answer.title)")
    }

    @Test func liveLatestPerProject() throws {
        let r = try Rig()
        try r.release(project: "web", version: "1.0", status: "deployed", deployedAt: r.now.addingTimeInterval(-7200), commit: "c1")
        try r.release(project: "web", version: "1.1", status: "deployed", deployedAt: r.now.addingTimeInterval(-3600), commit: "c2")
        try r.release(project: "docs", version: "0.3", status: "deployed", deployedAt: r.now.addingTimeInterval(-60), commit: "c3")
        try r.release(project: "web", version: "1.2", status: "failed", deployedAt: nil, commit: "c4")
        let live = try r.summary().live
        #expect(live.map(\.project) == ["docs", "web"])
        #expect(live.map(\.version) == ["0.3", "1.1"])
        #expect(live.allSatisfy { !$0.rolledBack })
    }

    @Test func rolledBackShown() throws {
        let r = try Rig()
        try r.release(project: "web", version: "1.0", status: "deployed", deployedAt: r.now.addingTimeInterval(-7200))
        try r.release(project: "web", version: "1.1", status: "rolledBack", deployedAt: r.now.addingTimeInterval(-3600),
                      rolledBackAt: r.now.addingTimeInterval(-60))
        let live = try #require(try r.summary().live.first)
        #expect(live.version == "1.1" && live.rolledBack)
    }

    @Test func healthFromSmoke() throws {
        let r = try Rig()
        try r.release(project: "web", version: "1.0", status: "deployed", deployedAt: r.now.addingTimeInterval(-60), commit: "c1")
        try r.release(project: "api", version: "2.0", status: "deployed", deployedAt: r.now.addingTimeInterval(-120), commit: "c2")
        try r.release(project: "docs", version: "3.0", status: "deployed", deployedAt: r.now.addingTimeInterval(-180), commit: "c3")
        #expect(try r.summary().live.allSatisfy { $0.health == "unknown" })
        try r.smoke("c1", "passed", at: r.now.addingTimeInterval(-50))
        try r.smoke("c2", "failed", at: r.now.addingTimeInterval(-40))
        try r.smoke("c3", "running", at: r.now.addingTimeInterval(-40))
        try r.smoke("other", "passed", at: r.now.addingTimeInterval(-30))
        let health = Dictionary(uniqueKeysWithValues: try r.summary().live.map { ($0.project, $0.health) })
        #expect(health == ["web": "passed", "api": "failed", "docs": "unknown"], "another commit's check says nothing about a release")
    }

    @Test func previewHealth() throws {
        let r = try Rig()
        let setter = try r.store.hire(companyId: r.c.id, name: "dev", role: "engineer", model: "sonnet")
        for (n, (name, status)) in [("web", "running"), ("api", "failed")].enumerated() {
            let id = UUID().uuidString
            try r.exec("""
                INSERT INTO previewSurface (id, companyId, name, kind, position, setById, createdAt, updatedAt) VALUES (?, ?, ?, 'web', ?, ?, ?, ?)
                """, [id, r.c.id, name, n, setter.id, r.now, r.now])
            try r.exec("INSERT INTO previewState (surfaceId, companyId, status, updatedAt) VALUES (?, ?, ?, ?)", [id, r.c.id, status, r.now])
        }
        #expect(try r.summary().previews == [OutcomeSummary.PreviewLine(name: "web", status: "running")])
    }

    @Test func spendAsShareAndLE() throws {
        let r = try Rig()
        let agent = try r.store.hire(companyId: r.c.id, name: "dev", role: "engineer", model: "sonnet")
        let week = DigestBuilder.weekStart(now: r.now, tz: r.tz)
        for (at, le) in [(week.addingTimeInterval(-60), 5.0), (week.addingTimeInterval(60), 1.25), (r.now.addingTimeInterval(-60), 2.0)] {
            try r.exec("INSERT INTO turn (id, agentId, companyId, startedAt, outcome, costLE) VALUES (?, ?, ?, ?, 'success', ?)",
                       [UUID().uuidString, agent.id, r.c.id, at, le])
        }
        try r.store.saveRateLimit(RateLimitInfo(status: "allowed", resetsAt: nil, rateLimitType: "seven_day", isUsingOverage: false,
                                                fiveHourUtilization: 0.1, sevenDayUtilization: 0.3, observedAt: r.now,
                                                fiveHourResetsAt: nil, sevenDayResetsAt: r.now.addingTimeInterval(3 * 86_400)))
        let spend = try r.summary().spend
        #expect(spend.weekLE == 3.25)
        #expect(spend.used == 0.3)
        #expect(spend.hasPace && (spend.allowed ?? 0) > 0)
    }

    @Test func noPace() throws {
        let r = try Rig()
        let spend = try r.summary().spend
        #expect(!spend.hasPace && spend.allowed == nil && spend.weekLE == 0)
        #expect(OutcomeSummary.noPace == "No weekly pace yet.")
    }

    /// The oldest wait is the WHY bar's: company-active time since the ask reached the owner, never the wall clock since it was
    /// filed (a company paused over a weekend hasn't waited one).
    @Test func approvalsCountAndOldest() throws {
        let r = try Rig()
        #expect(try r.summary().approvals == OutcomeSummary.Approvals(waiting: 0, oldestWait: nil))
        let agent = try r.store.hire(companyId: r.c.id, name: "dev", role: "engineer", model: "sonnet")
        for _ in 0..<2 {
            _ = try r.store.propose(companyId: r.c.id, by: .agent(agent.id), kind: .other, risk: .low, category: "general", title: "t",
                                    summary: "s", viaOwner: true, quotaExempt: .devHook)
            try r.store.advanceActive(companyId: r.c.id, by: 3600)
        }
        try r.exec("UPDATE ask SET status = 'pendingOwner', createdAt = ? WHERE companyId = ?", [r.now.addingTimeInterval(-5 * 86_400), r.c.id])
        let s = try r.summary()
        #expect(s.approvals.waiting == (try r.store.ownerWaitingCount(companyId: r.c.id)) && s.approvals.waiting == 2)
        #expect(s.approvals.oldestWait == 7200)
        let why = try r.store.stallReport(companyId: r.c.id, now: r.now).reasons
        #expect(why.contains("2 asks wait for you (oldest 2h)"), "\(why)")
        let timeline = try OutcomeTimeline.compute(store: r.store, companyId: r.c.id, days: 7, now: r.now, tz: r.tz)
        let lines = ResultsText.lines(s, timeline, tz: r.tz, gate: GlobalSearch.TextGate(knownValues: []))
        #expect(lines.contains("APPROVALS  2 waiting · oldest 2h"), "\(lines)")
    }

    /// Local tables only: the Results sources name no network API.
    @Test func noNetwork() throws {
        for name in ["OutcomeSummary.swift", "OutcomeTimeline.swift", "OutcomeStamp.swift"] {
            let text = try String(contentsOf: planORepoRoot().appending(path: "Sources/BrahmaCore/Outcomes/\(name)"), encoding: .utf8)
            for word in ["URLSession", "URLRequest", "Network", "NWConnection", "Process("] { #expect(!text.contains(word), "\(name): \(word)") }
        }
    }
}
