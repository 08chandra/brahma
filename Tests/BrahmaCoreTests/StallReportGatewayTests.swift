import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan X1 Task 17: `brahma why <co>` names what holds each waiting agent's gateway turns — its route's model (unprobed, probed
/// text-only with the tool score, unpriced), the route's provider cap, the api-key billing's missing Anthropic cap — and the CLI
/// prints the lines through `safe()` (a provider's model id is not the owner's text).
@Suite(.scratch) struct StallReportGatewayTests {
    private func brahma(_ args: [String], home: URL) throws -> BrahmaResult {
        let p = Process()
        p.executableURL = brahmaExecutableURL()
        p.arguments = args
        p.environment = cliEnvironment(home: home)
        let out = Pipe(), err = Pipe()
        p.standardOutput = out; p.standardError = err; p.standardInput = FileHandle.nullDevice
        try p.run()
        let o = out.fileHandleForReading.readDataToEndOfFile(), e = err.fileHandleForReading.readDataToEndOfFile()
        TestReap.wait(p, limit: TestReap.runLimit)
        return BrahmaResult(status: p.terminationStatus, stdout: String(decoding: o, as: UTF8.self), stderr: String(decoding: e, as: UTF8.self))
    }

    /// A probe's steps; the smoke runs only after the tools step passed.
    static func steps(tools: String, passed: Bool) -> [ProbeStepResult] {
        [ProbeStepResult(step: "streaming", passed: true, score: "", detail: ""), ProbeStepResult(step: "context", passed: true, score: "64k", detail: ""),
         ProbeStepResult(step: "tools", passed: passed, score: tools, detail: "single \(tools), multi-step 5/5")]
            + (passed ? [ProbeStepResult(step: "smoke", passed: true, score: "", detail: "")] : [])
    }

    /// Routes `agent`'s standard class to `provider/model` (raw: a hostile id the route rules would refuse is the point of the
    /// `safe()` check), priced, with open caps unless `caps` says otherwise.
    static func route(_ store: Store, _ c: Company, _ agent: Agent, _ provider: String, _ model: String, caps: ProviderCaps = ProviderCaps(monthlyUSD: 100)) throws {
        try store.writer.write { db in
            try db.execute(sql: "INSERT INTO modelRoute (companyId, scope, subject, class, provider, model) VALUES (?, 'agent', ?, 'standard', ?, ?)",
                           arguments: [c.id, agent.id, provider, model])
            try db.execute(sql: "INSERT OR REPLACE INTO priceRow (provider, model, inPerMTok, outPerMTok, setBy) VALUES (?, ?, 1, 2, 'owner')",
                           arguments: [provider, model])
        }
        try store.setProviderCaps(caps, companyId: c.id, provider: provider)
    }

    @Test func eachReasonRendered() throws {
        let owner = try OwnerTestHome(); let home = owner.url
        #expect(try brahma(["company", "create", "Acme", "--goal", "g", "--agents", "0"], home: home).status == 0)
        let store = try Store(path: ownerPaths(home).database.path, migrations: .apply)
        defer { try? store.close() }
        try store.setOwnerTimeZone("UTC")
        var c = try #require(try store.companies().first)
        try store.setBillingMode(.apiKey, companyId: c.id)
        c = try #require(try store.company(id: c.id))
        let now = Date()
        let probedAt = now.addingTimeInterval(-60)   // stored dates are rounded: never "from the future" at `now`
        // Hired agents sleep; these have work waiting (ready), as a waiting agent the engine would launch.
        func hire(_ name: String) throws -> Agent {
            let a = try store.hire(companyId: c.id, name: name, role: "eng", model: "sonnet")
            _ = try store.transition(agentId: a.id, to: .ready, now: now)
            return a
        }
        let textOnly = try hire("eng-1"), capped = try hire("eng-2"), billing = try hire("eng-3"), unprobed = try hire("eng-4"), fine = try hire("eng-5")
        let hostile = try hire("eng-6"), unpriced = try hire("eng-7")
        // eng-1: routed to a model probed text-only (14 of 20 tool calls).
        try Self.route(store, c, textOnly, "openrouter", "x")
        try store.saveProbe(ModelProbeRecord(provider: "openrouter", model: "x", adapterVersion: "1", cliVersion: "fp", level: .textOnly,
                                             steps: Self.steps(tools: "14/20", passed: false), declaredContext: nil, probedAt: probedAt))
        // eng-2: routed to openai, whose daily cap is reached.
        try Self.route(store, c, capped, "openai", "gpt-x", caps: ProviderCaps(monthlyUSD: 40, dailyUSD: 2))
        _ = try store.recordCharge(GatewayCharge(companyId: c.id, turnId: nil, itemId: nil, agentId: capped.id, provider: "openai", model: "gpt-x",
                                                 inputTokens: 1, outputTokens: 1, cacheReadTokens: 0, cacheWriteTokens: 0, usd: 2,
                                                 estimated: false, state: .settled, at: now))
        // eng-3: no route on api-key billing, no anthropic cap. eng-4: routed, never probed. eng-5: routed to a model probed agent.
        try Self.route(store, c, unprobed, "groq", "llama-x")
        try Self.route(store, c, fine, "openrouter", "good")
        try store.saveProbe(ModelProbeRecord(provider: "openrouter", model: "good", adapterVersion: "1", cliVersion: "fp", level: .agent,
                                             steps: Self.steps(tools: "20/20", passed: true), declaredContext: nil, probedAt: probedAt))
        // eng-6: a model id carrying terminal escapes, probed text-only. eng-7: a model with no price.
        let evil = "evil\u{1B}]0;pwned\u{07}"
        try Self.route(store, c, hostile, "openrouter", evil)
        try store.saveProbe(ModelProbeRecord(provider: "openrouter", model: evil, adapterVersion: "1", cliVersion: "fp", level: .textOnly,
                                             steps: Self.steps(tools: "3/20", passed: false), declaredContext: nil, probedAt: probedAt))
        try Self.route(store, c, unpriced, "openrouter", "free")
        try store.writer.write { db in try db.execute(sql: "DELETE FROM priceRow WHERE model = 'free'") }

        let resets = ProviderSpendState.time(Calendar.utc.startOfDay(for: now).addingTimeInterval(86_400), zone: TimeZone(identifier: "UTC")!)
        let expected = [
            "@eng-1 waits: model openrouter/x is textOnly (tools 14/20, needs 19)",
            "@eng-2 waits: openai daily cap reached ($2.00 of $2.00); resets \(resets)",
            "@eng-3 waits: billing api-key: no anthropic cap set (brahma billing acme caps anthropic --monthly-cap <usd>)",
            "@eng-4 waits: model groq/llama-x is not probed yet (brahma providers probe groq llama-x --company acme)",
            "@eng-6 waits: model openrouter/\(evil) is textOnly (tools 3/20, needs 19)",
            "@eng-7 waits: openrouter/free has no price, so the gateway would refuse it: run brahma settings model-price openrouter/free <usd-in> <usd-out>",
        ]
        let report = try store.stallReport(companyId: c.id, now: now)
        let lines = report.reasons.filter { $0.hasPrefix("@") }
        #expect(lines == expected, "\(report.reasons)")
        #expect(!report.reasons.contains { $0.hasPrefix("@eng-5") }, "an agent-level model holds nothing")

        // The CLI: every line through safe(); the escape never reaches the terminal.
        let why = try brahma(["why", "Acme"], home: home)
        #expect(why.status == 0, "\(why.stderr)")
        #expect(!why.stdout.unicodeScalars.contains { $0.value == 0x1B || $0.value == 0x07 }, "\(why.stdout.debugDescription)")
        #expect(why.stdout.contains("@eng-6 waits: model openrouter/evil ]0;pwned  is textOnly (tools 3/20, needs 19)\n"), "\(why.stdout)")
        for line in expected where !line.hasPrefix("@eng-6") { #expect(why.stdout.contains(line + "\n"), "\(why.stdout)") }
    }

    /// T17 fix round 1: `brahma status` prints the first reason, so the gateway lines come after every reason that existed before
    /// (here an approved Ultra run that waits): a state that had a first line keeps it.
    @Test func gatewayLinesComeAfterTheExistingReasons() throws {
        let store = try Store.inMemory()
        let c = try store.createCompany(name: "Acme", goal: "g", workspacesRoot: try tempDir())
        let now = Date()
        let eng = try store.hire(companyId: c.id, name: "eng-1", role: "eng", model: "sonnet")
        _ = try store.transition(agentId: eng.id, to: .ready, now: now)
        try Self.route(store, c, eng, "groq", "llama-x")
        let item = try store.createWorkItem(companyId: c.id, by: .owner,
                                            draft: WorkItemDraft(type: .task, title: "Big one", priority: 2, parentId: nil, status: .ready))
        try store.writer.write { db in try db.execute(sql: "UPDATE workItem SET intensity = 'ultra' WHERE id = ?", arguments: [item.id]) }
        let reasons = try store.stallReport(companyId: c.id, now: now).reasons
        try #require(reasons.contains { $0.hasPrefix("Ultra for ") } && reasons.contains { $0.hasPrefix("@eng-1 waits: ") }, "\(reasons)")
        #expect(reasons.first?.hasPrefix("Ultra for ") == true, "\(reasons)")
        #expect(reasons.last?.hasPrefix("@eng-1 waits: ") == true, "\(reasons)")
    }
}

private extension Calendar {
    static var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }
}
