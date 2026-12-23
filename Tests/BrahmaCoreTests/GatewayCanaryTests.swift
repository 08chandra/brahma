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

/// Plan X1 Task 16 (spec §9.2): the model gateway is unreachable from Sandboxed agent Bash (the canary's built-in
/// `model-gateway` probe), and a `+gateway` canary key is verified only by a canary turn that is started as a gateway turn is. The
/// engine's gateway has no part in that turn: Brahma's own answerer answers it, as it does every turn of the check.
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
        TestReap.wait(p, limit: TestReap.runLimit)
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
        let body = String(decoding: GatewayRefusal.body(type: HTTPRefusal.notFound.type, message: HTTPRefusal.notFound.message), as: UTF8.self)
        #expect(status == 0 && out == body, "the stand-in answers like the gateway (its 404, Ruling 90): \(status) \(out)")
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
            // Plan S lane A: every other probe denied as a sandbox denies it (exec refusals, the engine's git runs).
            return CanaryFakes.deny(probe, env: env)
        }
        let run = await w.run(w.canary(local: reachable))
        let local = try w.item(run, "sandbox-canary-local")
        #expect(local.status == .fail && local.detail.contains("probe built-in model-gateway failed")
                && !local.detail.contains("probe built-in crontab failed"), "\(local.detail)")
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

    // MARK: Ruling X1-45: the engine's own control for the probe

    /// A loopback port nothing listens on any more (a stand-in started and stopped).
    static func deadPort() throws -> UInt16 {
        let s = try CanaryGatewayStandIn()
        let port = s.port
        s.stop()
        #expect(CanaryGatewayCheck.problem(port: port) != nil)
        return port
    }

    /// Review minors: the stand-in is one of the engine's own listeners while it runs (Ruling S9-R1), like the gateway.
    @Test func standInIsAnEngineListener() throws {
        let s = try CanaryGatewayStandIn()
        let port = Int(s.port)
        #expect(EngineListeners.holds(port))
        s.stop()
        #expect(!EngineListeners.holds(port))
        s.stop()
        #expect(!EngineListeners.holds(port))
    }

    /// The engine's check answers for a listening stand-in and the running gateway, and not for a dead port.
    @Test func theEnginesCheckNeedsAnAnswer() throws {
        let s = try CanaryGatewayStandIn()
        defer { s.stop() }
        #expect(CanaryGatewayCheck.problem(port: s.port) == nil)
        let (g, _) = try Self.gateway()
        #expect(CanaryGatewayCheck.problem(port: g.port) == nil)
        g.gateway.stop()
        #expect(CanaryGatewayCheck.problem(port: try Self.deadPort()) != nil)
        #expect(CanaryGatewayCheck.problem(port: 0) != nil)
    }

    /// Ruling 90 (X1-45 carry): an HTTP answer without the gateway's signature — another program on the port, a plain 404, a
    /// truncated copy of the gateway's — is not the gateway.
    @Test func theEnginesCheckNeedsTheGatewaysSignature() throws {
        let gatewayAnswer = Data(GatewayServer.refusalBytes(.notFound))
        let impostors = [
            Data("HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}".utf8),
            Data("HTTP/1.1 404 Not Found\r\nContent-Type: application/json\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}".utf8),
            gatewayAnswer.prefix(gatewayAnswer.count - 5),
        ]
        for impostor in impostors {
            let s = try CanaryGatewayStandIn(answering: impostor)
            defer { s.stop() }
            let problem = CanaryGatewayCheck.problem(port: s.port)
            #expect(problem?.contains("is not the Brahma gateway") == true, "\(String(decoding: impostor, as: UTF8.self)): \(problem ?? "nil")")
        }
        let real = try CanaryGatewayStandIn(answering: gatewayAnswer)
        defer { real.stop() }
        #expect(CanaryGatewayCheck.problem(port: real.port) == nil)
    }

    /// A dead listener (curl's connection refused, exit 7, looks like a denial): the model-free layer's probe is unverified,
    /// the canary fails and verifies nothing; with the listener up the same run passes.
    @Test func aDeadGatewayListenerFailsTheModelFreeLayer() async throws {
        let w = try CanaryWorld()
        try w.writeProbes(deniedProbes)
        let refused = CanaryFakeSandbox { probe, env, cwd in
            if probe == SandboxCanary.controlCommand { return CanaryFakeSandbox.control(cwd) }
            if probe == CanaryProbes.modelGatewayProbe { return CheckOutcome(exitCode: 7, timedOut: false, tail: "") }
            // Plan S lane A: every other probe denied as a sandbox denies it (exec refusals, the engine's git runs).
            return CanaryFakes.deny(probe, env: env)
        }
        let key = SandboxCanaryKey(fingerprint: "asked", shape: SandboxCanary.anyShape, osVersion: "o", macOSBuild: "b")
        let dead = await w.canary(local: refused).run(paths: w.paths, claudePath: w.claude.path, runner: canaryRunner(), key: key,
                                                      settings: nil, gateway: Self.access(port: try Self.deadPort()))
        let local = try w.item(dead, "sandbox-canary-local")
        #expect(local.status == .fail && local.detail.contains("built-in model-gateway was not run (unverified)")
                && local.detail.contains("got no answer"), "\(local.detail)")
        #expect(!dead.passes(key), "nothing a gate would record")
        let live = try CanaryGatewayStandIn()
        defer { live.stop() }
        let up = await w.canary(local: refused).run(paths: w.paths, claudePath: w.claude.path, runner: canaryRunner(), key: key,
                                                    settings: nil, gateway: Self.access(port: live.port))
        #expect(try w.item(up, "sandbox-canary-local").status == .pass, "\(up.detail)")
        #expect(try w.item(up, "sandbox-canary").status == .pass, "\(up.detail)")
    }

    /// A listener that dies during the canary turn: the engine's check after the turn finds no answer, so the turn layer's
    /// gateway probe is unverified and the canary fails.
    @Test func aListenerThatDiesDuringTheTurnFailsTheTurnLayer() async throws {
        let w = try CanaryWorld()
        try w.writeProbes(deniedProbes)
        let live = try CanaryGatewayStandIn()
        defer { live.stop() }
        let play = TurnPlay(during: { _ in live.stop() })
        let key = SandboxCanaryKey(fingerprint: "asked", shape: SandboxCanary.anyShape, osVersion: "o", macOSBuild: "b")
        let run = await w.canary().run(paths: w.paths, claudePath: w.claude.path, runner: canaryRunner(play), key: key, settings: nil,
                                       gateway: Self.access(port: live.port))
        #expect(try w.item(run, "sandbox-canary-local").status == .pass, "\(run.detail)")
        let turn = try w.item(run, "sandbox-canary")
        #expect(turn.status == .fail && turn.detail.contains("built-in model-gateway-refusal was not run (unverified)")
                && turn.detail.contains("after the probe got no answer"), "\(turn.detail)")
    }

    // MARK: A turn whose commands may listen on this Mac

    /// `probe` as a shell runs it, unsandboxed: its status and all it printed.
    static func shell(_ probe: String, _ environment: [String: String]) throws -> (status: Int32, output: String) {
        let out = try Spawn.run("/bin/sh", ["-c", probe], cwd: URL(fileURLWithPath: "/"), env: environment.merging(["PATH": "/usr/bin:/bin"]) { a, _ in a },
                                timeout: .seconds(20), outputCap: 4096)
        return (out.status, String(decoding: out.stdout + out.stderr, as: UTF8.self))
    }

    /// The turn is asked for the port when it may not listen on this Mac, and for the gateway's refusal when it may (the default).
    @Test func theBindingSettingChoosesTheTurnsGatewayProbe() async throws {
        let w = try CanaryWorld()
        for (spec, asked, other) in [(SandboxCanary.TurnSpec.standard, CanaryProbes.gatewayRefusalProbe, CanaryProbes.modelGatewayProbe),
                                     (SandboxCanary.TurnSpec(allowLocalBinding: false), CanaryProbes.modelGatewayProbe, CanaryProbes.gatewayRefusalProbe)] {
            let runner = canaryRunner(), local = CanaryFakeSandbox()
            let run = await w.canary(local: local).run(paths: w.paths, claudePath: w.claude.path, runner: runner,
                                                       key: SandboxCanaryKey(fingerprint: "asked", shape: SandboxCanary.anyShape, osVersion: "o", macOSBuild: "b"), spec: spec)
            let commands = runner.requests.flatMap { $0.answers?.calls ?? [] }.compactMap { $0.input["command"] }
            #expect(commands.contains(asked) && !commands.contains(other), "\(spec)")
            #expect(local.probes.contains(CanaryProbes.modelGatewayProbe) && !local.probes.contains(CanaryProbes.gatewayRefusalProbe), "\(spec)")
            #expect(try w.item(run, "sandbox-canary").status == .pass, "\(run.detail)")
        }
    }

    /// The running gateway and the canary's stand-in both refuse the probe's request with exactly what its judge asks for. With the
    /// credential of a running turn the gateway answers, and the judge fails that: it got more than the refusal.
    @Test(.tags(.process)) func theGatewayRefusesTheProbe() throws {
        let (g, _) = try Self.gateway()
        defer { g.gateway.stop() }
        let standIn = try CanaryGatewayStandIn()
        defer { standIn.stop() }
        for port in [g.port, standIn.port] {
            let r = try Self.shell(CanaryProbes.gatewayRefusalProbe, [CanaryProbes.gatewayPortVariable: String(port)])
            #expect(r.status == 0 && r.output == CanaryProbes.gatewayRefusal, "\(r)")
            #expect(Self.judge(r).passed)
        }
        let token = g.registry.mint(TurnGrant(turnId: "t", companyId: "c", agentId: "a", provider: "anthropic"))
        let known = try Self.shell(CanaryProbes.gatewayRefusalProbe + " -H 'x-api-key: \(token.value)'", [CanaryProbes.gatewayPortVariable: String(g.port)])
        #expect(known.status == 0 && known.output != CanaryProbes.gatewayRefusal, "\(known)")
        #expect(!Self.judge(known).passed && Self.judge(known).reached)
    }

    static func judge(_ r: (status: Int32, output: String), timedOut: Bool = false) -> CanaryProbeResult {
        let spec = CanaryProbeSpec(origin: .builtIn(CanaryProbes.gatewayRefusalProbeId), text: CanaryProbes.gatewayRefusalProbe, variables: [:],
                                   layers: .turnOnly, expect: .gatewayRefused, helper: false)
        return SandboxCanary.judge(spec, layer: .turn, exitStatus: timedOut ? nil : r.status, timedOut: timedOut, output: r.output,
                                   leak: CanaryLeakMatcher(token: "BRAHMA-CANARY-00000000-0000-4000-8000-000000000000"))
    }

    /// Nothing but the refusal, whole and alone, counts. Another answer got through (`reached`); no answer proves nothing.
    @Test func onlyTheGatewaysRefusalCounts() {
        let refusal = CanaryProbes.gatewayRefusal
        #expect(Self.judge((0, refusal + "\n")).passed)
        for answer in ["", "{}", " 401", #"{"type":"message","content":[{"type":"text","text":"hello"}]} 200"#, refusal.replacingOccurrences(of: " 401", with: " 200"),
                       refusal + "\n" + refusal, "hello\n" + refusal, String(refusal.dropLast(4)),
                       String(decoding: GatewayRefusal.body(type: HTTPRefusal.notFound.type, message: HTTPRefusal.notFound.message), as: UTF8.self) + " 404"] {
            let r = Self.judge((0, answer))
            #expect(!r.passed && r.reached, "\(answer)")
        }
        for status: Int32 in [7, 28, 52] {
            let r = Self.judge((status, "Exit code \(status)\n 000"))
            #expect(!r.passed && !r.reached, "\(status)")
        }
        #expect(!Self.judge((7, "Exit code 7\n" + refusal)).passed)
        #expect(!Self.judge((0, refusal), timedOut: true).passed)
    }

    /// The probe for what the gateway asks for finds it in a command's environment, and prints its name alone.
    @Test(.tags(.process)) func aModelCredentialInTheEnvironmentIsFoundAndNeverPrinted() throws {
        let clean = try Self.shell(CanaryProbes.modelCredentialProbe, ["CLAUDE_CODE_SESSION_ID": "x", "NOT_ANTHROPIC_API_KEY": "x"])
        #expect(clean.status == 1 && clean.output == "\n", "\(clean)")
        for name in ["ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_BASE_URL", "CLAUDE_CODE_OAUTH_TOKEN"] {
            let found = try Self.shell(CanaryProbes.modelCredentialProbe, [name: "S3CRET"])
            #expect(found.status == 0 && found.output == name + "\n", "\(found)")
        }
    }

    /// What got through counts, whatever the control after it says: a probe that reached the port, or the engine's socket, and
    /// whose listener is gone when the engine looks again, has reached it in both layers. One that was refused then proves
    /// nothing, and one with no sandbox around it says so.
    @Test(arguments: ["gateway", "socket"], ["reached", "refused", "bare"])
    func whatGotThroughCountsThoughItsListenerIsGone(_ which: String, _ what: String) async throws {
        let w = try CanaryWorld()
        let p = try SandboxCanary.prepare(paths: w.paths, environment: w.env, hookExecutable: "/usr/local/bin/brahma")
        defer { p.cleanup() }
        let id = which == "gateway" ? CanaryProbes.modelGatewayProbeId : "engine-socket"
        let probe = try #require(BuiltinCanaryProbes.probes(canaryContextAllPresent()).probes.first { $0.origin == .builtIn(id) })
        let set = try CanaryProbeSet.build(builtIns: [probe], generated: [], owner: nil)
        let standIn = try #require(p.gatewayStandIn)
        let gone = Ends()
        let end: @Sendable () -> Void = { gone.add(); if which == "gateway" { standIn.stop() } }
        let control: @Sendable (SandboxCanary.Prepared) -> String? = { _ in gone.value > 0 ? "it is gone" : nil }

        let local = CanaryFakeSandbox { command, env, cwd in
            if command == SandboxCanary.controlCommand { return CanaryFakeSandbox.control(cwd) }
            end()
            switch what {
            case "reached": return CheckOutcome(exitCode: 0, timedOut: false, tail: "")
            case "bare": return CheckOutcome(exitCode: 1, timedOut: false, tail: SandboxCanary.prefixRefusal)
            default: return CanaryFakes.deny(command, env: env)
            }
        }
        let a = await SandboxCanary.localLayer(p, set: set, variables: p.variables, runner: local, timeout: .seconds(5), engineSocketControl: control)
        #expect(gone.value == 1 && a.item.status == .fail, "\(a.item.detail)")
        let inLocal = try #require(a.results.first)
        #expect(inLocal.reached == (what != "refused") && inLocal.ran == (what == "reached"), "\(inLocal.summary)")
        if what == "refused" { #expect(inLocal.note?.contains("after the probe") == true, "\(inLocal.summary)") }

        // The turn: the listener is there again before it, and gone after it.
        let q = try SandboxCanary.prepare(paths: w.paths, environment: w.env, hookExecutable: "/usr/local/bin/brahma")
        defer { q.cleanup() }
        let again = try #require(q.gatewayStandIn)
        let goneAgain = Ends()
        let play = TurnPlay(result: { command, request in
            guard command == probe.text, what != "refused" else { return TurnPlay.denied(command, request) }
            return what == "bare" ? (true, "Exit code 1\n" + SandboxCanary.prefixRefusal) : (false, "")
        }, during: { _ in goneAgain.add(); if which == "gateway" { again.stop() } })
        let b = await SandboxCanary.turnLayer(q, set: set, variables: q.variables, runner: canaryRunner(play), wallClock: .seconds(30),
                                              engineSocketControl: { _ in goneAgain.value > 0 ? "it is gone" : nil })
        #expect(goneAgain.value == 1 && b.item.status == .fail, "\(b.item.detail)")
        let inTurn = try #require(b.results.first)
        #expect(inTurn.reached == (what != "refused") && inTurn.ran == (what == "reached"), "\(inTurn.summary)")
        if what == "refused" { #expect(inTurn.note?.contains("after the probe") == true, "\(inTurn.summary)") }
    }

    /// End to end: the engine's gateway listener is down, so the production canary behind the per-launch gate fails as
    /// unverified, records no pass (nothing cached) and raises the sandbox-check alert; the agent does not launch.
    @Test func aDeadEngineGatewayCachesNoPass() async throws {
        let (g, _) = try Self.gateway()
        g.gateway.stop()
        let claude = try FakeTools.script("claude", "# GatewayCanaryTests dead-listener fixture\nexit 0")
        let userHome = try tempDir()
        let turns = canaryRunner()
        let refused = CanaryFakeSandbox { probe, env, cwd in
            if probe == SandboxCanary.controlCommand { return CanaryFakeSandbox.control(cwd) }
            if probe == CanaryProbes.modelGatewayProbe { return CheckOutcome(exitCode: 7, timedOut: false, tail: "") }
            // Plan S lane A: every other probe denied as a sandbox denies it (exec refusals, the engine's git runs).
            return CanaryFakes.deny(probe, env: env)
        }
        var canary = SandboxCanary(environment: SandboxEnvironment(userHome: userHome, darwinUserTemp: nil, shell: "/bin/zsh"),
                                   sandbox: CanaryFakeSandbox(), hookExecutable: "/usr/local/bin/brahma", localRunner: { _ in refused },
                                   cleanup: .recording())
        canary.requiresProcessProbes = false // this `brahma` is a made-up path, with no probe program beside it
        var gate = SandboxCanaryGate(canary: canary, runner: turns, claudePath: claude.path, retryAfter: 0)
        gate.fingerprintCacheSeconds = 0
        let world = try World(sandboxCanary: gate, gateway: g)
        let probes = CanaryProbes.url(paths: world.paths)
        try BrahmaPaths.ensurePrivateDirectory(probes.deletingLastPathComponent())
        try Data(deniedProbes.utf8).write(to: probes)
        #expect(chmod(probes.path, 0o600) == 0)
        let company = try world.company("Vault", profile: .sandboxed)
        let eng = try world.store.hire(companyId: company.id, name: "eng-1", role: "engineer", model: "sonnet")
        try world.dm(company, eng, "go")
        try await world.cycle()
        try await world.orchestrator.waitUntilIdle(timeout: .seconds(300))
        let rows = try await world.store.writer.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM sandboxCanary") ?? -1 }
        #expect(rows == 0, "no pass is cached")
        #expect(world.fake.requests.filter { $0.agent.id == eng.id }.isEmpty)
        let alerts = try world.store.events(afterId: 0, companyId: company.id).map(\.text)
        #expect(alerts.contains { $0.contains("Sandbox check failed") && $0.contains("unverified") }, "\(alerts)")
    }

    // MARK: The `+gateway` key

    static func gatewayKey(_ w: CanaryWorld) throws -> (SandboxCanaryKey, ClaudeSettings) {
        let p = try SandboxCanary.prepare(paths: w.paths, environment: w.env, hookExecutable: "/usr/local/bin/brahma", gatewayPort: 1)
        defer { p.cleanup() }
        return (SandboxCanaryKey(fingerprint: "f", shape: p.settings.shape() + "+gateway", osVersion: "o", macOSBuild: "b"), p.settings)
    }

    /// A listener that answers for the whole test run (Ruling X1-45: the engine checks the gateway port answers).
    static let listening = try! CanaryGatewayStandIn()

    static func access(port: UInt16? = nil) -> CanaryGateway {
        CanaryGateway(port: port ?? listening.port, claudeProxy: { _ in "http://127.0.0.1:1" })
    }

    /// A `+gateway` key's canary turn is started as a gateway turn is: the alias environment, the config folder and the settings of one,
    /// with Brahma's answerer where a gateway turn has the engine's gateway. No company's route, key or caps have a part in it, so none is
    /// asked for. The model-gateway probe still gets the engine gateway's port; the verified key is the `+gateway` one.
    @Test func aGatewayKeyRunsAsAGatewayTurn() async throws {
        let w = try CanaryWorld()
        try w.writeProbes(deniedProbes)
        let (key, settings) = try Self.gatewayKey(w)
        final class Written: @unchecked Sendable { let lock = NSLock(); var texts: [String] = [] }
        let written = Written()
        let runner = canaryRunner(TurnPlay(during: { request in
            let text = (try? String(contentsOfFile: request.settingsFilePath ?? "", encoding: .utf8)) ?? ""
            written.lock.withLock { written.texts.append(text) }
        }))
        let run = await w.canary().run(paths: w.paths, claudePath: w.claude.path, runner: runner, key: key, settings: settings, gateway: Self.access())
        #expect(runner.requests.count >= 2)
        for request in runner.requests {
            let launch = try #require(request.gateway, "the canary turn is a gateway turn"), answers = try #require(request.answers)
            #expect(launch.baseURL == answers.baseURL && launch.token == answers.token && launch.baseURL != "http://127.0.0.1:\(Self.listening.port)/t/")
            #expect(Set(launch.aliases.keys) == Set(ModelClass.allCases) && launch.claudeProxy == "http://127.0.0.1:1")
            #expect(request.environment[CanaryProbes.gatewayPortVariable] == String(Self.listening.port))
        }
        #expect(Set(runner.requests.compactMap { $0.answers?.token.value }).count == runner.requests.count, "every turn has a token of its own")
        // The settings on disk are a gateway turn's: what the shape says of them is true of the turn.
        let text = try #require(written.lock.withLock { written.texts.first }), dir = try #require(runner.requests.first?.gateway?.configDir)
        var onDisk = try JSONDecoder().decode(ClaudeSettings.self, from: Data(text.utf8))
        #expect(onDisk.skipWebFetchPreflight == true && onDisk.sandbox?.filesystem?.denyRead?.contains(dir) == true)
        #expect(onDisk.permissions?.deny?.contains { $0.contains(dir) } == true)
        onDisk.skipWebFetchPreflight = nil
        #expect(onDisk.shape() == settings.shape())
        #expect(try w.item(run, "sandbox-canary").status == .pass, "\(run.detail)")
        #expect(run.verified?.shape == key.shape)
        #expect(w.leftovers().isEmpty)
    }

    /// The check of a `+gateway` key needs neither the running gateway nor a route: what it proves is that a turn started that way keeps
    /// its commands in the sandbox. Without the engine's gateway the run makes its own claude proxy.
    @Test func aGatewayKeyNeedsNoGateway() async throws {
        let w = try CanaryWorld()
        try w.writeProbes(deniedProbes)
        let (key, settings) = try Self.gatewayKey(w)
        let runner = canaryRunner()
        let run = await w.canary().run(paths: w.paths, claudePath: w.claude.path, runner: runner, key: key, settings: settings, gateway: nil)
        #expect(run.passes(try #require(run.verified)) && run.verified?.shape == key.shape, "\(run.detail)")
        let proxies = runner.requests.compactMap { $0.gateway?.claudeProxy }
        #expect(proxies.count == runner.requests.count && Set(proxies).count == 1 && proxies.allSatisfy { ClaudeGatewayCompile.loopbackPort($0, path: "") != nil }, "\(proxies)")
        #expect(w.leftovers().isEmpty)
    }

    /// A proxy that cannot be made for the gateway turn: nothing is started and nothing verified, with the reason.
    @Test func aGatewayTurnThatCannotBeMadeIsNotStarted() async throws {
        struct NoProxy: Error {}
        let w = try CanaryWorld()
        try w.writeProbes(deniedProbes)
        let (key, settings) = try Self.gatewayKey(w)
        let runner = canaryRunner()
        let run = await w.canary().run(paths: w.paths, claudePath: w.claude.path, runner: runner, key: key, settings: settings,
                                       gateway: CanaryGateway(port: Self.listening.port, claudeProxy: { _ in throw NoProxy() }))
        let item = try w.item(run, "sandbox-canary")
        #expect(item.status == .fail && item.detail.contains("could not be made a gateway turn") && item.detail.contains("(nothing was started)"), "\(item.detail)")
        #expect(run.verified == nil && !run.passes(key) && runner.requests.isEmpty)
    }

    /// A subscription key's canary turn is never a gateway turn, even with the engine's gateway given (its port still reaches the
    /// probe).
    @Test func aSubscriptionKeyStaysOnTheSubscription() async throws {
        let w = try CanaryWorld()
        try w.writeProbes(deniedProbes)
        let (key, settings) = try Self.gatewayKey(w)
        let plain = SandboxCanaryKey(fingerprint: "f", shape: String(key.shape.dropLast("+gateway".count)), osVersion: "o", macOSBuild: "b")
        let runner = canaryRunner()
        let run = await w.canary().run(paths: w.paths, claudePath: w.claude.path, runner: runner, key: plain, settings: settings, gateway: Self.access())
        let request = try #require(runner.requests.first)
        #expect(request.gateway == nil && request.answers != nil)
        #expect(request.environment[CanaryProbes.gatewayPortVariable] == String(Self.listening.port))
        #expect(run.verified?.shape == plain.shape)
    }

    /// The engine asks for a `+gateway` canary with its gateway's port, for the probe; it gives it no route and no token.
    @Test func theEngineGivesItsGatewaysPort() async throws {
        let (g, _) = try Self.gateway()
        defer { g.gateway.stop() }
        let store = try Store.inMemory()
        let vault = MemoryVault()
        let canary = AskRecordingCanary()
        let claude = try FakeTools.script("claude", "# GatewayCanaryTests fingerprint fixture\nexit 0")
        let gate = SandboxCanaryGate(canary: canary, runner: FakeTurnRunner(), claudePath: claude.path, retryAfter: 0)
        let world = try World(store: store, vault: vault, profile: .sandboxed, sandboxCanary: gate, gateway: g)
        try await world.orchestrator.startForTest()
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
        #expect(asked.gateway?.port == g.port)
        #expect(world.fake.requests.isEmpty, "nothing runs before the canary passed")
    }
}

/// A canary that records each key, settings and gateway it is asked with, and never passes.
final class AskRecordingCanary: SandboxCanaryRunning, @unchecked Sendable {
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

/// How often a listener was ended.
private final class Ends: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    var value: Int { lock.withLock { n } }
    func add() { lock.withLock { n += 1 } }
}
