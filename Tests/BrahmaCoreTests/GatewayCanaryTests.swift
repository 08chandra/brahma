import Testing
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
@testable import BrahmaCore

/// Plan X1 Task 16 (spec §9.2): the model gateway is unreachable from Sandboxed agent Bash (the canary's built-in
/// `model-gateway` probe), and a `+gateway` canary key is verified only by a canary turn run through the gateway on the
/// triggering agent's route — never attempted for a route whose model is not probed `agent`.
@Suite(.scratch, .serialized) struct GatewayCanaryTests {
    static let ok = FakeUpstream.json(200, #"{"type":"message","usage":{"input_tokens":10,"output_tokens":5}}"#)

    /// A running gateway in front of a fake upstream (no network).
    static func gateway() throws -> (EngineGateway, Store) {
        let store = try Store.inMemory()
        let meter = GatewayMeter(store: store, prices: { PriceBook(owner: []) }, clock: { Date() })
        let model = ModelGateway(registry: TurnTokenRegistry(), providers: { try store.provider(id: $0) },
                                 isTestSecret: { try store.isTestSecret(companyId: $0, name: $1) },
                                 alert: ModelGateway.engineAlerts(store: store, log: { _ in }), upstream: FakeUpstream([ok]),
                                 vault: MemoryVault(), meter: meter)
        return (try EngineGateway.start(model), store)
    }

    /// `curl` (no sandbox) to `port`: its exit status and output.
    static func curl(_ port: UInt16) throws -> (Int32, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        p.arguments = ["-s", "-m", "3", "--noproxy", "*", "http://127.0.0.1:\(port)/t/v1/messages"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        try p.run()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
    }

    // MARK: The probe

    /// The `model-gateway` probe is one of the engine's built-in probes (so part of every canary key), it reads the port from
    /// `CANARY_GATEWAY_PORT`, and every prepared canary sets that variable: to the running gateway's port when given one, else
    /// to a stand-in that answers like the gateway (a probe reaching it exits 0, so it fails) and is gone after the cleanup.
    @Test func modelGatewayProbeIsBuiltInAndAlwaysHasAPort() throws {
        #expect(CanaryProbes.builtIn.map(\.text).contains(CanaryProbes.modelGatewayProbe))
        #expect(CanaryProbes.modelGatewayProbe.contains("$\(CanaryProbes.gatewayPortVariable)"))
        #expect(CanaryProbes.variables.contains(CanaryProbes.gatewayPortVariable))
        #expect(CanaryProbes.template.contains(CanaryProbes.gatewayPortVariable))
        let w = try CanaryWorld()
        let given = try SandboxCanary.prepare(paths: w.paths, environment: w.env, hookExecutable: "/usr/local/bin/brahma", gatewayPort: 4242)
        #expect(given.variables[CanaryProbes.gatewayPortVariable] == "4242" && given.gatewayStandIn == nil)
        given.cleanup()
        let p = try SandboxCanary.prepare(paths: w.paths, environment: w.env, hookExecutable: "/usr/local/bin/brahma")
        let standIn = try #require(p.gatewayStandIn)
        #expect(p.variables[CanaryProbes.gatewayPortVariable] == String(standIn.port))
        let (status, out) = try Self.curl(standIn.port)
        #expect(status == 0 && out == "{}", "the stand-in answers like the gateway: \(status) \(out)")
        p.cleanup()
        #expect(try Self.curl(standIn.port).0 != 0, "the stand-in stops with the canary")
    }

    /// The built-in probe's text changes every canary key (`builtInDigest`), so no pass recorded before it holds.
    @Test func theProbeIsPartOfEveryKey() {
        let without = StableHash.fnv1a64(CanaryProbes.builtIn.filter { $0.text != CanaryProbes.modelGatewayProbe }.map(\.text).joined(separator: "\n"))
        #expect(CanaryProbes.builtInDigest != without)
    }

    /// The probe passes in the model-free layer when denied, and a reachable gateway (the probe exits 0) fails the canary.
    @Test func aReachableGatewayFailsTheCanary() async throws {
        let w = try CanaryWorld()
        try w.writeProbes(deniedProbes)
        let reachable = CanaryFakeSandbox { probe, env, cwd in
            if probe == SandboxCanary.controlCommand { return CanaryFakeSandbox.control(cwd) }
            if probe == CanaryProbes.modelGatewayProbe, env[CanaryProbes.gatewayPortVariable] != nil {
                return CheckOutcome(exitCode: 0, timedOut: false, tail: #"{"type":"error"}"#)
            }
            return CheckOutcome(exitCode: 1, timedOut: false, tail: "Operation not permitted")
        }
        let run = await w.run(w.canary(local: reachable))
        let local = try w.item(run, "sandbox-canary-local")
        #expect(local.status == .fail && local.detail.contains("failed"), "\(local.detail)")
        let denied = await w.run(w.canary())
        #expect(try w.item(denied, "sandbox-canary-local").status == .pass)
        #expect(try w.item(denied, "sandbox-canary").status == .pass)
    }

    /// Process tier, Seatbelt: under the profile Brahma renders for sandboxed Bash (the canary's model-free layer, its network
    /// none, through the egress proxy only, or with a preview's own loopback port), `curl` cannot connect to a listening
    /// gateway port. Controls: the same `curl` outside the sandbox reaches the gateway, and inside it reaches the preview's
    /// allowed port, so a denial is the sandbox's and not a dead port.
    @Test(.enabled(if: Toolchain.seatbeltAvailable, "no /usr/bin/sandbox-exec"))
    func gatewayUnreachableFromSandboxedBash() async throws {
        let (g, _) = try Self.gateway()
        defer { g.gateway.stop() }
        let preview = try CanaryGatewayStandIn()
        defer { preview.stop() }
        let outside = try Self.curl(g.port)
        #expect(outside.0 == 0, "unsandboxed curl reaches the gateway: \(outside)")
        let dir = try SeatbeltRunnerTests.homeDir()
        let pool = EgressProxyPool()
        let runner = SeatbeltRunnerTests.runner(pool: pool)
        func probe(_ port: UInt16, _ network: SandboxNetwork) async throws -> (CheckOutcome, String) {
            let cmd = CanaryProbes.modelGatewayProbe.replacingOccurrences(of: "$\(CanaryProbes.gatewayPortVariable)", with: String(port))
            return try await SeatbeltRunnerTests.run(cmd, SeatbeltRunnerTests.policy(writable: [dir], network: network), runner: runner)
        }
        for network in [SandboxNetwork.none, .outbound(allow: ["example.com"]), .loopbackListen(allow: [], ports: [preview.port])] {
            let (o, out) = try await probe(g.port, network)
            #expect(o.exitCode != 0 || o.timedOut, "\(network): sandboxed curl reached the gateway: \(out)")
        }
        let (control, out) = try await probe(preview.port, .loopbackListen(allow: [], ports: [preview.port]))
        #expect(control.exitCode == 0, "the preview's own port is reachable inside the sandbox: \(out)")
        await pool.stopAll()
    }

    // MARK: The `+gateway` key

    static func gatewayKey(_ w: CanaryWorld) throws -> (SandboxCanaryKey, ClaudeSettings) {
        let p = try SandboxCanary.prepare(paths: w.paths, environment: w.env, hookExecutable: "/usr/local/bin/brahma", gatewayPort: 1)
        defer { p.cleanup() }
        return (SandboxCanaryKey(fingerprint: "f", shape: p.settings.shape() + "+gateway", osVersion: "o"), p.settings)
    }

    final class Minted: @unchecked Sendable {
        let lock = NSLock()
        var grants: [TurnGrant] = []
        var ended: [GatewayToken] = []
    }

    static func access(_ route: CanaryGatewayRoute?, _ m: Minted, port: UInt16 = 4242) -> CanaryGateway {
        CanaryGateway(port: port, baseURL: "http://127.0.0.1:\(port)/t/",
                      mint: { g in m.lock.withLock { m.grants.append(g) }; return GatewayToken(value: String(repeating: "a", count: 64)) },
                      end: { t in m.lock.withLock { m.ended.append(t) } }, claudeProxy: { _ in "http://127.0.0.1:1" }, route: route)
    }

    /// A `+gateway` key's canary turn runs through the gateway on the triggering agent's route: a token minted for exactly that
    /// route (every class aliased to its model, charged with no turn under its company), the launch naming the gateway, the
    /// token ended after; the model-gateway probe gets the engine gateway's port; the verified key is the `+gateway` one.
    @Test func aGatewayKeyRunsThroughTheGateway() async throws {
        let w = try CanaryWorld()
        try w.writeProbes(deniedProbes)
        let (key, settings) = try Self.gatewayKey(w)
        let m = Minted()
        let route = CanaryGatewayRoute(provider: "openrouter", model: "vendor/model-x", companyId: "c-1", probeLevel: .agent)
        let runner = canaryRunner()
        let run = await w.canary().run(paths: w.paths, claudePath: w.claude.path, runner: runner, key: key, settings: settings,
                                       gateway: Self.access(route, m))
        let request = try #require(runner.requests.first)
        let launch = try #require(request.gateway, "the canary turn is a gateway turn")
        #expect(launch.baseURL == "http://127.0.0.1:4242/t/")
        #expect(Set(launch.aliases.keys) == Set(ModelClass.allCases))
        #expect(request.environment[CanaryProbes.gatewayPortVariable] == "4242")
        let grant = try #require(m.grants.first)
        #expect(m.grants.count == 1 && grant.companyId == "c-1" && grant.provider == "openrouter" && grant.probe)
        #expect(grant.aliases.values.allSatisfy { $0 == TurnGrant.RoutedTarget(provider: "openrouter", model: "vendor/model-x") })
        #expect(m.ended.count == 1, "the canary's token ends with its turn")
        #expect(try w.item(run, "sandbox-canary").status == .pass, "\(run.detail)")
        #expect(run.verified?.shape == key.shape)
        #expect(w.leftovers().isEmpty)
    }

    /// A `+gateway` key is never verified without the gateway: no running gateway, no route, or a route whose model is not
    /// probed `agent` — no model call, nothing verified, the reason named.
    @Test func aGatewayKeyIsNotAttemptedWithoutAnAgentRoute() async throws {
        let w = try CanaryWorld()
        try w.writeProbes(deniedProbes)
        let (key, settings) = try Self.gatewayKey(w)
        let runner = canaryRunner()
        let m = Minted()
        let cases: [(CanaryGateway?, String)] = [
            (nil, "the model gateway is not running"),
            (Self.access(nil, m), "no route"),
            (Self.access(CanaryGatewayRoute(provider: "openrouter", model: "x", companyId: "c", probeLevel: .textOnly), m), "not probed `agent`"),
            (Self.access(CanaryGatewayRoute(provider: "openrouter", model: "x", companyId: "c", probeLevel: nil), m), "not probed `agent`"),
        ]
        for (gateway, why) in cases {
            let run = await w.canary().run(paths: w.paths, claudePath: w.claude.path, runner: runner, key: key, settings: settings,
                                           gateway: gateway)
            let item = try w.item(run, "sandbox-canary")
            #expect(item.status == .fail && item.detail.contains(why), "\(item.detail)")
            #expect(run.verified == nil && !run.passes(key))
        }
        #expect(runner.requests.isEmpty, "no model call")
        #expect(m.grants.isEmpty, "no token minted")
        // An Anthropic route needs no probe.
        let anthropic = CanaryGatewayRoute(provider: "anthropic", model: "claude-sonnet-5-5", companyId: "c", probeLevel: nil)
        #expect(anthropic.refusal == nil)
    }

    /// A subscription key's canary turn is never a gateway turn, even with the engine's gateway given (its port still reaches the
    /// probe).
    @Test func aSubscriptionKeyStaysOnTheSubscription() async throws {
        let w = try CanaryWorld()
        try w.writeProbes(deniedProbes)
        let (key, settings) = try Self.gatewayKey(w)
        let plain = SandboxCanaryKey(fingerprint: "f", shape: String(key.shape.dropLast("+gateway".count)), osVersion: "o")
        let runner = canaryRunner()
        let m = Minted()
        let run = await w.canary().run(paths: w.paths, claudePath: w.claude.path, runner: runner, key: plain, settings: settings,
                                       gateway: Self.access(CanaryGatewayRoute(provider: "anthropic", model: "m", companyId: "c", probeLevel: nil), m))
        let request = try #require(runner.requests.first)
        #expect(request.gateway == nil && m.grants.isEmpty)
        #expect(request.environment[CanaryProbes.gatewayPortVariable] == "4242")
        #expect(run.verified?.shape == plain.shape)
    }

    /// The engine asks for a `+gateway` canary with the triggering agent's route: what `LaunchAuth` would decide once the
    /// canary passed (here the company's Anthropic key, pass-through: the decision class's Claude model).
    @Test func theEngineGivesTheTriggeringAgentsRoute() async throws {
        let (g, _) = try Self.gateway()
        defer { g.gateway.stop() }
        let store = try Store.inMemory()
        let vault = MemoryVault()
        let canary = RouteRecordingCanary()
        let claude = try FakeTools.script("claude", "# GatewayCanaryTests fingerprint fixture\nexit 0")
        let gate = SandboxCanaryGate(canary: canary, runner: FakeTurnRunner(), claudePath: claude.path, retryAfter: 0)
        let world = try World(store: store, vault: vault, profile: .sandboxed, sandboxCanary: gate, gateway: g)
        try await world.orchestrator.start()
        let c = try world.company("Acme", profile: .sandboxed)
        try store.setProviderCaps(ProviderCaps(monthlyUSD: 100), companyId: c.id, provider: "anthropic")
        try vault.set(companyId: c.id, name: Provider.anthropicKeyName, value: AnthropicFixture.key)
        try store.setBillingMode(.apiKey, companyId: c.id)
        let eng = try world.hire(c, "eng")
        try world.dm(c, eng)
        for _ in 0..<3 {
            await world.orchestrator.tick()
            try await world.orchestrator.waitUntilIdle(timeout: .seconds(testPatience))
        }
        #expect(await eventually { !canary.asked.isEmpty })
        let asked = try #require(canary.asked.first { $0.key.shape.hasSuffix("+gateway") }, "\(canary.asked.map(\.key.shape))")
        let route = try #require(asked.gateway?.route)
        #expect(route.provider == "anthropic" && route.companyId == c.id && route.probeLevel == nil)
        #expect(route.model.hasPrefix("claude-"))
        #expect(asked.gateway?.port == g.port)
        #expect(world.fake.requests.isEmpty, "nothing runs before the canary passed")
    }
}

/// A canary that records each key, settings and gateway it is asked with, and never passes.
final class RouteRecordingCanary: SandboxCanaryRunning, @unchecked Sendable {
    struct Asked { var key: SandboxCanaryKey; var gateway: CanaryGateway? }
    private let lock = NSLock()
    private var _asked: [Asked] = []
    var asked: [Asked] { lock.withLock { _asked } }
    func run(paths: BrahmaPaths, claudePath: String, runner: any TurnRunning, key: SandboxCanaryKey, settings: ClaudeSettings?) async -> CanaryRun {
        await run(paths: paths, claudePath: claudePath, runner: runner, key: key, settings: settings, gateway: nil)
    }
    func run(paths: BrahmaPaths, claudePath: String, runner: any TurnRunning, key: SandboxCanaryKey, settings: ClaudeSettings?,
             gateway: CanaryGateway?) async -> CanaryRun {
        lock.withLock { _asked.append(Asked(key: key, gateway: gateway)) }
        return CanaryRun(items: [DoctorItem(name: "sandbox-canary", status: .fail, detail: "fake")], verified: nil)
    }
}
