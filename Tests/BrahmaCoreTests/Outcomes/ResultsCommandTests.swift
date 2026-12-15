import Foundation
import Testing
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan O Task O17 (spec §6.8, §8): `brahma results`, run as the CLI. Golden lines; owner shell only; the JSON parses.
@Suite(.scratch) struct ResultsCommandTests {
    static func home() throws -> OwnerTestHome {
        let owner = try OwnerTestHome()
        let made = try planOBrahma(["company", "create", "Acme", "--goal", "Build a habit app", "--agents", "0"], home: owner.url)
        try #require(made.status == 0, "\(made.stderr)")
        return owner
    }

    static func golden(weekStart: String) -> String {
        """
        SHIPPED THIS WEEK  0 items, 0 releases since \(weekStart)
        LIVE
          nothing live yet
        SPEND  No weekly pace yet. · $0.00 LE
        APPROVALS  nothing waiting
        TURNING POINTS · LAST 7 DAYS
          none

        """
    }

    static func weekStart(_ store: Store) -> String {
        let tz = store.ownerTimeZone()
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = tz; f.dateFormat = "EEE yyyy-MM-dd"
        return f.string(from: DigestBuilder.weekStart(now: Date(), tz: tz))
    }

    @Test func emptyCompanyGolden() throws {
        let owner = try Self.home()
        let store = try Store(path: ownerPaths(owner.url).database.path, migrations: .apply)
        let r = try planOBrahma(["results", "Acme"], home: owner.url)
        #expect(r.status == 0, "\(r.stderr)")
        #expect(r.stdout == Self.golden(weekStart: Self.weekStart(store)), "\(r.stdout)")
    }

    @Test func shippedAndTurningPoints() throws {
        let owner = try Self.home()
        let store = try Store(path: ownerPaths(owner.url).database.path, migrations: .apply)
        let c = try #require(try store.companies().first)
        let item = try store.createWorkItem(companyId: c.id, by: .owner, draft: WorkItemDraft(type: .task, title: "Ship the cart"))
        let now = Date()
        try store.writer.write { db in
            try db.execute(sql: "UPDATE workItem SET status = 'done', doneAt = ? WHERE id = ?", arguments: [now, item.id])
            try db.execute(sql: """
                INSERT INTO release (id, companyId, number, version, status, provider, project, "commit", plan, commandsHash, rollbackPlan,
                                     proposedById, createdAt, deployedAt, productionURL)
                VALUES ('rel-1', ?, 1, '1.0.0', 'deployed', 'vercel', 'web', 'abc', '{}', 'h', '{}', 'x', ?, ?, 'https://acme.example')
                """, arguments: [c.id, now, now])
        }
        let r = try planOBrahma(["results", "Acme"], home: owner.url)
        #expect(r.status == 0, "\(r.stderr)")
        let lines = r.stdout.split(separator: "\n").map(String.init)
        #expect(lines.first == "SHIPPED THIS WEEK  1 item, 1 release since \(Self.weekStart(store))")
        #expect(lines.contains("  \(item.key)  Ship the cart"))
        #expect(lines.contains { $0.hasPrefix("  web  1.0.0  R-1  deployed ") && $0.hasSuffix("  main check unknown  https://acme.example") },
                "\(r.stdout)")
        #expect(lines.contains { $0.hasSuffix("  deploy    R-1 deployed") }, "\(r.stdout)")
        // The JSON parses and carries the same numbers.
        let j = try planOBrahma(["results", "Acme", "--json"], home: owner.url)
        #expect(j.status == 0, "\(j.stderr)")
        let body = try #require(try JSONSerialization.jsonObject(with: Data(j.stdout.utf8)) as? [String: Any])
        let summary = try #require(body["summary"] as? [String: Any])
        #expect((summary["shipped"] as? [String: Any])?["items"] as? Int == 1)
        #expect((body["turningPoints"] as? [Any])?.count == 1)
    }

    /// A stored secret whose value can't be read: no company text is printed, in either form (the gate would be partial).
    @Test func unreadableSecretHoldsCompanyText() throws {
        let owner = try Self.home()
        let store = try Store(path: ownerPaths(owner.url).database.path, migrations: .apply)
        let c = try #require(try store.companies().first)
        let item = try store.createWorkItem(companyId: c.id, by: .owner, draft: WorkItemDraft(type: .task, title: "Rotate the deploy key"))
        try store.writer.write { db in
            try db.execute(sql: "UPDATE workItem SET status = 'done', doneAt = ? WHERE id = ?", arguments: [Date(), item.id])
            // The row of a secret the vault has no value for.
            _ = try store.upsertSecretMeta(db, companyId: c.id, name: "DEPLOY_KEY", isTest: false, now: Date())
        }
        for extra in [[], ["--json"]] {
            let r = try planOBrahma(["results", "Acme"] + extra, home: owner.url)
            #expect(r.status == 0, "\(r.stderr)")
            #expect(r.stdout.contains("(held)") && !r.stdout.contains("Rotate the deploy key"), "\(r.stdout)")
        }
    }

    /// A seeded company's whole output, as lines and as JSON, pinned: every section, a tainted title, and two stored values (one
    /// long, one short and opted in to protection) inside a project and a version. Times come from the seed.
    @Test func seededGolden() throws {
        let owner = try Self.home()
        let store = try Store(path: ownerPaths(owner.url).database.path, migrations: .apply)
        let c = try #require(try store.companies().first)
        let dev = try store.hire(companyId: c.id, name: "dev", role: "engineer", model: "sonnet")
        let vault = FileVault(home: ownerPaths(owner.url).home)
        try store.setSecret(companyId: c.id, name: "LONG_KEY", value: "golden-stored-value-1", isTest: true, vault: vault)
        try store.setSecret(companyId: c.id, name: "PIN_KEY", value: "gz" + "73", isTest: true, protectShort: true, vault: vault)
        let cart = try store.createWorkItem(companyId: c.id, by: .owner, draft: WorkItemDraft(type: .task, title: "Ship the cart"))
        let outside = try store.createWorkItem(companyId: c.id, by: .owner, draft: WorkItemDraft(type: .task, title: "From outside"))
        _ = try store.propose(companyId: c.id, by: .agent(dev.id), kind: .other, risk: .high, category: "general", title: "Pick a name",
                              summary: "why", payload: nil, viaOwner: true, quotaExempt: .devHook)
        try store.advanceActive(companyId: c.id, by: 7200)
        // Whole seconds: the JSON's dates carry no fraction.
        let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        // A week that is over: the allowance by now is the preset's whole share, whatever the time of the run.
        try store.saveRateLimit(RateLimitInfo(status: "allowed", resetsAt: nil, rateLimitType: "seven_day", isUsingOverage: false,
                                              fiveHourUtilization: 0.1, sevenDayUtilization: 0.25, observedAt: now,
                                              fiveHourResetsAt: nil, sevenDayResetsAt: now.addingTimeInterval(-60)))
        try store.writer.write { db in
            try db.execute(sql: "UPDATE workItem SET status = 'done', doneAt = ? WHERE id = ?", arguments: [now, cart.id])
            try db.execute(sql: "UPDATE workItem SET status = 'done', doneAt = ?, taintedOrigin = 1 WHERE id = ?",
                           arguments: [now, outside.id])
            for (n, project, version, commit, at) in [(1, "web", "2.0 gz73", "c1", now), (2, "golden-stored-value-1", "0.1", "c2", now.addingTimeInterval(-1))] {
                try db.execute(sql: """
                    INSERT INTO release (id, companyId, number, version, status, provider, project, "commit", plan, commandsHash, rollbackPlan,
                                         proposedById, createdAt, deployedAt, productionURL)
                    VALUES (?, ?, ?, ?, 'deployed', 'vercel', ?, ?, '{}', 'h', '{}', 'x', ?, ?, 'https://acme.example')
                    """, arguments: ["rel-\(n)", c.id, n, version, project, commit, at, at])
            }
            try db.execute(sql: "INSERT INTO mainSmokeRun (id, companyId, \"commit\", status, reason, createdAt) VALUES ('s1', ?, 'c1', 'passed', 'merge', ?)",
                           arguments: [c.id, now])
            try db.execute(sql: """
                INSERT INTO previewSurface (id, companyId, name, kind, position, setById, createdAt, updatedAt) VALUES ('p1', ?, 'web', 'web', 0, ?, ?, ?)
                """, arguments: [c.id, dev.id, now, now])
            try db.execute(sql: "INSERT INTO previewState (surfaceId, companyId, status, updatedAt) VALUES ('p1', ?, 'running', ?)", arguments: [c.id, now])
            try db.execute(sql: "INSERT INTO turn (id, agentId, companyId, startedAt, outcome, costLE) VALUES ('t1', ?, ?, ?, 'success', 1.5)",
                           arguments: [dev.id, c.id, now])
            try Store.recordSettingChange(db: db, companyId: c.id, kind: .autonomy, from: "important", to: "auto", now: now)
        }
        let tz = store.ownerTimeZone(), week = DigestBuilder.weekStart(now: now, tz: tz)
        func local(_ d: Date) -> String {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = tz; f.dateFormat = "yyyy-MM-dd HH:mm"
            return f.string(from: d)
        }
        let iso = ISO8601DateFormatter()
        let (t, t1) = (now, now.addingTimeInterval(-1))

        let text = try planOBrahma(["results", "Acme"], home: owner.url)
        #expect(text.status == 0, "\(text.stderr)")
        #expect(text.stdout == """
            SHIPPED THIS WEEK  2 items, 2 releases since \(Self.weekStart(store))
              \(outside.key)  (untrusted)
              \(cart.key)  Ship the cart
            LIVE
              web  (withheld)  R-1  deployed \(local(t))  main check passed  https://acme.example
              (withheld)  0.1  R-2  deployed \(local(t1))  main check unknown  https://acme.example
              preview web  running
            SPEND  25% of the week used, 50% allowed by now · $1.50 LE
            APPROVALS  1 waiting · oldest 2h
            TURNING POINTS · LAST 7 DAYS
              \(local(t1))  deploy    R-2 deployed
              \(local(t))  deploy    R-1 deployed
              \(local(t))  setting   autonomy: important → auto

            """, "\(text.stdout)")

        let json = try planOBrahma(["results", "Acme", "--json"], home: owner.url)
        #expect(json.status == 0, "\(json.stderr)")
        #expect(json.stdout == #"{"summary":{"approvals":{"oldestWait":7200,"waiting":1},"#
            + #""live":[{"deployedAt":"\#(iso.string(from: t))","health":"passed","number":1,"productionURL":"https://acme.example","project":"web","rolledBack":false,"version":"(withheld)"},"#
            + #"{"deployedAt":"\#(iso.string(from: t1))","health":"unknown","number":2,"productionURL":"https://acme.example","project":"(withheld)","rolledBack":false,"version":"0.1"}],"#
            + #""previews":[{"name":"web","status":"running"}],"#
            + #""shipped":{"items":2,"newest":[{"key":"\#(outside.key)","title":"(untrusted)"},{"key":"\#(cart.key)","title":"Ship the cart"}],"releases":2,"weekStart":"\#(iso.string(from: week))"},"#
            + #""spend":{"allowed":0.5,"used":0.25,"weekLE":1.5}},"#
            + #""turningPoints":[{"at":"\#(iso.string(from: t1))","kind":"deploy","label":"R-2 deployed","ref":"R-2","release":2},"#
            + #"{"at":"\#(iso.string(from: t))","kind":"deploy","label":"R-1 deployed","ref":"R-1","release":1},"#
            + #"{"at":"\#(iso.string(from: t))","fromValue":"important","kind":"setting","label":"autonomy: important → auto","setting":"autonomy","toValue":"auto"}]}"#
            + "\n", "\(json.stdout)")
    }

    @Test func ownerShellOnly() throws {
        let owner = try Self.home()
        let refused = try planOBrahma(["results", "Acme"], home: owner.url, env: ["BRAHMA_AGENT_ID": "a1"])
        #expect(refused.status != 0 && refused.stdout.isEmpty)
        #expect(refused.stderr.contains("owner commands can't run inside an agent turn"), "\(refused.stderr)")
    }
}
