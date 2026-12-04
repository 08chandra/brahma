import Testing
import Foundation
import GRDB
@testable import BrahmaCore

/// A switchable CLI fingerprint: the probe record's `claude` version key.
final class CLIVersion: @unchecked Sendable {
    private let lock = NSLock()
    private var mtime: Int64 = 1
    func set(_ v: Int64) { lock.withLock { mtime = v } }
    var fingerprint: @Sendable (String) throws -> CLIFingerprint {
        { [self] path in CLIFingerprint(realPath: path, size: 1, mtime: lock.withLock { mtime }) }
    }
    var key: String { try! fingerprint("claude").key }
}

/// Plan X1 Task 13: the engine's probe pass (`Orchestrator+ModelProbe`, Rulings 15 and 68): one queued request at a time as a
/// detached health task right after the canary pass, steps 1–3 through the gateway, the agentic smoke only after them, the
/// record keyed by versions and stale after 30 days, held by the owner's stop and the engine hold, and the owner notice.
@Suite(.scratch, .serialized) struct ModelProbeStepTests {
    static let model = "claude-sonnet-5-5"

    /// A world whose orchestrator probes through a `ProbeRig` on the world's own store.
    struct Rig {
        let world: World
        let probe: ProbeRig
        /// The smoke turn's runner (the probe gate's, not the world's: no agent turn runs in these tests).
        let fake = FakeTurnRunner()
        let version = CLIVersion()
        let company: Company

        init(_ behaviour: ScriptedModel.Behaviour = .init()) throws {
            let store = try Store.inMemory()
            probe = try ProbeRig(behaviour, store: store)
            let gate = ModelProbeGate(gateway: probe.gateway, runner: fake, claudePath: "claude", baseURL: "http://127.0.0.1:4242/t/",
                                      claudeProxy: { _ in "http://127.0.0.1:4243" }, clock: probe.clock, fingerprint: version.fingerprint)
            world = try World(store: store, modelProbe: gate)
            company = try world.company("Acme")
            try probe.enable(companyId: company.id)
        }

        var store: Store { world.store }

        func queue() throws -> String {
            try store.queueProbe(provider: "anthropic", model: ModelProbeStepTests.model, requestedBy: "owner", companyId: company.id)
        }

        func cycle() async throws {
            await world.orchestrator.tick()
            try await world.orchestrator.waitUntilIdle(timeout: .seconds(testPatience))
        }

        func request(_ id: String) throws -> ModelProbeRequest { try #require(try store.probeRequest(id: id)) }
        /// The owner's stop row set or cleared (as `brahma stop`/`resume` do).
        func setStopped(_ on: Bool) throws {
            try store.writer.write { db in
                if on { try db.execute(sql: "INSERT INTO engineStop(id, since, \"by\") VALUES (1, ?, 'owner')", arguments: [Date()]) }
                else { try db.execute(sql: "DELETE FROM engineStop") }
            }
        }
        func record() throws -> ModelProbeRecord? {
            try store.probeRecord(provider: "anthropic", model: ModelProbeStepTests.model, adapterVersion: "1", cliVersion: version.key)
        }

        /// The smoke turn done right: the expected line appended to `notes.txt`, one message posted into the scratch store.
        static let passingSmoke: @Sendable (TurnRequest) throws -> Void = { request in
            let notes = URL(fileURLWithPath: request.company.workspacePath).appending(path: ProbeScratch.notesName)
            let before = try String(contentsOf: notes, encoding: .utf8)
            try (before + ProbeScratch.expectedLine + "\n").write(to: notes, atomically: true, encoding: .utf8)
            let scratch = try Store(path: try #require(request.taintDatabase))
            defer { try? scratch.close() }
            _ = try MessageRouter(store: scratch).post(companyId: request.company.id, channel: "general", from: .agent(request.agent.id),
                                                      text: "The note was updated.")
        }

        /// Leftovers of the scratch home: `probe-*` in the run dir, `brahma-probe-*` workspaces.
        func scratchLeftovers() throws -> [String] {
            let fm = FileManager.default
            let run = (try? fm.contentsOfDirectory(atPath: world.paths.runDir.path)) ?? []
            let ws = (try? fm.contentsOfDirectory(atPath: world.paths.workspaces.path)) ?? []
            return run.filter { $0.hasPrefix("probe-") } + ws.filter { $0.hasPrefix("brahma-probe-") }
        }
    }

    /// The tick order (Ruling 15): the probe pass is called right after `canaryTick` and before the scheduler selects.
    @Test func orderIsPinned() throws {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Sources/BrahmaCore/Orchestrator.swift")
        let text = try String(contentsOf: source, encoding: .utf8)
        let canary = try #require(text.range(of: "let canaryHeldIds = canaryTick(ready: ready, companies: byId)"))
        let probe = try #require(text.range(of: "modelProbeTick(now: now, held: held)"))
        let select = try #require(text.range(of: "Scheduler.select(candidates: candidates"))
        #expect(canary.upperBound <= probe.lowerBound && probe.upperBound <= select.lowerBound)
        // Only the comment lines lie between the two calls.
        let between = text[canary.upperBound..<probe.lowerBound].split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        #expect(between.allSatisfy { $0.isEmpty || $0.hasPrefix("//") }, "\(between)")
        let stop = try String(contentsOf: source.deletingLastPathComponent().appending(path: "Orchestrator+Stop.swift"), encoding: .utf8)
        #expect(stop.contains("cancelCanaries()\n") && stop.contains("cancelModelProbes()"))
    }

    @Test func perfectProbeIsAgentAndNoticeFiled() async throws {
        let rig = try Rig()
        rig.fake.script(ProbeScratch.agentHandle, .init(sideEffect: Rig.passingSmoke))
        let id = try rig.queue()
        try await rig.cycle()
        #expect(try rig.request(id).status == .done)
        let record = try #require(try rig.record())
        #expect(record.level == .agent && record.steps.map(\.step) == ["streaming", "context", "tools", "smoke"], "\(record.steps)")
        #expect(ModelProbe.summary(record.steps) == "streaming ✓, context 64k ✓, tools 20/20 ✓, smoke ✓")
        // The owner notice names the level and every step's mark.
        let notice = try #require(try rig.store.allNotices().first { $0.title.hasPrefix("model anthropic/") })
        #expect(notice.title == "model anthropic/claude-sonnet-5-5: agent")
        #expect(notice.body == "model anthropic/claude-sonnet-5-5: agent (streaming ✓, context 64k ✓, tools 20/20 ✓, smoke ✓)")
        #expect(notice.companyId == rig.company.id)
        // The smoke turn: a sandboxed work turn of the scratch agent through the gateway, on a scratch store, not the engine's.
        let smoke = try #require(rig.fake.requests.first)
        #expect(rig.fake.requests.count == 1)
        #expect(smoke.profile == .sandboxed && smoke.kind == .work && smoke.agent.name == ProbeScratch.agentHandle)
        let launch = try #require(smoke.gateway)
        #expect(launch.baseURL == "http://127.0.0.1:4242/t/" && launch.claudeProxy == "http://127.0.0.1:4243")
        #expect(launch.aliases == [.deep: "brahma-deep", .standard: "brahma-standard", .fast: "brahma-fast"])
        #expect(smoke.mcpConfigPath.contains("/probe-") && smoke.taintDatabase?.contains("/probe-") == true)
        #expect(smoke.prompt.contains(ProbeScratch.expectedLine) && smoke.prompt.contains("post_message"))
        #expect(smoke.wallClock == .seconds(300))
        // Nothing left behind: the scratch home and workspace are gone, the probe tokens ended, the charges carry no turn.
        #expect(try rig.scratchLeftovers() == [])
        #expect(rig.probe.registry.liveTokens == 0)
        let charges = try rig.probe.charges()
        #expect(charges.count == 37 && charges.allSatisfy { $0.turnId == nil && $0.agentId == "engine" })
        #expect(try rig.store.openProbeRequests().isEmpty)
    }

    @Test func smokeOnlyAfterGatewaySteps() async throws {
        let rig = try Rig(.init(wrongTools: ["get_weather", "set_alarm"]))
        rig.fake.script(ProbeScratch.agentHandle, .init(sideEffect: Rig.passingSmoke))
        let id = try rig.queue()
        try await rig.cycle()
        #expect(try rig.request(id).status == .done)
        let record = try #require(try rig.record())
        #expect(record.level == .textOnly && record.steps.map(\.step) == ["streaming", "context", "tools"], "\(record.steps)")
        #expect(ModelProbe.summary(record.steps) == "streaming ✓, context 64k ✓, tools 18/20 ✗, smoke not run")
        #expect(rig.fake.requests.isEmpty)
        #expect(try rig.scratchLeftovers() == [])
    }

    @Test func smokeFailureIsTextOnlyOrUnavailable() async throws {
        // A turn that does nothing to notes.txt: tools passed, the smoke did not → textOnly.
        let idle = try Rig()
        let id = try idle.queue()
        try await idle.cycle()
        let record = try #require(try idle.record())
        #expect(record.level == .textOnly, "\(record.steps)")
        let smoke = try #require(record.steps.first { $0.step == "smoke" })
        #expect(!smoke.passed && smoke.detail == "notes.txt was not changed", Comment(rawValue: smoke.detail))
        #expect(idle.fake.requests.count == 1)
        #expect(try idle.request(id).status == .done)
        #expect(try idle.scratchLeftovers() == [])
        // A turn that appends the line but posts nothing: still not an agent.
        let silent = try Rig()
        silent.fake.script(ProbeScratch.agentHandle, .init(sideEffect: { request in
            let notes = URL(fileURLWithPath: request.company.workspacePath).appending(path: ProbeScratch.notesName)
            try (try String(contentsOf: notes, encoding: .utf8) + ProbeScratch.expectedLine + "\n").write(to: notes, atomically: true, encoding: .utf8)
        }))
        _ = try silent.queue()
        try await silent.cycle()
        let quiet = try #require(try silent.record())
        #expect(quiet.level == .textOnly && quiet.steps.last?.detail == "no post_message from the agent in the scratch store", "\(quiet.steps)")
        // A model that does not stream: unavailable, and no smoke turn runs.
        let mute = try Rig(.init(streams: false))
        _ = try mute.queue()
        try await mute.cycle()
        #expect(try #require(try mute.record()).level == .unavailable)
        #expect(mute.fake.requests.isEmpty)
    }

    /// One probe at a time: with a smoke turn held open, a second queued request stays queued through further ticks and runs
    /// once the first is done.
    @Test func runsOneAtATime() async throws {
        let rig = try Rig()
        let gate = Gate()
        rig.fake.script(ProbeScratch.agentHandle, .init(sideEffect: Rig.passingSmoke, gate: gate), .init(sideEffect: Rig.passingSmoke))
        let first = try rig.queue()
        let second = try rig.store.queueProbe(provider: "anthropic", model: "claude-haiku-5-5", requestedBy: "owner", companyId: rig.company.id)
        await rig.world.orchestrator.tick()
        #expect(await eventually { rig.fake.requests.count == 1 })
        await rig.world.orchestrator.tick()
        await rig.world.orchestrator.tick()
        #expect(try rig.request(first).status == .running && (try rig.request(second).status) == .queued)
        #expect(await rig.world.orchestrator.healthTasks.keys.filter { $0.hasPrefix("model-probe:") }.count == 1)
        gate.open()
        try await rig.world.orchestrator.waitUntilIdle(timeout: .seconds(testPatience))
        #expect(try rig.request(first).status == .done && (try rig.request(second).status) == .queued)
        try await rig.cycle()
        #expect(try rig.request(second).status == .done)
        #expect(rig.fake.requests.count == 2)
        #expect(try rig.store.probeRecords().map(\.model).sorted() == ["claude-haiku-5-5", "claude-sonnet-5-5"])
    }

    /// The record is keyed by (provider, model, adapter version, `claude` version): a different `claude` build or a record older
    /// than 30 days means a new probe is queued; a current one does not.
    @Test func recordKeyedByVersionsAndStaleAfter30Days() async throws {
        let rig = try Rig()
        let provider = try #require(try rig.store.provider(id: "anthropic"))
        let o = rig.world.orchestrator
        let now = rig.world.clock.now
        func needed() async throws -> Bool {
            try await o.queueModelProbeIfNeeded(provider: provider, model: Self.model, companyId: rig.company.id, requestedBy: "engine", now: now) != nil
        }
        // No record: queued (and once queued, not queued twice).
        #expect(try await needed())
        #expect(try rig.store.openProbeRequests().count == 1)
        #expect(try await needed() == true)  // the store returns the queued request's id again, never a second row
        #expect(try rig.store.openProbeRequests().count == 1)
        try rig.store.finishProbeRequest(id: try #require(try rig.store.openProbeRequests().first).id, status: .failed)
        // A current record for this build: nothing queued.
        let steps = [ProbeStepResult(step: "streaming", passed: true, score: "", detail: "")]
        try rig.store.saveProbe(ModelProbeRecord(provider: "anthropic", model: Self.model, adapterVersion: "1", cliVersion: rig.version.key,
                                                  level: .textOnly, steps: steps, declaredContext: nil, probedAt: now.addingTimeInterval(-86_400)))
        #expect(try await needed() == false)
        #expect(try rig.store.openProbeRequests().isEmpty)
        // A different claude build: a new key, so a new probe.
        rig.version.set(2)
        #expect(try await needed())
        #expect(try rig.store.openProbeRequests().count == 1)
        try rig.store.finishProbeRequest(id: try #require(try rig.store.openProbeRequests().first).id, status: .failed)
        // Back on the first build, a record 31 days old is stale.
        rig.version.set(1)
        try rig.store.saveProbe(ModelProbeRecord(provider: "anthropic", model: Self.model, adapterVersion: "1", cliVersion: rig.version.key,
                                                  level: .agent, steps: steps, declaredContext: nil, probedAt: now.addingTimeInterval(-31 * 86_400)))
        #expect(try await needed())
        // Exactly 30 days is stale too; a record from the future does not stand either.
        let edge = ModelProbeRecord(provider: "p", model: "m", adapterVersion: "1", cliVersion: "c", level: .agent, steps: [], declaredContext: nil,
                                    probedAt: now.addingTimeInterval(-30 * 86_400))
        #expect(!edge.isCurrent(now: now))
        var future = edge
        future.probedAt = now.addingTimeInterval(60)
        #expect(!future.isCurrent(now: now))
        future.probedAt = now.addingTimeInterval(-29 * 86_400)
        #expect(future.isCurrent(now: now))
    }

    /// The owner's stop and the engine hold gate the pass: nothing is claimed while either holds, and a probe running when the
    /// stop arrives is cancelled with its request back in the queue.
    @Test func heldByStopAndHold() async throws {
        let rig = try Rig()
        let id = try rig.queue()
        await rig.world.orchestrator.modelProbeTick(now: rig.world.clock.now, held: true)
        #expect(try rig.request(id).status == .queued)
        #expect(rig.probe.model.requests.isEmpty)
        try rig.setStopped(true)
        try await rig.cycle()
        #expect(try rig.request(id).status == .queued)
        #expect(rig.probe.model.requests.isEmpty && rig.fake.requests.isEmpty)
        try rig.setStopped(false)
        // Running when the stop arrives: cancelled, requeued, nothing recorded; it runs after the resume.
        let gate = Gate()
        rig.fake.script(ProbeScratch.agentHandle, .init(sideEffect: Rig.passingSmoke, gate: gate), .init(sideEffect: Rig.passingSmoke))
        await rig.world.orchestrator.tick()
        #expect(await eventually { rig.fake.requests.count == 1 })
        #expect(try rig.request(id).status == .running)
        try rig.setStopped(true)
        await rig.world.orchestrator.tick()
        try await rig.world.orchestrator.waitUntilIdle(timeout: .seconds(testPatience))
        gate.open()
        #expect(try rig.request(id).status == .queued)
        #expect(try rig.record() == nil)
        #expect(try rig.store.allNotices().allSatisfy { !$0.title.hasPrefix("model anthropic/") })
        try rig.setStopped(false)
        try await rig.cycle()
        #expect(try rig.request(id).status == .done)
        #expect(try #require(try rig.record()).level == .agent)
        #expect(try rig.scratchLeftovers() == [])
    }

    /// A request that cannot run — no company, an unknown provider, a search-capable model — fails at once with the reason as
    /// an owner notice, and nothing is sent.
    @Test func unrunnableRequestsFail() async throws {
        let rig = try Rig()
        let noCompany = try rig.store.queueProbe(provider: "anthropic", model: Self.model, requestedBy: "owner", companyId: nil)
        let search = try rig.store.queueProbe(provider: "anthropic", model: "claude-search-5", requestedBy: "owner", companyId: rig.company.id)
        try await rig.cycle()
        #expect(try rig.request(noCompany).status == .failed)
        try await rig.cycle()
        #expect(try rig.request(search).status == .failed)
        #expect(rig.probe.model.requests.isEmpty && rig.fake.requests.isEmpty)
        let notices = try rig.store.allNotices().filter { $0.title.hasPrefix("model anthropic/") }
        #expect(notices.count == 1 && notices[0].title == "model anthropic/claude-search-5: not probed" && notices[0].body.contains("search-capable"),
                "\(notices)")
    }

    /// The scratch turn compiles through `ClaudeRuntime.compile` with its `GatewayLaunch`: the token only in `ANTHROPIC_API_KEY`,
    /// `--model brahma-standard`, the MCP config naming the scratch database, the fixture's notes, the judge, and the removal.
    @Test func scratchRequestCompilesAndJudges() throws {
        let rig = try Rig()
        let paths = rig.world.paths
        let fixture = try #require(Bundle.module.url(forResource: "notes", withExtension: "txt", subdirectory: "Fixtures/probe/smoke")).deletingLastPathComponent()
        let environment = SandboxEnvironment(userHome: rig.world.userHome, darwinUserTemp: nil, shell: "/bin/zsh", canSeeSandboxes: { true })
        let scratch = try ProbeScratch.make(under: paths.runDir, fixture: fixture, enginePaths: paths, environment: environment,
                                            hookExecutable: "/usr/local/bin/brahma")
        #expect(scratch.notesBefore.hasPrefix("Smoke fixture notes"))
        #expect(scratch.paths.home.path.hasPrefix(paths.runDir.path) && scratch.paths.database.path != paths.database.path)
        #expect(scratch.workspace.path.hasPrefix(paths.workspaces.path) && scratch.workspace.lastPathComponent.hasPrefix("brahma-probe-"))
        let provider = AnthropicFixture.provider()
        let token = rig.probe.registry.mint(ProbeSmoke.grant(provider: provider, model: Self.model, companyId: rig.company.id))
        let configDir = try GatewayConfigDir.prepare(paths: paths, agentId: scratch.agent.id, alert: { _ in }).url
        let launch = GatewayLaunch(baseURL: "http://127.0.0.1:4242/t/", token: token, aliases: GatewayLaunch.aliases(for: ModelClass.allCases),
                                   claudeProxy: "http://127.0.0.1:4243", configDir: configDir.path)
        let request = try scratch.request(gateway: launch)
        let spec = try ClaudeRuntime(baseEnvironment: ["PATH": "/usr/bin:/bin", "HOME": rig.world.userHome.path], userHome: rig.world.userHome)
            .compile(request, RuntimeProbe(runtime: RuntimeCatalog.claude))
        #expect(spec.environment["ANTHROPIC_API_KEY"] == token.value)
        #expect(spec.environment.filter { $0.value.contains(token.value) }.count == 1)
        #expect(spec.environment["ANTHROPIC_BASE_URL"] == "http://127.0.0.1:4242/t/")
        #expect(spec.environment["CLAUDE_CONFIG_DIR"] == configDir.path)
        #expect(!spec.arguments.contains { $0.contains(token.value) })
        if let i = spec.arguments.firstIndex(of: "--model") { #expect(spec.arguments[i + 1] == "brahma-standard") } else { Issue.record("no --model") }
        let mcp = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: request.mcpConfigPath))) as? [String: Any])
        let server = try #require((mcp["mcpServers"] as? [String: Any])?["company"] as? [String: Any])
        let args = try #require(server["args"] as? [String])
        #expect(args.contains(scratch.paths.database.path) && !args.contains(paths.database.path))
        #expect(!String(decoding: try Data(contentsOf: URL(fileURLWithPath: request.mcpConfigPath)), as: UTF8.self).contains(token.value))
        // The judge: unchanged, then the exact line and a post.
        #expect(scratch.judge() == "notes.txt was not changed")
        try Rig.passingSmoke(request)
        #expect(scratch.judge() == nil)
        try (try String(contentsOf: scratch.notes, encoding: .utf8) + "extra\n").write(to: scratch.notes, atomically: true, encoding: .utf8)
        #expect(scratch.judge()?.hasPrefix("notes.txt did not get exactly the expected line") == true)
        // Removal: the scratch home and workspace are gone.
        #expect(scratch.remove(log: { _ in }) == [])
        #expect(!FileManager.default.fileExists(atPath: scratch.paths.home.path) && !FileManager.default.fileExists(atPath: scratch.workspace.path))
        #expect(try rig.scratchLeftovers() == [])
        rig.probe.registry.endTurn(token)
    }
}
