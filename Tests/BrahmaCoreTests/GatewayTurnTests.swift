import Testing
import Foundation
import GRDB
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan X1 Task 14: gateway turns in the live engine — an in-process orchestrator (`World`, the fake turn runner) with a real
/// `ModelGateway` bound on loopback in front of a `FakeUpstream` (no network, no real `claude`). A held turn's `claude` is played
/// by the test: it calls the gateway with the turn's own token, as the CLI would (`ANTHROPIC_BASE_URL`/`ANTHROPIC_API_KEY`).
@Suite(.scratch, .serialized) struct GatewayTurnTests {
    static let ok = FakeUpstream.json(200, #"{"type":"message","usage":{"input_tokens":1000,"output_tokens":2000}}"#)
    static let sonnet = "claude-sonnet-5-5"

    /// The world, its vault and the started gateway.
    struct Rig {
        let world: World
        let vault = MemoryVault()
        let upstream: FakeUpstream
        let gateway: EngineGateway

        init(_ script: [FakeUpstream.Reply] = [GatewayTurnTests.ok], probing: Bool = false, presence: OwnerPresence = .present) async throws {
            let store = try Store.inMemory()
            upstream = FakeUpstream(script)
            let meter = GatewayMeter(store: store, prices: { PriceBook(owner: []) }, clock: { Date() })
            let model = ModelGateway(registry: TurnTokenRegistry(), providers: { try store.provider(id: $0) },
                                     isTestSecret: { try store.isTestSecret(companyId: $0, name: $1) },
                                     alert: ModelGateway.engineAlerts(store: store, log: { _ in }), upstream: upstream, vault: vault,
                                     meter: meter)
            gateway = try EngineGateway.start(model)
            // The probe seam with a fixed CLI fingerprint (no `claude` here); its runner never runs in these tests.
            let probeGate = probing ? ModelProbeGate(gateway: model, runner: FakeTurnRunner(), claudePath: "claude", baseURL: gateway.baseURL,
                                                     claudeProxy: { _ in "http://127.0.0.1:1" }, fingerprint: CLIVersion().fingerprint) : nil
            world = try World(store: store, vault: vault, modelProbe: probeGate, gateway: gateway, ownerPresence: presence)
            try await world.orchestrator.startForTest()
        }

        var store: Store { world.store }

        /// A Workspace company with an agent, its anthropic key and caps, on `billing`.
        func company(_ billing: BillingMode, name: String = "Acme") throws -> (Company, Agent) {
            let c = try world.company(name)
            try store.setProviderCaps(ProviderCaps(monthlyUSD: 100), companyId: c.id, provider: "anthropic")
            try vault.set(companyId: c.id, name: Provider.anthropicKeyName, value: AnthropicFixture.key)
            try store.setBillingMode(billing, companyId: c.id)
            let agent = try world.hire(c, "eng")
            return (try #require(try store.company(id: c.id)), agent)
        }

        /// One `claude` request to the gateway with `token`, on a fresh loopback connection.
        func call(_ token: String, model: String = GatewayTurnTests.sonnet) async throws -> TestResponse {
            let fd = try Self.connect(gateway.port)
            let peer = TestPeer(fd: fd)
            defer { peer.close() }
            let body = #"{"model":"\#(model)","max_tokens":16,"messages":[{"role":"user","content":"hi"}]}"#
            await peer.write(rawRequest(token: token, body: body, extra: ["X-Claude-Code-Session-Id: s-1"], host: "127.0.0.1:\(gateway.port)"))
            return try await peer.readResponse()
        }

        static func connect(_ port: UInt16) throws -> Int32 {
            let fd = socket(AF_INET, Int32(SOCK_STREAM), 0)
            guard fd >= 0 else { throw POSIXError(.EMFILE) }
            var addr = sockaddr_in()
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = port.bigEndian
            addr.sin_addr.s_addr = inet_addr("127.0.0.1")
            let ok = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
            guard ok == 0 else { Darwin.close(fd); throw POSIXError(.ECONNREFUSED) }
            return fd
        }

        /// One tick; returns the request of the turn it started once the fake runner has it (the turn may be held).
        func launch(_ agent: Agent, count: Int) async throws -> TurnRequest {
            await world.orchestrator.tick()
            #expect(await eventually { world.fake.requests.filter { $0.agent.id == agent.id }.count >= count }, "no turn \(count) started")
            return try #require(world.fake.requests.filter { $0.agent.id == agent.id }.last)
        }

        func settle() async throws { try await world.orchestrator.waitUntilIdle(timeout: .seconds(testPatience)) }

        func turns(_ a: Agent) throws -> [Turn] { try world.turns(a) }

        func stop() async { gateway.gateway.stop(); await gateway.proxies.stopAll() }
    }

    /// An api-key company's turn runs through the gateway: the launch carries the gateway's base URL, the turn's token, its
    /// claude proxy and config dir, and on Workspace the engine's prefix; the turn row says `gateway`, its `meteredUSD` is the
    /// gateway's charges, `costLE` and `costUSD` are nil, and the subscription's calibration is untouched.
    @Test func apiKeyCompanyRunsThroughGateway() async throws {
        let rig = try await Rig()
        defer { Task { await rig.stop() } }
        let (c, eng) = try rig.company(.apiKey)
        let calibrationBefore = try rig.store.usageCalibration()
        let hold = Gate()
        rig.world.fake.script("eng", FakeTurnRunner.Script(gate: hold))
        try rig.world.dm(c, eng)
        let request = try await rig.launch(eng, count: 1)
        let launch = try #require(request.gateway, "not a gateway turn")
        #expect(launch.baseURL == rig.gateway.baseURL)
        #expect(GatewayToken.isWellFormed(launch.token.value))
        #expect(launch.aliases.isEmpty, "no route: Anthropic pass-through")
        #expect(ClaudeGatewayCompile.loopbackPort(launch.claudeProxy, path: "") != nil)
        #expect(launch.configDir == (try GatewayConfigDir.directory(paths: rig.world.paths, agentId: eng.id)).path)
        let prefix = try #require(request.shellPrefix)
        #expect(ClaudeGatewayCompile.isGatewayShellPrefix(prefix) && FileManager.default.fileExists(atPath: prefix))
        let served = try await rig.call(launch.token.value)
        #expect(served.status == 200, "\(served.text)")
        hold.open()
        try await rig.settle()
        // The answer reaches the caller before its charge settles, so the turn may have closed first (`correctClosedTurn`).
        #expect(await eventually { (try? rig.store.writer.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM gatewayCharge WHERE state = 'reserved'") }) == 0 }, "the charge never settled")
        let turn = try #require(try rig.turns(eng).last)
        #expect(turn.outcome == .succeeded)
        #expect(turn.authRoute == "gateway" && turn.runtime == "claude")
        #expect(turn.provider == "anthropic" && turn.routedModel == Self.sonnet)
        #expect(turn.initModel == request.agent.model, "Task 17: the model claude reported at init, for the doctor's model-prices")
        let charged = try await rig.store.writer.read { db in
            try Double.fetchOne(db, sql: "SELECT SUM(usd) FROM gatewayCharge WHERE turnId = ?", arguments: [turn.id])
        }
        #expect(charged != nil && turn.meteredUSD == charged && (turn.meteredUSD ?? 0) > 0)
        #expect(turn.costLE == nil && turn.costUSD == nil, "the CLI's own figure is never the bill")
        #expect(try rig.store.usageCalibration() == calibrationBefore)
        #expect(!FileManager.default.fileExists(atPath: prefix), "the turn's prefix is removed at its end")
    }

    /// A company whose network is closed: a gateway turn is an open one all the same, and a shell command of it is judged by its text.
    @Test func aGatewayTurnOfAClosedCompanyKeepsTheRule() async throws {
        let rig = try await Rig()
        defer { Task { await rig.stop() } }
        let (c, eng) = try rig.company(.apiKey)
        var patch = SandboxPatch.network(closed: true)
        patch.profile = .sandboxed
        try rig.store.updateSandbox(companyId: c.id, patch, userHome: rig.world.userHome)
        rig.world.fake.script("eng", FakeTurnRunner.Script(make: { r in
            [.initialized(sessionId: r.agent.sessionId, model: "sonnet"), .toolCall(name: "Bash", input: ["command": .string("npm test")]),
             .result(TurnResult(isError: false, subtype: "success", text: "done", costUSD: 0.01, apiErrorStatus: nil, sessionId: r.agent.sessionId))]
        }))
        try rig.world.dm(c, eng)
        let request = try await rig.launch(eng, count: 1)
        try await rig.settle()
        #expect(request.gateway != nil && request.sandbox?.network == NetworkScope.none, "a gateway turn without a host")
        #expect(request.postToolHook?.args.contains("--closed") == false)
        #expect(try rig.world.agent(eng).taintSources == "bash: npm test")
    }

    /// The token ends with its turn: the next call with it is refused 401, and no live token is left.
    @Test func tokenRevokedAtTurnEnd() async throws {
        let rig = try await Rig()
        defer { Task { await rig.stop() } }
        let (c, eng) = try rig.company(.apiKey)
        let hold = Gate()
        rig.world.fake.script("eng", FakeTurnRunner.Script(gate: hold))
        try rig.world.dm(c, eng)
        let token = try #require(try await rig.launch(eng, count: 1).gateway?.token.value)
        #expect(rig.gateway.registry.liveTokens == 1)
        #expect(try await rig.call(token).status == 200)
        hold.open()
        try await rig.settle()
        #expect(rig.gateway.registry.liveTokens == 0)
        #expect(try await rig.call(token).status == 401)
        #expect(rig.upstream.requests.count == 1, "the refused call never left the gateway")
    }

    /// The owner's stop revokes every token at once: a gateway request of a turn in flight gets 401 on its next call.
    @Test func stopRevokesTokens() async throws {
        let rig = try await Rig()
        defer { Task { await rig.stop() } }
        let (c, eng) = try rig.company(.apiKey)
        let hold = Gate()
        rig.world.fake.script("eng", FakeTurnRunner.Script(gate: hold))
        try rig.world.dm(c, eng)
        let token = try #require(try await rig.launch(eng, count: 1).gateway?.token.value)
        #expect(try await rig.call(token).status == 200)
        // `brahma stop`: the stop row; the next tick enforces it (its observers run detached).
        try await rig.store.writer.write { db in
            try db.execute(sql: "INSERT INTO engineStop(id, since, \"by\") VALUES (1, ?, 'owner')", arguments: [Date()])
        }
        await rig.world.orchestrator.tick()
        #expect(await eventually { rig.gateway.registry.liveTokens == 0 })
        #expect(try await rig.call(token).status == 401)
        hold.open()
        try await rig.settle()
        #expect(rig.upstream.requests.count == 1)
    }

    /// A fallback company: a rejected rate-limit event closes the subscription; the next turn runs on the key through the
    /// gateway (in a fresh session); the first new turn after the reset is on the subscription again (fresh again).
    @Test func fallbackSwitchesWhenGateCloses() async throws {
        let rig = try await Rig()
        defer { Task { await rig.stop() } }
        let (c, eng) = try rig.company(.fallback)
        // A short window, so the session is still warm after the reset: the auth switch alone makes the turn start fresh.
        let resets = rig.world.clock.now.addingTimeInterval(120)
        let limited = RateLimitInfo(status: "rejected", resetsAt: resets, rateLimitType: "five_hour", isUsingOverage: false,
                                    fiveHourUtilization: 1, sevenDayUtilization: 0.2, observedAt: rig.world.clock.now)
        rig.world.fake.script("eng", FakeTurnRunner.Script(make: { r in
            [.initialized(sessionId: r.agent.sessionId, model: r.agent.model), .rateLimit(limited)] + FakeTurnRunner.success(r).dropFirst()
        }))
        try rig.world.dm(c, eng)
        let first = try await rig.launch(eng, count: 1)
        try await rig.settle()
        #expect(first.gateway == nil, "the subscription was open")
        #expect(try rig.store.latestRateLimit()?.status == "rejected")

        try rig.world.dm(c, eng, "and the next thing")
        let second = try await rig.launch(eng, count: 2)
        try await rig.settle()
        #expect(second.gateway != nil, "the subscription is closed: the key")
        // `brahma why` does not blame the subscription's gate while the company runs on its key (fix round 1).
        #expect(!(try rig.store.stallReport(companyId: c.id, now: rig.world.clock.now)).reasons.contains { $0.contains("usage limit (5-hour)") })
        #expect(second.agent.sessionStarted == false, "a fresh session, never --resume across auth routes")

        rig.world.clock.advance(121)
        try rig.world.dm(c, eng, "after the reset")
        let third = try await rig.launch(eng, count: 3)
        try await rig.settle()
        #expect(third.gateway == nil, "the subscription reopened")
        let turns = try rig.turns(eng)
        #expect(turns.map(\.authRoute) == ["subscription", "gateway", "subscription"])
        #expect(turns[1].freshSessionReason == "new gateway config dir", "\(turns.map(\.freshSessionReason))")
        #expect(turns[2].freshSessionReason == "auth route changed (gateway to subscription)", "\(turns.map(\.freshSessionReason))")
        #expect(third.agent.sessionStarted == false)
        #expect(third.agent.sessionId != second.agent.sessionId, "a new session, never the gateway one resumed")
    }

    /// A gateway turn's rate-limit events (and a 429 it ends on) are never the subscription's: nothing is saved, and a
    /// subscription company beside it keeps launching.
    @Test func gatewayRateLimitEventsIgnored() async throws {
        let rig = try await Rig()
        defer { Task { await rig.stop() } }
        let (c, eng) = try rig.company(.apiKey)
        let rejected = RateLimitInfo(status: "rejected", resetsAt: rig.world.clock.now.addingTimeInterval(3600), rateLimitType: "five_hour",
                                     isUsingOverage: false, fiveHourUtilization: 1, sevenDayUtilization: 1, observedAt: rig.world.clock.now)
        rig.world.fake.script("eng", FakeTurnRunner.Script(make: { r in
            [.initialized(sessionId: r.agent.sessionId, model: r.agent.model), .rateLimit(rejected),
             .result(TurnResult(isError: true, subtype: "error_during_execution", text: "Brahma: gateway busy", costUSD: nil,
                                apiErrorStatus: 429, sessionId: r.agent.sessionId))]
        }))
        try rig.world.dm(c, eng)
        let request = try await rig.launch(eng, count: 1)
        try await rig.settle()
        #expect(request.gateway != nil)
        #expect(try rig.store.latestRateLimit() == nil, "nothing reached the subscription's usage state")
        // Fix round 1: the 429 is a failure with the normal back-off, never a usage hold the key-billed company would release at
        // once: the next ticks start no turn.
        let held = try rig.world.agent(eng)
        guard case .retry? = held.blocker else { Issue.record("not backing off: \(held.state) \(String(describing: held.blocker))"); return }
        #expect(try rig.turns(eng).last?.outcome == .failed)
        try rig.world.dm(c, eng, "again")
        await rig.world.orchestrator.tick()
        try await rig.settle()
        await rig.world.orchestrator.tick()
        try await rig.settle()
        #expect(rig.world.fake.requests.filter { $0.agent.id == eng.id }.count == 1, "no relaunch storm")
        // A subscription company still runs.
        let other = try rig.world.company("Other")
        let sub = try rig.world.hire(other, "dev")
        try rig.world.dm(other, sub)
        let subRequest = try await rig.launch(sub, count: 1)
        try await rig.settle()
        #expect(subRequest.gateway == nil)
        #expect(try rig.turns(sub).last?.outcome == .succeeded)
    }

    /// A provider that takes no key, has no credit left or does not answer is its company's matter: that company's owner reads
    /// which one it is, and no other company waits.
    @Test(arguments: [("Credit balance is too low", 400, "refuses the turns of @eng: its key (ANTHROPIC_API_KEY)"), ("API Error: 503", 503, "does not answer the turns of @eng")])
    func aProvidersFailureIsItsCompanysAlone(_ said: String, _ status: Int, _ told: String) async throws {
        let rig = try await Rig()
        defer { Task { await rig.stop() } }
        let (c, eng) = try rig.company(.apiKey)
        let other = try rig.world.company("Other"), cto = try rig.world.hire(other, "cto")
        func alerts(_ c: Company) throws -> [Ask] { try rig.store.asks(companyId: c.id).filter { $0.kind == .engineAlert } }
        let failing = FakeTurnRunner.Script(make: { r in
            [.initialized(sessionId: r.agent.sessionId, model: "m"),
             .result(TurnResult(isError: true, subtype: "error_during_execution", text: said, costUSD: nil, apiErrorStatus: status, sessionId: r.agent.sessionId))]
        })
        rig.world.fake.script("eng", failing, failing, failing, failing)
        try rig.world.dm(c, eng)
        for n in 1...4 {
            await rig.world.orchestrator.tick()
            try #require(try rig.store.engineHold() == nil, "before turn \(n)")
            _ = try await rig.launch(eng, count: n)
            try await rig.settle()
            #expect(try rig.turns(eng).last?.infra == true, "turn \(n)")
            rig.world.clock.advance(20)
        }
        // The owner reads which provider it is, once.
        let raised = try alerts(c)
        #expect(raised.count == 1 && raised.first?.status == .pendingOwner, "\(raised)")
        let log = try rig.store.events(afterId: 0).filter { $0.kind == .error }
        #expect(log.filter { $0.companyId == c.id && $0.text.contains("the provider anthropic \(told)") }.count == 1, "\(log.map(\.text))")
        // The other company, on the subscription, works on. The provider answers again too: the alert settles itself.
        try rig.world.dm(other, cto)
        _ = try await rig.launch(cto, count: 1)
        try await rig.settle()
        #expect(try rig.store.engineHold() == nil)
        #expect(try rig.turns(cto).last?.outcome == .succeeded)
        #expect(try alerts(other).isEmpty)
        #expect(try rig.turns(eng).last?.outcome == .succeeded)
        #expect(try alerts(c).allSatisfy { $0.status == .answered })
    }

    /// The turn's words in that alert are shortened after a stored value is taken out of them, so no beginning of one stays.
    @Test func aProvidersFailureIsToldWithoutAStoredValue() async throws {
        let rig = try await Rig()
        defer { Task { await rig.stop() } }
        let (c, eng) = try rig.company(.apiKey)
        let start = "Credit balance is too low ", value = "sk_test_crossing_the_cut_0123456789"
        try rig.store.setSecret(companyId: c.id, name: "STRIPE_KEY", value: value, isTest: false, vault: rig.vault)
        let said = start + String(repeating: "x", count: 180 - start.count) + " " + value
        let failing = FakeTurnRunner.Script(make: { r in
            [.initialized(sessionId: r.agent.sessionId, model: "m"),
             .result(TurnResult(isError: true, subtype: "error_during_execution", text: said, costUSD: nil, apiErrorStatus: 400, sessionId: r.agent.sessionId))]
        })
        rig.world.fake.script("eng", failing, failing)
        try rig.world.dm(c, eng)
        for n in 1...2 {
            await rig.world.orchestrator.tick()
            _ = try await rig.launch(eng, count: n)
            try await rig.settle()
            rig.world.clock.advance(20)
        }
        let told = try rig.store.events(afterId: 0).filter { $0.companyId == c.id && $0.text.contains("The last turn said: \(start)") }
        #expect(told.count == 1)
        #expect(told.allSatisfy { !$0.text.contains(value.prefix(12)) }, "\(told.map(\.text))")
    }

    /// Two refusals of the owner's own login in a row hold the engine, whatever a gateway turn did in between.
    @Test func aGatewayTurnSaysNothingAboutTheLogin() async throws {
        let rig = try await Rig()
        defer { Task { await rig.stop() } }
        let (c, eng) = try rig.company(.apiKey)
        let own = try rig.world.company("Own"), cto = try rig.world.hire(own, "cto")
        let refused = FakeTurnRunner.Script(make: { r in
            [.initialized(sessionId: r.agent.sessionId, model: "m"),
             .result(TurnResult(isError: true, subtype: "error_during_execution", text: "Please run /login", costUSD: nil, apiErrorStatus: 401, sessionId: r.agent.sessionId))]
        })
        rig.world.fake.script("cto", refused, refused)
        try rig.world.dm(own, cto)
        _ = try await rig.launch(cto, count: 1)
        try await rig.settle()
        try rig.world.dm(c, eng)
        _ = try await rig.launch(eng, count: 1)
        try await rig.settle()
        #expect(try rig.turns(eng).last?.outcome == .succeeded)
        rig.world.clock.advance(20)
        _ = try await rig.launch(cto, count: 2)
        try await rig.settle()
        await rig.world.orchestrator.tick()
        #expect(try rig.store.engineHold()?.reason == .account)
    }

    /// A launch the auth refuses starts nothing: the agent waits (`usageLimited`), with the reason, and no token is minted.
    @Test func refusedLaunchStartsNothing() async throws {
        let rig = try await Rig()
        defer { Task { await rig.stop() } }
        let (c, eng) = try rig.company(.apiKey)
        try rig.store.setProviderCaps(ProviderCaps(monthlyUSD: 0), companyId: c.id, provider: "anthropic")
        try rig.world.dm(c, eng)
        await rig.world.orchestrator.tick()
        try await rig.settle()
        #expect(rig.world.fake.requests.isEmpty)
        #expect(rig.gateway.registry.liveTokens == 0)
        // The reached cap is the company's usage closure: the agent waits until the reset, and the activity line says why.
        let agent = try rig.world.agent(eng)
        guard case .usageLimit? = agent.blocker else { Issue.record("not held: \(agent.state) \(String(describing: agent.blocker))"); return }
        let events = try await rig.store.writer.read { db in try String.fetchAll(db, sql: "SELECT text FROM activityEvent WHERE companyId = ?", arguments: [c.id]) }
        #expect(events.contains { $0.contains("anthropic monthly cap reached ($0.00 of $0.00); resets ") }, "\(events)")
        // `brahma why` says the same.
        let why = try rig.store.stallReport(companyId: c.id)
        #expect(why.reasons.contains { $0.hasPrefix("anthropic monthly cap reached ($0.00 of $0.00); resets ") }, "\(why.reasons)")
        #expect(!why.reasons.contains { $0.contains("usage limit (5-hour)") })
    }

    /// The first gateway launch of an unprobed (provider, model) queues its probe (requested by the engine) and starts nothing;
    /// the agent waits with the reason. The agent is a gateway agent (its class routed off Anthropic), so a subscription company's
    /// usage gate does not hold it.
    @Test func unprobedRouteQueuesItsProbe() async throws {
        let rig = try await Rig(probing: true)
        defer { Task { await rig.stop() } }
        let (c, eng) = try rig.company(.subscription)
        try rig.store.setPriceRow(PriceRow(provider: "openai", model: "gpt-x", inPerMTok: 1, outPerMTok: 2, setBy: "owner"))
        try rig.store.setProviderCaps(ProviderCaps(monthlyUSD: 10), companyId: c.id, provider: "openai")
        try rig.vault.set(companyId: c.id, name: Provider.keyNamePrefix + "OPENAI", value: OpenAIFixture.key)
        try rig.store.setRoute(ModelRoute(companyId: c.id, scope: .company, subject: "", modelClass: "standard", provider: "openai", model: "gpt-x"))
        // The subscription is closed: the gateway agent is admitted all the same.
        try rig.store.saveRateLimit(RateLimitInfo(status: "rejected", resetsAt: rig.world.clock.now.addingTimeInterval(3600), rateLimitType: "five_hour",
                                                  isUsingOverage: false, fiveHourUtilization: 1, sevenDayUtilization: 0.2,
                                                  observedAt: rig.world.clock.now))
        try rig.world.dm(c, eng)
        await rig.world.orchestrator.tick()
        try await rig.settle()
        #expect(rig.world.fake.requests.isEmpty && rig.gateway.registry.liveTokens == 0)
        let open = try rig.store.openProbeRequests()
        #expect(open.count == 1 && open.first?.provider == "openai" && open.first?.model == "gpt-x" && open.first?.requestedBy == "engine",
                "\(open)")
        let agent = try rig.world.agent(eng)
        guard case .retry? = agent.blocker else { Issue.record("not held: \(agent.state) \(String(describing: agent.blocker))"); return }
        let events = try await rig.store.writer.read { db in try String.fetchAll(db, sql: "SELECT text FROM activityEvent WHERE agentId = ?", arguments: [eng.id]) }
        #expect(events.contains { $0.contains("did not start: model openai/gpt-x is not probed yet") }, "\(events)")
    }

    /// Fix round 1: an explicit `anthropic/<model>` route on a subscription company runs that model (`--model <model>`), on the
    /// subscription; the turn's request and argv carry it.
    @Test func explicitAnthropicRouteRunsItsModel() async throws {
        let rig = try await Rig()
        defer { Task { await rig.stop() } }
        let (c, eng) = try rig.company(.subscription)
        try rig.store.setRoute(ModelRoute(companyId: c.id, scope: .company, subject: "", modelClass: "standard", provider: "anthropic",
                                          model: "claude-opus-5-5"))
        try rig.world.dm(c, eng)
        let request = try await rig.launch(eng, count: 1)
        try await rig.settle()
        #expect(request.gateway == nil)
        #expect(request.mode?.model == "claude-opus-5-5")
        let argv = TurnProfileCompiler.arguments(TurnProfileCompiler.profile(for: request))
        let i = try #require(argv.firstIndex(of: "--model"))
        #expect(argv[i + 1] == "claude-opus-5-5")
        #expect(try rig.turns(eng).last?.authRoute == "subscription")
    }

    /// Fix round 1: a sandboxed fallback turn whose subscription is closed waits for its `+gateway` canary — the refusal's wording
    /// carries the fallback prefix, and the canary is still asked for that key.
    @Test func fallbackSandboxedTurnAsksTheGatewayCanary() async throws {
        let store = try Store.inMemory()
        let upstream = FakeUpstream([Self.ok])
        let vault = MemoryVault()
        let meter = GatewayMeter(store: store, prices: { PriceBook(owner: []) }, clock: { Date() })
        let model = ModelGateway(registry: TurnTokenRegistry(), providers: { try store.provider(id: $0) },
                                 isTestSecret: { try store.isTestSecret(companyId: $0, name: $1) },
                                 alert: ModelGateway.engineAlerts(store: store, log: { _ in }), upstream: upstream, vault: vault, meter: meter)
        let gateway = try EngineGateway.start(model)
        defer { Task { await gateway.stop() } }
        let canary = KeyRecordingCanary()
        let claude = try FakeTools.script("claude", "# GatewayTurnTests fingerprint fixture\nexit 0")
        let world = try World(store: store, vault: vault, sandboxCanary: SandboxCanaryGate(canary: canary, runner: FakeTurnRunner(), claudePath: claude.path),
                              gateway: gateway)
        try await world.orchestrator.startForTest()
        let c = try world.company("Acme", profile: .sandboxed)
        try store.setProviderCaps(ProviderCaps(monthlyUSD: 100), companyId: c.id, provider: "anthropic")
        try vault.set(companyId: c.id, name: Provider.anthropicKeyName, value: AnthropicFixture.key)
        try store.setBillingMode(.fallback, companyId: c.id)
        try store.saveRateLimit(RateLimitInfo(status: "rejected", resetsAt: world.clock.now.addingTimeInterval(3600), rateLimitType: "five_hour",
                                              isUsingOverage: false, fiveHourUtilization: 1, sevenDayUtilization: 0.2, observedAt: world.clock.now))
        let eng = try world.hire(c, "eng")
        try world.dm(c, eng)
        await world.orchestrator.tick()
        try await world.orchestrator.waitUntilIdle(timeout: .seconds(testPatience))
        #expect(world.fake.requests.isEmpty, "nothing runs before the canary passed")
        #expect(canary.keys.contains { $0.shape.hasSuffix("+gateway") }, "\(canary.keys.map(\.shape))")
        #expect(gateway.registry.liveTokens == 0)
    }

    // MARK: X1 Task 15 fix round 4 (Ruling 80): the unattended hold at admission

    static let away = OwnerPresence { true }

    /// Owner away, a subscription company without the opt-in: held at admission — no request reaches the runner, no turn row,
    /// the agent is never marked running, and `brahma why` names the hold with the nudge. With the opt-in it runs.
    @Test func unattendedSubscriptionIsHeldAtAdmission() async throws {
        let rig = try await Rig(presence: Self.away)
        defer { Task { await rig.stop() } }
        let (c, eng) = try rig.company(.subscription)
        try rig.world.dm(c, eng)
        for _ in 0..<3 {
            await rig.world.orchestrator.tick()
            try await rig.settle()
        }
        #expect(rig.world.fake.requests.isEmpty, "no request to the runner")
        #expect(try rig.turns(eng).isEmpty, "no turn row")
        #expect(try rig.world.agent(eng).state == .ready)
        let changes = try await rig.store.writer.read { db in
            try String.fetchAll(db, sql: "SELECT text FROM activityEvent WHERE agentId = ? AND kind = 'stateChanged'", arguments: [eng.id])
        }
        #expect(!changes.contains { $0.hasSuffix("-> running") }, "never running: \(changes)")
        let hold = "paused: the owner is away; " + LaunchAuth.unattendedNudge(slug: c.slug)
        #expect(try rig.store.stallReport(companyId: c.id, now: rig.world.clock.now).reasons.first == hold)
        #expect(try rig.store.ownerAwaySince() != nil)
        // The owner's opt-in: it runs on the subscription.
        try rig.store.setUnattendedSubscription(true, companyId: c.id)
        let request = try await rig.launch(eng, count: 1)
        try await rig.settle()
        #expect(request.gateway == nil)
        #expect(!(try rig.store.stallReport(companyId: c.id, now: rig.world.clock.now)).reasons.contains(hold))
    }

    /// Owner away, an api-key company: its turns run through the gateway on its key.
    @Test func unattendedKeyCompanyRuns() async throws {
        let rig = try await Rig(presence: Self.away)
        defer { Task { await rig.stop() } }
        let (c, eng) = try rig.company(.apiKey)
        try rig.world.dm(c, eng)
        let request = try await rig.launch(eng, count: 1)
        try await rig.settle()
        #expect(request.gateway != nil)
        #expect(!(try rig.store.stallReport(companyId: c.id, now: rig.world.clock.now)).reasons.contains { $0.contains("owner is away") })
    }

    /// The owner present: a subscription company runs, and nothing names a hold.
    @Test func presentSubscriptionRuns() async throws {
        let rig = try await Rig()
        defer { Task { await rig.stop() } }
        let (c, eng) = try rig.company(.subscription)
        try rig.world.dm(c, eng)
        let request = try await rig.launch(eng, count: 1)
        try await rig.settle()
        #expect(request.gateway == nil)
        #expect(try rig.store.ownerAwaySince() == nil)
        #expect(!(try rig.store.stallReport(companyId: c.id, now: rig.world.clock.now)).reasons.contains { $0.contains("owner is away") })
    }

    // MARK: T15 follow-up (Ruling 81): fallback companies under the unattended hold; the presence reading ends with the engine

    /// Owner away, a fallback company without the opt-in whose `anthropic` key is capped (or has no caps at all, so the gateway
    /// would refuse it): it can use neither the subscription nor its key, so it is held at admission like a subscription company
    /// — never marked running, no turn row, no launch refused over and over — and `brahma why` names the hold.
    @Test(arguments: [true, false]) func unattendedFallbackWithUnusableKeyIsHeld(capped: Bool) async throws {
        let rig = try await Rig(presence: Self.away)
        defer { Task { await rig.stop() } }
        let (c, eng) = try rig.company(.fallback)
        if capped {
            try rig.store.setProviderCaps(ProviderCaps(monthlyUSD: 0), companyId: c.id, provider: "anthropic")
        } else {
            try await rig.store.writer.write { db in try db.execute(sql: "DELETE FROM providerCap WHERE companyId = ?", arguments: [c.id]) }
        }
        try rig.world.dm(c, eng)
        for _ in 0..<3 {
            await rig.world.orchestrator.tick()
            try await rig.settle()
        }
        #expect(rig.world.fake.requests.isEmpty, "no request to the runner")
        #expect(try rig.turns(eng).isEmpty, "no turn row")
        let changes = try await rig.store.writer.read { db in
            try String.fetchAll(db, sql: "SELECT text FROM activityEvent WHERE agentId = ? AND kind = 'stateChanged'", arguments: [eng.id])
        }
        #expect(!changes.contains { $0.hasSuffix("-> running") }, "never running: \(changes)")
        let hold = "paused: the owner is away; " + LaunchAuth.unattendedNudge(slug: c.slug)
        #expect(try rig.store.stallReport(companyId: c.id, now: rig.world.clock.now).reasons.first == hold)
    }

    /// Owner away, a fallback company without the opt-in whose key is open: it runs on its key (a gateway turn), and nothing
    /// names an unattended hold.
    @Test func unattendedFallbackWithOpenKeyRunsOnKey() async throws {
        let rig = try await Rig(presence: Self.away)
        defer { Task { await rig.stop() } }
        let (c, eng) = try rig.company(.fallback)
        try rig.world.dm(c, eng)
        let request = try await rig.launch(eng, count: 1)
        try await rig.settle()
        #expect(request.gateway != nil, "on its key, not the subscription")
        #expect(!(try rig.store.stallReport(companyId: c.id, now: rig.world.clock.now)).reasons.contains { $0.contains("owner is away") })
    }

    /// The presence reading is the running engine's: the engine's shutdown clears `ownerAwaySince` (no stale "owner is away"
    /// hold in `brahma why`/status once it is gone), and the next engine's start clears one a dead engine left.
    @Test func ownerAwayClearedWhenEngineStops() async throws {
        let rig = try await Rig(presence: Self.away)
        defer { Task { await rig.stop() } }
        let (c, _) = try rig.company(.subscription)
        await rig.world.orchestrator.tick()
        try await rig.settle()
        #expect(try rig.store.ownerAwaySince() != nil)
        await rig.world.orchestrator.shutdown(bound: .seconds(5))
        #expect(try rig.store.ownerAwaySince() == nil)
        #expect(try rig.store.unattendedHoldText(try #require(try rig.store.company(id: c.id))) == nil)
        // A dead engine's reading (no shutdown ran): the next start clears it.
        try rig.store.setOwnerAwaySince(rig.world.clock.now)
        let next = try World(store: rig.store)
        try await next.orchestrator.startForTest()
        #expect(try rig.store.ownerAwaySince() == nil)
    }
}

/// A canary that records the keys it is asked for and never passes.
final class KeyRecordingCanary: SandboxCanaryRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var asked: [SandboxCanaryKey] = []
    var keys: [SandboxCanaryKey] { lock.withLock { asked } }

    func run(paths: BrahmaPaths, claudePath: String, runner: any TurnRunning, key: SandboxCanaryKey, settings: ClaudeSettings?) async -> CanaryRun {
        lock.withLock { asked.append(key) }
        return CanaryRun(items: [DoctorItem(name: "sandbox-canary", status: .fail, detail: "recording only")], verified: nil)
    }

    func verifies(launch: String?) -> Bool { launch == nil }
}
