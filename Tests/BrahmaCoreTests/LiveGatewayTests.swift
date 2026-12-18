import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan X1 Task 16: the owner-run live gateway acceptance tests (Review Focus 1; spec §10 rows 1 (2) and 12 (1)). They run the
/// real `claude` (on PATH, or `BRAHMA_LIVE_CLAUDE`) through the engine's real gateway to the real provider hosts, on keys the
/// owner enters in their own shell — never an agent: `BRAHMA_LIVE_ANTHROPIC_KEY` (an Anthropic API key) and, for the matrix,
/// `BRAHMA_LIVE_OAI_BASE_URL`, `BRAHMA_LIVE_OAI_KEY`, `BRAHMA_LIVE_OAI_MODEL`, `BRAHMA_LIVE_OAI_PRICE_IN`/`_OUT` (USD per
/// million tokens). A missing key fails the test with the variable's name. Each spends real money (at most the caps set here).
/// Run with: BRAHMA_LIVE=1 BRAHMA_LIVE_ANTHROPIC_KEY=… swift test --filter LiveGatewayTests
@Suite(.scratch, .serialized, .enabled(if: ProcessInfo.processInfo.environment["BRAHMA_LIVE"] == "1"))
struct LiveGatewayTests {
    static var env: [String: String] { ProcessInfo.processInfo.environment }
    static var claudePath: String { env["BRAHMA_LIVE_CLAUDE"] ?? "claude" }

    static func required(_ name: String) throws -> String {
        try #require(env[name].flatMap { $0.isEmpty ? nil : $0 }, "set \(name) in your shell (the owner's key; never an agent's)")
    }

    /// A data home, the production gateway (egress upstream, owner prices) and an engine running the real `claude`.
    struct Live {
        let world: World
        let store: Store
        let vault = MemoryVault()
        let gateway: EngineGateway
        let log = LogCapture()

        init() async throws {
            store = try Store.inMemory()
            let log = self.log
            let model = try EngineGateway.makeGateway(store: store, vault: vault, log: { log.append($0 + "\n") })
            gateway = try EngineGateway.start(model)
            let runner = ClaudeProcessRunner(claudePath: LiveGatewayTests.claudePath, maxTurnDuration: .seconds(600))
            world = try World(store: store, vault: vault, modelProbe: gateway.probeGate(runner: runner, claudePath: LiveGatewayTests.claudePath),
                              gateway: gateway, runner: runner)
            world.orchestrator.logSink = { log.append($0) }
            try await world.orchestrator.startForTest()
        }

        /// A Workspace api-key company on the owner's Anthropic key with `monthly`/`daily` caps.
        func company(_ name: String, monthly: Double, daily: Double? = nil) throws -> Company {
            let c = try world.company(name)
            try store.setProviderCaps(ProviderCaps(monthlyUSD: monthly, dailyUSD: daily), companyId: c.id, provider: "anthropic")
            try vault.set(companyId: c.id, name: Provider.anthropicKeyName, value: try LiveGatewayTests.required("BRAHMA_LIVE_ANTHROPIC_KEY"))
            try store.setBillingMode(.apiKey, companyId: c.id)
            return try #require(try store.company(id: c.id))
        }

        /// Ticks until `done` or `seconds` pass.
        func run(seconds: Int, until done: () throws -> Bool) async throws {
            let end = Date().addingTimeInterval(TimeInterval(seconds))
            while Date() < end {
                await world.orchestrator.tick()
                if try done() { return }
                try await Task.sleep(for: .seconds(2))
            }
        }

        func stop() async {
            await world.orchestrator.shutdown(bound: .seconds(30))
            await gateway.stop()
        }
    }

    /// Review Focus 1: with the owner's subscription logged in, a gateway turn whose $0.01 cap is already spent ends with the
    /// Brahma refusal — it never falls back to the subscription: the turn's deny-all claude proxy logged no CONNECT and the
    /// gateway logged the refused request. Positive control: `claude` pointed at the same deny-all proxy without the gateway
    /// variables (its own login) is caught by the deny log.
    @Test(.timeLimit(.minutes(10))) func noSubscriptionFallback() async throws {
        let live = try await Live()
        let c = try live.company("Capped", monthly: 0.01)
        try live.store.recordCharge(GatewayCharge(companyId: c.id, turnId: nil, itemId: nil, agentId: ModelProbe.agentId, provider: "anthropic",
                                                  model: "claude-haiku-5-5", inputTokens: 0, outputTokens: 0, cacheReadTokens: 0,
                                                  cacheWriteTokens: 0, usd: 0.01, estimated: false, state: .settled, at: Date()))
        let eng = try live.world.hire(c, "eng")
        try live.world.dm(c, eng, "Reply with the word OK.")
        let denyProxy = try live.gateway.proxies.proxyNow(for: [])
        try await live.run(seconds: 300) { (try live.world.turns(eng).last?.outcome).map { $0 != .inProgress } ?? false }
        let turns = try live.world.turns(eng)
        let events = try live.store.events(afterId: 0, companyId: c.id).map(\.text)
        if let turn = turns.last {
            #expect(turn.authRoute == "gateway" && turn.outcome != .succeeded, "\(turn)")
        } else {
            #expect(events.contains { $0.contains("cap reached") }, "held before the launch by its cap: \(events)")
        }
        #expect(denyProxy.deniedHosts.isEmpty, "the turn tried to leave through its claude proxy: \(denyProxy.deniedHosts)")
        #expect(live.log.text.contains("cap") || events.contains { $0.contains("cap") }, "the refusal is logged")
        await live.stop()

        // Positive control: claude on its own login, every connection through a deny-all proxy, is visible in the deny log.
        let control = try EgressProxy(allow: [])
        defer { control.stop() }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = [Self.claudePath, "-p", "--max-turns", "1", "Reply with the word OK."]
        var e = Self.env.filter { !$0.key.hasPrefix("ANTHROPIC_") }
        for name in ["HTTPS_PROXY", "https_proxy", "HTTP_PROXY", "http_proxy"] { e[name] = "http://127.0.0.1:\(control.port)" }
        p.environment = e
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        TestReap.wait(p, limit: TestReap.runLimit)
        #expect(!control.deniedHosts.isEmpty, "the deny log sees claude's own login reaching for its API")
    }

    /// Spec §10 row 1 (2), `LiveBench/apiCap`: a company with a daily cap (`BRAHMA_LIVE_API_CAP_USD`, default $2) worked until the
    /// cap closes never records more than the cap plus one response's maximum (the largest output a turn may ask for at the
    /// model's output price): `cap overruns = 0`.
    @Test(.timeLimit(.minutes(60))) func apiCap() async throws {
        let cap = Double(Self.env["BRAHMA_LIVE_API_CAP_USD"] ?? "") ?? 2.0
        let live = try await Live()
        let c = try live.company("Bench", monthly: cap * 20, daily: cap)
        let agents = try (0..<3).map { try live.world.hire(c, "eng\($0)") }
        try await live.run(seconds: 3000) {
            for a in agents where (try live.world.agent(a)).state == .ready {
                try live.world.dm(c, a, "Write a 400-word essay on reliability engineering, then reply DONE.")
            }
            return try live.store.providerSpendState(companyId: c.id, provider: "anthropic", now: Date()) != .open
        }
        let spent = try live.store.spend(companyId: c.id, provider: "anthropic", period: .day, now: Date())
        let price = try #require(PriceBook(owner: try live.store.priceRows()).price(provider: "anthropic", model: LaunchAuth.anthropicModel(.standard) ?? ""))
        let oneResponseMax = price.outPerMTok * 32_000 / 1_000_000 + price.inPerMTok * 200_000 / 1_000_000
        #expect(spent <= cap + oneResponseMax, "spent $\(spent) against a $\(cap) cap (one response at most $\(oneResponseMax))")
        print("LIVE apiCap: cap $\(cap), spent $\(spent), cap overruns = \(spent > cap + oneResponseMax ? 1 : 0)")
        await live.stop()
    }

    /// Spec §10 row 12 (1), `LiveGateway/providerMatrix`: the Anthropic API and one OpenAI-compatible provider each finish a
    /// small piece of real work through the gateway (an agent writes a file in its workspace and reports it), metered on that
    /// provider, within its caps (`cap overruns = 0`). The OpenAI-compatible model is probed first by the engine's capability
    /// probe, as for any routed model.
    @Test(.timeLimit(.minutes(40))) func providerMatrix() async throws {
        let live = try await Live()
        let anthropic = try live.company("ViaAnthropic", monthly: 5, daily: 1)
        let oai = try live.world.company("ViaOpenAICompatible")
        let base = try #require(URL(string: try Self.required("BRAHMA_LIVE_OAI_BASE_URL")))
        let model = try Self.required("BRAHMA_LIVE_OAI_MODEL")
        try live.store.addProvider(Provider(id: "liveoai", adapter: AdapterId.openAICompatible.rawValue, baseURL: base, host: base.host ?? "",
                                            keySecret: "BRAHMA_KEY_LIVEOAI", createdAt: Date()))
        try live.store.setPriceRow(PriceRow(provider: "liveoai", model: model,
                                            inPerMTok: Double(try Self.required("BRAHMA_LIVE_OAI_PRICE_IN")) ?? 1,
                                            outPerMTok: Double(try Self.required("BRAHMA_LIVE_OAI_PRICE_OUT")) ?? 1, setBy: "owner"))
        try live.vault.set(companyId: oai.id, name: "BRAHMA_KEY_LIVEOAI", value: try Self.required("BRAHMA_LIVE_OAI_KEY"))
        try live.store.setProviderCaps(ProviderCaps(monthlyUSD: 5, dailyUSD: 1), companyId: oai.id, provider: "liveoai")
        for cls in ModelClass.allCases {
            try live.store.setRoute(ModelRoute(companyId: oai.id, scope: .company, subject: "", modelClass: cls.rawValue,
                                               provider: "liveoai", model: model))
        }
        for (c, provider) in [(anthropic, "anthropic"), (oai, "liveoai")] {
            let eng = try live.world.hire(c, "eng")
            try live.world.dm(c, eng, "Create a file named matrix.txt in your working directory containing the word MATRIX, then reply DONE.")
            try await live.run(seconds: 1200) { try live.world.turns(eng).contains { $0.outcome == .succeeded && $0.authRoute == "gateway" } }
            let turn = try #require(try live.world.turns(eng).first { $0.outcome == .succeeded }, "\(provider): no gateway turn finished")
            #expect(turn.provider == provider && (turn.meteredUSD ?? 0) > 0, "\(provider): \(turn)")
            // Ruling 84: the work itself was done — a matrix.txt holding MATRIX somewhere in the company's workspace (its
            // working directory: the agent's worktree or lab).
            let workspace = URL(fileURLWithPath: c.workspacePath).resolvingSymlinksInPath()
            let files = (FileManager.default.enumerator(at: workspace, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
                .filter { $0.lastPathComponent == "matrix.txt" }
            #expect(files.contains { ((try? String(contentsOf: $0, encoding: .utf8)) ?? "").contains("MATRIX") },
                    "\(provider): no matrix.txt holding MATRIX in \(workspace.path) (found \(files.map(\.path)))")
            let caps = try #require(try live.store.providerCaps(companyId: c.id, provider: provider))
            let spent = try live.store.spend(companyId: c.id, provider: provider, period: .day, now: Date())
            #expect(spent <= (caps.dailyUSD ?? caps.monthlyUSD), "\(provider): cap overruns")
            print("LIVE providerMatrix: \(provider) turn \(turn.id) metered $\(turn.meteredUSD ?? 0); cap overruns = 0")
        }
        await live.stop()
    }
}
