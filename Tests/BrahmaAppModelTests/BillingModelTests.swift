import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaAppModel

/// Plan X1 Task 18: the BILLING, MODELS and PACING panels' model. Every write goes through the CLI's own calls
/// (`BillingSettings`) with its validation and words; every company- or provider-derived string it shows is drawn through the
/// company's observed display gate (Plan G), and a key is only ever "set" or "not set".
@MainActor @Suite(.scratch) struct BillingModelTests {
    @MainActor struct World {
        let w: WorkWorld
        var billing: BillingModel { w.model.billing }

        static func make() async throws -> World {
            let w = try await WorkWorld.make()
            let world = World(w: w)
            await world.billing.reload()
            return world
        }

        /// The company's observed gate, read fresh (a value stored a moment ago is in it).
        func gate() async -> DisplayGate {
            await w.model.refreshDisplayGates(force: true)
            return w.model.companyGate
        }
    }

    @Test func apiKeyNeedsCapShowsCLIMessage() async throws {
        let s = try await World.make()
        let g = await s.gate()
        #expect(s.billing.mode == .subscription && s.billing.capRows(g).allSatisfy { $0.caps.text == "no caps (refused)" })
        await s.billing.setMode(.apiKey, monthlyCap: nil, dailyCap: nil)
        #expect(s.billing.error(.billing) == "api-key needs an anthropic monthly cap first: brahma billing acme api-key --monthly-cap <usd>")
        #expect(s.billing.mode == .subscription)
        #expect(try s.w.store.company(id: s.w.company.id)?.billingMode == .subscription, "a refused mode changes nothing")
        // A daily cap alone, with no monthly one yet: the CLI's words.
        await s.billing.setMode(.fallback, monthlyCap: nil, dailyCap: 3)
        #expect(s.billing.error(.billing) == "Acme has no anthropic monthly cap yet: add --monthly-cap <usd>")
        // With a cap: set, the daily one defaulting to a twentieth.
        await s.billing.setMode(.apiKey, monthlyCap: 100, dailyCap: nil)
        #expect(s.billing.error(.billing) == nil)
        #expect(s.billing.mode == .apiKey)
        #expect(try s.w.store.providerCaps(companyId: s.w.company.id, provider: "anthropic") == ProviderCaps(monthlyUSD: 100, dailyUSD: 5))
        #expect(s.billing.capRows(g).first { $0.provider.text == "anthropic" }?.caps.text == "$5.00/day · $100.00/month")
        #expect(try s.w.store.company(id: s.w.company.id)?.billingMode == .apiKey)
        // Another provider's caps, validated as `brahma billing <co> caps <provider>` is.
        await s.billing.setCaps(provider: "openai", monthly: 10, daily: 20)
        #expect(s.billing.error(.billing) == "the daily cap cannot be above the monthly cap")
        await s.billing.setCaps(provider: "nope", monthly: 10, daily: nil)
        #expect(s.billing.error(.billing) == "no such provider: nope (see brahma providers)")
        await s.billing.setCaps(provider: "openai", monthly: 40, daily: 2)
        #expect(s.billing.error(.billing) == nil)
        #expect(try s.w.store.providerCaps(companyId: s.w.company.id, provider: "openai") == ProviderCaps(monthlyUSD: 40, dailyUSD: 2))
        let row = try #require(s.billing.capRows(g).first { $0.provider.text == "openai" })
        #expect(row.caps.text == "$2.00/day · $40.00/month" && row.today.text == "$0.00" && row.month.text == "$0.00")
        #expect(s.billing.modeLine(g).text.contains("api-key"))
    }

    @Test func routesRoundTrip() async throws {
        let s = try await World.make()
        let g = await s.gate()
        let co = s.w.company.id
        let deep = ModelRoute(companyId: co, scope: .company, subject: "", modelClass: "deep", provider: "anthropic", model: "claude-opus-5-5")
        await s.billing.setRoute(deep)
        #expect(s.billing.error(.models) == nil)
        #expect(try s.w.store.routes(companyId: co) == [deep])
        #expect(try s.w.store.openProbeRequests().map(\.model) == ["claude-opus-5-5"], "setting a route queues its probe")
        #expect(s.billing.routeRows(g).map { [$0.scope.text, $0.modelClass.text, $0.target.text] } == [["company", "deep", "anthropic/claude-opus-5-5"]])
        // An agent's own route, through the panel's text form; the agent's MODEL row resolves it per class.
        await s.billing.setRoute(scope: .agent, subject: s.w.eng.id, modelClass: .fast, target: "anthropic/claude-haiku-5-5")
        #expect(s.billing.error(.models) == nil)
        #expect(s.billing.routeRows(g).last.map { [$0.scope.text, $0.modelClass.text, $0.target.text] } == ["@eng-1", "fast", "anthropic/claude-haiku-5-5"])
        let lines = s.billing.agentRoutes(s.w.eng.id, gate: g)
        #expect(lines.map(\.modelClass.text) == ["deep", "standard", "fast"])
        #expect(lines[0].target.text == "anthropic/claude-opus-5-5" && lines[0].scopeLine?.text == "company · not probed")
        #expect(lines[1].target == BillingModel.runtimeDefault && lines[1].scopeLine == nil)
        #expect(lines[2].target.text == "anthropic/claude-haiku-5-5" && lines[2].scopeLine?.text.hasPrefix("agent · ") == true)
        // A probe record shows on the MODELS panel with each step's score, and on the MODEL row as its level.
        try s.w.store.saveProbe(ModelProbeRecord(provider: "anthropic", model: "claude-opus-5-5", adapterVersion: "1", cliVersion: "2.1.0",
                                                 level: .textOnly,
                                                 steps: [ProbeStepResult(step: "streaming", passed: true, score: "1/1", detail: "ok"),
                                                         ProbeStepResult(step: "tools", passed: false, score: "14/20", detail: "needs 19")],
                                                 declaredContext: nil, probedAt: Date()))
        await s.billing.reload()
        #expect(s.billing.agentRoutes(s.w.eng.id, gate: g)[0].scopeLine?.text == "company · textOnly")
        let probe = try #require(s.billing.probeRows(g).first)
        #expect(probe.target.text == "anthropic/claude-opus-5-5" && probe.level == .textOnly && probe.levelLabel.text == "textOnly")
        #expect(probe.steps.map(\.text.text) == ["streaming 1/1", "tools 14/20"] && probe.steps.map(\.passed) == [true, false])
        // Refusals are the CLI's.
        await s.billing.setRoute(scope: .company, subject: "", modelClass: .standard, target: "openai/example-model")
        #expect(s.billing.error(.models) == "openai/example-model has no price, so the gateway would refuse it: "
                + "run `brahma settings model-price openai/example-model <usd-in> <usd-out>` first")
        await s.billing.setRoute(scope: .company, subject: "", modelClass: .standard, target: "claude-sonnet")
        #expect(s.billing.error(.models) == "name a model as <provider>/<model>, e.g. anthropic/claude-sonnet-5-5")
        #expect(try s.w.store.routes(companyId: co).count == 2 && s.billing.routeRows(g).count == 2, "a refused route changes nothing")
        // Back to inheriting.
        let stale = try #require(s.billing.routeRows(g).first { $0.scope.text == "@eng-1" })
        await s.billing.reload()
        await s.billing.clearRoute(stale)
        #expect(try s.w.store.routes(companyId: co).count == 2, "a row of an older read clears nothing")
        await s.billing.clearRoute(try #require(s.billing.routeRows(g).first { $0.scope.text == "@eng-1" }))
        #expect(s.billing.error(.models) == nil && s.billing.routeRows(g).map(\.target.text) == ["anthropic/claude-opus-5-5"])
        #expect(try s.w.store.routes(companyId: co) == [deep])
        #expect(s.billing.agentRoutes(s.w.eng.id, gate: g)[2].target == BillingModel.runtimeDefault)
    }

    @Test func presetChangeNarrowsShownNumbers() async throws {
        let s = try await World.make()
        let g = await s.gate()
        try s.w.store.setPacingPreset(.full)
        await s.billing.reload()
        #expect(s.billing.preset == .full)
        #expect(s.billing.presets(g).map(\.name) == [.conservative, .standard, .full])
        #expect(s.billing.presets(g).map(\.current) == [false, false, true])
        #expect(s.billing.presets(g).map { $0.reminder != nil } == [false, false, true], "full shows the terms reminder")
        #expect(BillingModel.fullReminder.text == PacingPreset.fullReminder)
        #expect(s.billing.currentLines.contains("  five-hour threshold: 97%, or the company mode's if lower (eco 70%, standard 85%, deep 90%, ultra 95%)")
                || s.billing.currentLines.contains { $0.hasPrefix("  five-hour threshold: 97%") })
        #expect(!s.billing.currentLines.contains { $0.hasPrefix("  concurrent turns: 2") })
        await s.billing.setPreset(.conservative)
        #expect(s.billing.error(.pacing) == nil)
        #expect(s.billing.preset == .conservative)
        #expect(try s.w.store.pacingPreset() == .conservative)
        #expect(s.billing.currentLines.first == "pacing: conservative (default)")
        #expect(s.billing.currentLines.contains { $0.hasPrefix("  concurrent turns: 2,") })
        #expect(s.billing.currentLines.contains { $0.hasPrefix("  five-hour threshold: 60%") })
        #expect(s.billing.currentLines.contains { $0.hasPrefix("  daily share: ") && $0 != "  daily share: none" })
        #expect(s.billing.presets(g).map(\.current) == [true, false, false])
    }

    /// X1-49: with no owner principal every write refuses with the generic text before any Store write (as Access's and
    /// Changes'); Settings' changes too.
    @Test func writesRefuseWithoutOwnerPrincipal() async throws {
        let s = try await World.make()
        let co = s.w.company.id
        s.w.model.owner = nil
        await s.billing.setMode(.apiKey, monthlyCap: 100, dailyCap: nil)
        #expect(s.billing.error(.billing) == OwnerPrincipal.refusal)
        #expect(try s.w.store.company(id: co)?.billingMode == .subscription)
        #expect(try s.w.store.providerCaps(companyId: co, provider: "anthropic") == nil)
        await s.billing.setRoute(scope: .company, subject: "", modelClass: .deep, target: "anthropic/claude-opus-5-5")
        #expect(try s.w.store.routes(companyId: co).isEmpty && s.billing.error(.models) == OwnerPrincipal.refusal)
        await s.billing.setPreset(.full)
        #expect(try s.w.store.pacingPreset() == .conservative)
        let settings = s.w.model.settings
        settings.companyId = co
        await settings.reload()
        #expect(await settings.addDomain("example.com", web: false) == false)
        #expect(settings.error == OwnerPrincipal.refusal)
        #expect(try s.w.store.company(id: co)?.allowedDomains.contains("example.com") == false)
        // T18 re-review minor 6: the test alert is an owner action too.
        settings.vault = s.w.model.secretVault
        await settings.sendTestPush()
        #expect(settings.error == OwnerPrincipal.refusal && settings.message == nil)
    }

    /// T18 re-review minor 2, Plan G: the model never reads the vault (the gate is the app's observed one); a write rereads
    /// Billing once, and the tick it forces does not read it again. A secret stored through Settings redraws a refusal that
    /// echoed it withheld at once (the observed gate), without a Billing read.
    @Test func tickRereadsWithoutReadingTheVault() async throws {
        let s = try await World.make()
        let co = s.w.company.id
        s.billing.appeared()
        defer { s.billing.disappeared() }
        for _ in 0..<4 { await s.w.model.tick(forceSnapshot: true) }
        let reads = s.billing.reads
        await s.billing.setPreset(.standard)
        #expect(s.billing.error(.pacing) == nil)
        #expect(s.billing.reads == reads + 1, "one reread for one write: \(s.billing.reads - reads)")
        let value = "zq-live-" + String(repeating: "T4wP", count: 8)
        await s.billing.setRoute(scope: .company, subject: "", modelClass: .deep, target: "openai/\(value)")
        let g1 = await s.gate()
        #expect(s.billing.shownError(.models, gate: g1)?.text.contains(value) == true)
        s.w.model.ownerSecretVault = s.w.model.secretVault
        let settings = s.w.model.settings
        settings.companyId = co
        #expect(await settings.addSecret(SecretsForm(name: "OPENAI_API_KEY", value: value)))
        let after = s.billing.reads
        let g2 = await s.gate()
        #expect(s.billing.shownError(.models, gate: g2) == .withheldLine, "the stored value is withheld at once")
        #expect(s.billing.reads == after)
    }

    /// T18 re-review minor 3: a store reopened after a restore keeps Billing's viewers, so the shown panels are still reread.
    @Test func reopenedStoreKeepsBillingViewers() async throws {
        let s = try await World.make()
        s.billing.appeared()
        await s.w.model.closeStore()
        await s.w.model.reopenStore()
        #expect(s.w.model.billing.isShown)
        s.w.model.billing.disappeared()
    }

    /// X1-53: each panel shows only its own last refusal (a MODELS refusal is not repeated under BILLING or PACING), a good
    /// write clears only its own; every probe record has its own row id (two of one model on one day included).
    @Test func errorsArePerPanelAndProbeRowsUnique() async throws {
        let s = try await World.make()
        let g = await s.gate()
        await s.billing.setRoute(scope: .company, subject: "", modelClass: .deep, target: "claude-sonnet")
        #expect(s.billing.error(.models) == "name a model as <provider>/<model>, e.g. anthropic/claude-sonnet-5-5")
        #expect(s.billing.error(.billing) == nil && s.billing.error(.pacing) == nil)
        await s.billing.setCaps(provider: "nope", monthly: 10, daily: nil)
        #expect(s.billing.error(.billing) == "no such provider: nope (see brahma providers)")
        #expect(s.billing.error(.models) == "name a model as <provider>/<model>, e.g. anthropic/claude-sonnet-5-5", "MODELS keeps its own")
        await s.billing.setPreset(.standard)
        #expect(s.billing.error(.pacing) == nil && s.billing.error(.billing) != nil && s.billing.error(.models) != nil)
        await s.billing.setCaps(provider: "openai", monthly: 40, daily: 2)
        #expect(s.billing.error(.billing) == nil && s.billing.error(.models) != nil, "a good write clears only its panel's refusal")
        // Two records of one model on one day (another adapter version): two rows, two ids.
        for v in ["1", "2"] {
            try s.w.store.saveProbe(ModelProbeRecord(provider: "anthropic", model: "claude-opus-5-5", adapterVersion: v, cliVersion: "2.1.0",
                                                     level: .agent, steps: [], declaredContext: nil, probedAt: Date()))
        }
        await s.billing.reload()
        #expect(s.billing.probeRows(g).count == 2)
        #expect(Set(s.billing.probeRows(g).map(\.id)).count == 2)
    }

    /// X1-48: Billing is read again when a setting changes (a secret stored through Settings: a refusal that echoed the now
    /// stored value is withheld, without a Billing write) and on the tick while a view shows it (PROVIDER SPEND moves with
    /// gateway charges); not shown, the tick leaves it alone.
    @Test func reloadsOnSettingsChangeAndTickWhileShown() async throws {
        let s = try await World.make()
        let co = s.w.company.id
        let value = "zq-live-" + String(repeating: "R8vK", count: 8)
        await s.billing.setRoute(scope: .company, subject: "", modelClass: .deep, target: "openai/\(value)")
        let g3 = await s.gate()
        #expect(s.billing.shownError(.models, gate: g3)?.text.contains(value) == true, "not stored yet: the refusal is shown as written")
        s.w.model.ownerSecretVault = s.w.model.secretVault
        let settings = s.w.model.settings
        settings.companyId = co
        #expect(await settings.addSecret(SecretsForm(name: "OPENAI_API_KEY", value: value)))
        let g4 = await s.gate()
        #expect(s.billing.shownError(.models, gate: g4) == .withheldLine, "stored now: the refusal is withheld")

        #expect(s.billing.rawSpendRows.first { $0.provider == "anthropic" } == nil, "no caps and no spend yet: no row")
        try s.w.store.recordCharge(GatewayCharge(companyId: co, turnId: "t1", itemId: nil, agentId: s.w.eng.id, provider: "anthropic",
                                                 model: "claude-opus-5-5", inputTokens: 10, outputTokens: 5, cacheReadTokens: 0,
                                                 cacheWriteTokens: 0, usd: 1.25, estimated: false, state: .settled, at: Date()))
        await s.w.model.tick(forceSnapshot: true)
        #expect(s.billing.rawSpendRows.first { $0.provider == "anthropic" } == nil, "not shown: not reread")
        s.billing.appeared()
        await s.w.model.tick(forceSnapshot: true)
        let after = try #require(s.billing.rawSpendRows.first { $0.provider == "anthropic" }?.today)
        #expect(after == "$1.25 today (no cap)", "\(after)")
        let g5 = await s.gate()
        #expect(s.w.model.budget == nil || s.w.model.budget?.shownProviderSpend(g5).first?.today.text == after)
        s.billing.disappeared()
        #expect(!s.billing.isShown)
    }

    /// X1-50: the public surface never holds a stored value in any form, even when the stored data does (a probe detail
    /// echoing the key, a route whose model is the key, a refusal quoting it); the raw routes the rows act on are private,
    /// and every stored property is either one of the gated projections or a known private one.
    /// X1-52: the caps and role pickers carry the raw provider id and role name as their tags and the gated text as their
    /// labels, so a name the gate withholds is still the one written; a role outside the CLI's rule is refused with its words.
    @Test func pickersCarryRawIdsWithGatedLabels() async throws {
        let s = try await World.make()
        let co = s.w.company.id
        let value = "zqsecretvalue7788"
        try s.w.store.setSecret(companyId: co, name: "LAN_TOKEN", value: value, isTest: false, vault: s.w.model.secretVault)
        try s.w.store.addProvider(Provider(id: value, adapter: "openai-compatible", baseURL: URL(string: "https://x.example.com")!,
                                           host: "x.example.com", keySecret: nil, createdAt: Date()))
        _ = try s.w.store.hire(companyId: co, name: "lan-1", role: value, model: "sonnet")
        await s.billing.reload()
        let g = await s.gate()
        let row = try #require(s.billing.capRows(g).first { $0.id == EntityID(value) })
        #expect(row.provider == .withheldLine)
        await s.billing.setCaps(provider: row.id, monthly: 30, daily: nil)
        #expect(s.billing.error(.billing) == nil)
        #expect(try s.w.store.providerCaps(companyId: co, provider: value) == ProviderCaps(monthlyUSD: 30, dailyUSD: 1.5))
        let role = try #require(s.billing.roleChoices(g).first { $0.id == EntityID(value) })
        #expect(role.shown == .withheldLine)
        #expect(s.billing.roleChoices(g).contains { $0.id == EntityID("engineer") && $0.shown.text == "engineer" })
        await s.billing.setRoute(scope: .role, subject: role.id, modelClass: .deep, target: "anthropic/claude-opus-5-5")
        #expect(s.billing.error(.models) == nil)
        #expect(try s.w.store.routes(companyId: co).map(\.subject) == [value])
        // The CLI's role rule, in the app's path too.
        await s.billing.setRoute(scope: .role, subject: "Bad Role", modelClass: .fast, target: "anthropic/claude-haiku-5-5")
        #expect(s.billing.error(.models) == "a role is 1-64 of a-z, 0-9, - and _")
        await s.billing.setRoute(ModelRoute(companyId: co, scope: .role, subject: "Bad Role", modelClass: "fast", provider: "anthropic",
                                            model: "claude-haiku-5-5"))
        #expect(s.billing.error(.models) == BillingSettings.roleRule)
        #expect(try s.w.store.routes(companyId: co).count == 1)
    }

    @Test func keyValueNeverInModel() async throws {
        let s = try await World.make()
        let co = s.w.company.id
        let key = "sk-ant-api03-" + String(repeating: "Q7xZ", count: 12)
        try s.w.store.setSecret(companyId: co, name: "ANTHROPIC_API_KEY", value: key, isTest: false, vault: s.w.model.secretVault)
        try s.w.store.setProviderCaps(ProviderCaps(monthlyUSD: 50), companyId: co, provider: "anthropic")
        // An upstream error echoing the key into a probe step's detail, and a route target the owner pasted it into.
        try s.w.store.saveProbe(ModelProbeRecord(provider: "anthropic", model: "claude-opus-5-5", adapterVersion: "1", cliVersion: "2.1.0",
                                                 level: .unavailable,
                                                 steps: [ProbeStepResult(step: "streaming", passed: false, score: "0/1", detail: "401 for key \(key)")],
                                                 declaredContext: nil, probedAt: Date()))
        // A route the store holds whose model is the key (priced, so stored): the raw route holds it, no drawn row does.
        try s.w.store.setPriceRow(PriceRow(provider: "anthropic", model: key, inPerMTok: 1, outPerMTok: 2, setBy: "owner"))
        try s.w.store.setRoute(ModelRoute(companyId: co, scope: .company, subject: "", modelClass: "fast", provider: "anthropic", model: key))
        await s.billing.reload()
        await s.billing.setRoute(scope: .company, subject: "", modelClass: .deep, target: "openai/\(key)")
        let g = await s.gate()
        #expect(s.billing.shownError(.models, gate: g) == .withheldLine)
        #expect(s.billing.capRows(g).first { $0.provider.text == "anthropic" }?.key.text == "Key set")
        #expect(s.billing.capRows(g).first { $0.provider.text == "openai" }?.key.text == "Key not set")
        #expect(s.billing.probeRows(g).first?.steps.first?.detail == .withheldLine)
        #expect(s.billing.routeRows(g).map(\.target) == [.withheldLine])
        #expect(s.billing.agentRoutes(s.w.eng.id, gate: g).last?.target == .withheldLine)

        // Everything a view can draw, projection by projection.
        let b = s.billing
        let drawn: [String: Any] = [
            "mode": b.mode, "preset": b.preset, "errors": Pane.allCases.map { b.shownError($0, gate: g) as Any }, "modeLine": b.modeLine(g),
            "policyLine": b.policyLine(g), "capRows": b.capRows(g), "routeRows": b.routeRows(g), "probeRows": b.probeRows(g),
            "agentRoutes": b.agentRoutes(s.w.eng.id, gate: g), "spendRows": s.w.model.budget?.shownProviderSpend(g) as Any,
            "presets": b.presets(g), "roleChoices": b.roleChoices(g).map(\.shown), "agentChoices": b.agentChoices(g).map(\.shown),
        ]
        let dump = drawn.map { $0.key + "=" + Self.dump($0.value) }.joined(separator: "\n")
        #expect(!dump.isEmpty && dump.contains("claude-opus-5-5"), "the dump reads the model")
        #expect(!dump.contains(key) && !dump.contains(String(key.suffix(24))), "no form of the key is drawn")
        // The drawn rows carry no raw record (an `EntityID` is identity only and never prints its text).
        func labels(_ v: Any) -> [String] { Mirror(reflecting: v).children.compactMap(\.label) }
        #expect(labels(try #require(b.routeRows(g).first)) == ["id", "read", "scope", "modelClass", "target"])
        #expect(labels(try #require(b.probeRows(g).first)) == ["id", "target", "level", "levelLabel", "steps", "date"])
        #expect(labels(try #require(b.capRows(g).first)) == ["id", "provider", "key", "keySet", "caps", "today", "month"])
        #expect(labels(try #require(b.probeRows(g).first?.steps.first)) == ["text", "passed", "detail"])
        #expect(labels(try #require(b.agentRoutes(s.w.eng.id, gate: g).first)) == ["modelClass", "target", "scopeLine", "probedAgent"])
        #expect(labels(try #require(b.presets(g).first)) == ["name", "lines", "current", "reminder"])
    }

    typealias Pane = BillingModel.Pane

    /// Every value reachable from `value`'s stored properties, depth-first, except the store and the vault it reads through.
    static func dump(_ value: Any, depth: Int = 0) -> String {
        guard depth < 8 else { return "" }
        let mirror = Mirror(reflecting: value)
        if mirror.children.isEmpty { return String(describing: value) }
        return mirror.children.map { child -> String in
            let label = child.label ?? ""
            if ["store", "_store", "vault", "_vault", "_$observationRegistrar", "afterChange", "_afterChange"].contains(label) { return "" }
            return label + "=" + dump(child.value, depth: depth + 1)
        }.joined(separator: "\n")
    }
}
