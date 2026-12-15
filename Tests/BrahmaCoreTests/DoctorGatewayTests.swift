import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan X1 Task 17: the doctor's `gateway` item (the running engine's loopback port and each provider's key count; `fail` when
/// the engine runs without its gateway) and `model-prices` (every model refused as unpriced, or reported by a gateway turn's
/// `claude` without a price, in the last 7 days; the pinned table's date).
@Suite(.scratch) struct DoctorGatewayTests {
    @Test func passAndFail() async throws {
        let store = try Store.inMemory()
        let root = try tempDir()
        let vault = MemoryVault()
        for name in ["Acme", "Beta", "Gamma"] {
            let c = try store.createCompany(name: name, goal: "g", workspacesRoot: root)
            if name != "Gamma" { try store.setSecret(companyId: c.id, name: "ANTHROPIC_API_KEY", value: "sk-ant-\(name)-0123456789abcdef", isTest: false, vault: vault) }
        }
        let providers = "providers: anthropic (key set in 2 companies), groq (no key), openai (no key), openrouter (no key)"
        let paths = BrahmaPaths(home: try tempDir(), workspaces: root)
        func item() throws -> DoctorItem { try Doctor.gatewayItem(store: store, paths: paths) }
        // No engine: nothing recorded.
        let idle = try item()
        #expect(idle.name == "gateway" && idle.status == .pass)
        #expect(idle.detail == "no engine running (the gateway starts with it); " + providers, "\(idle.detail)")
        // The record is read while an engine holds the data home's lock.
        var engine: OrchestratorLock? = try OrchestratorLock.acquire(paths: paths)
        // X1-51: held with nothing recorded (an engine starting, or a restore or probe holding the lock): named as either.
        #expect(try item() == DoctorItem(name: "gateway", status: .pass,
                                         detail: "the engine or another Brahma operation holds the data home (no gateway recorded); " + providers))
        try store.setGatewayStatus(.listening(port: 51234))
        #expect(try item() == DoctorItem(name: "gateway", status: .pass, detail: "listening on 127.0.0.1:51234; " + providers))
        try store.setGatewayStatus(.notRunning("the model gateway did not start: bind refused"))
        #expect(try item() == DoctorItem(name: "gateway", status: .fail,
                                         detail: "the model gateway did not start: bind refused; API and routed turns wait, subscription turns are unaffected; " + providers))
        // X1-46: an engine that died without its shutdown (SIGKILL, a crash, the second ^C's exit, a failed start) left its record;
        // with no engine holding the lock the record is stale and ignored.
        withExtendedLifetime(engine) {}
        engine = nil
        #expect(try store.gatewayStatus() != nil, "the stale record is still there")
        #expect(try item() == idle, "no engine holds the lock: no engine running")
        try store.setGatewayStatus(.listening(port: 51234))
        #expect(try item() == idle)
        // A key in one company and a provider with no key secret.
        #expect(Doctor.gatewayItem(status: .listening(port: 1), providers: [("openrouter", 1), ("lan", nil)]).detail
                == "listening on 127.0.0.1:1; providers: openrouter (key set in 1 company), lan (no key secret)")

        // The engine records its gateway at its start (here none: the host's start error, else "not running") and clears it at
        // its shutdown.
        try store.setGatewayStatus(nil)
        let world = try World(store: store, gatewayProblem: "bind refused")
        try await world.orchestrator.startForTest()
        #expect(try store.gatewayStatus() == .notRunning("the model gateway did not start: bind refused"))
        await world.orchestrator.shutdown(bound: .seconds(5))
        #expect(try store.gatewayStatus() == nil)
        let plain = try World(store: store)
        try await plain.orchestrator.startForTest()
        #expect(try store.gatewayStatus() == .notRunning("the model gateway is not running"))
        await plain.orchestrator.shutdown(bound: .seconds(5))
    }

    @Test func unpricedModelsNamed() throws {
        let store = try Store.inMemory()
        let c = try store.createCompany(name: "Acme", goal: "g", workspacesRoot: try tempDir())
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let pinned = "pinned prices as of \(PriceBook.pinnedOn)"
        #expect(try Doctor.modelPricesItem(store: store, now: now)
                == DoctorItem(name: "model-prices", status: .pass, detail: "every model gateway turns used in the last 7 days is priced; \(pinned)"))

        // The meter records what it refuses as unpriced.
        try store.setProviderCaps(ProviderCaps(monthlyUSD: 10), companyId: c.id, provider: "openrouter")
        let meter = GatewayMeter(store: store, prices: { PriceBook(owner: []) }, clock: { now.addingTimeInterval(-3600) }, log: { _ in })
        let grant = TurnGrant(turnId: "t-1", companyId: c.id, agentId: "a-1", itemId: nil, provider: "openrouter",
                              aliases: ["brahma-standard": .init(provider: "openrouter", model: "x/unpriced")], passThroughFamilies: [])
        #expect(throws: GatewayError.self) { _ = try meter.reserve(grant, model: "brahma-standard", maxTokens: 10, body: Data("{}".utf8)) }
        // Older than 7 days: not named.
        try store.recordUnpricedRefusal(provider: "groq", model: "old-model", at: now.addingTimeInterval(-8 * 86_400))
        // Gateway turns' init models: a Claude id with no price is named; a priced one, an alias and a subscription turn are not.
        let agent = try store.hire(companyId: c.id, name: "eng", role: "eng", model: "sonnet")
        func turn(_ id: String, route: AuthRoute, provider: String?, initModel: String, daysAgo: Double = 1) throws {
            var t = Turn(id: id, agentId: agent.id, companyId: c.id, startedAt: now.addingTimeInterval(-daysAgo * 86_400), endedAt: nil,
                         outcome: .succeeded, summary: nil, costUSD: nil)
            t.authRoute = route.rawValue; t.provider = provider; t.initModel = initModel
            try store.writer.write { db in try t.insert(db) }
        }
        try turn("t1", route: .gateway, provider: "anthropic", initModel: "claude-sonnet-9-9")
        try turn("t2", route: .gateway, provider: "anthropic", initModel: "claude-sonnet-5-5")
        try turn("t3", route: .gateway, provider: "openrouter", initModel: "brahma-standard")
        try turn("t4", route: .subscription, provider: nil, initModel: "claude-mystery-1")
        try turn("t5", route: .gateway, provider: "anthropic", initModel: "claude-ancient-1", daysAgo: 9)
        let warned = try Doctor.modelPricesItem(store: store, now: now)
        #expect(warned.status == .warn)
        #expect(warned.detail == "refused as unpriced: openrouter/x/unpriced; reported by gateway turns without a price: anthropic/claude-sonnet-9-9 "
                + "(brahma settings model-price <provider>/<model> <usd-in> <usd-out>); \(pinned)", "\(warned.detail)")
        // Priced since: no longer named.
        try store.setPriceRow(PriceRow(provider: "openrouter", model: "x/unpriced", inPerMTok: 1, outPerMTok: 2, setBy: "owner"))
        try store.setPriceRow(PriceRow(provider: "anthropic", model: "claude-sonnet-9-9", inPerMTok: 1, outPerMTok: 2, setBy: "owner"))
        #expect(try Doctor.modelPricesItem(store: store, now: now).status == .pass)
    }
}
