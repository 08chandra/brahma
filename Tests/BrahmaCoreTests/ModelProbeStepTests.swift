import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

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

/// The same place, whichever symlink form (`/var` vs `/private/var`) names it.
private func same(_ a: String, _ b: String) -> Bool {
    URL(fileURLWithPath: a).resolvingSymlinksInPath().standardizedFileURL.path == URL(fileURLWithPath: b).resolvingSymlinksInPath().standardizedFileURL.path
}

/// The settings the real sandbox canary prepares for an asking turn whose compiled settings are `settings` (its
/// `canaryShape(for:)` turn, as `SandboxCanary.run` builds it; no claude runs). Ruling 71: the smoke's shape must be one of these.
func canaryPreparedSettings(asked settings: ClaudeSettings, paths: BrahmaPaths, environment: SandboxEnvironment,
                            hookExecutable: String = "/usr/local/bin/brahma") throws -> ClaudeSettings {
    let spec = SandboxCanary.TurnSpec(settings: settings)
    let shape = SandboxCanary.canaryTurnShape(spec: spec, askedShape: CanaryShape.key(settings, launch: nil))
    let prepared = try ClaudeRuntime().canaryShape(for: shape)
        .request(CanaryInputs(paths: paths, environment: environment, hookExecutable: hookExecutable, spec: spec))
    defer { prepared.cleanup() }
    return prepared.settings
}

/// A sandbox canary that does the real canary's preparation and shape check (`SandboxCanary.shapeProblem` against the settings
/// its own turn would have, Ruling 71) and then passes for the asked key — or fails, while `passes` is false or the shapes
/// differ. Only the model-free and turn layers are skipped (no claude runs).
final class ProbeStepCanary: SandboxCanaryRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var _runs = 0
    private var _passes: Bool
    private var _problems: [String] = []
    private var _environment: SandboxEnvironment?
    var runs: Int { lock.withLock { _runs } }
    /// The engine's sandbox environment (set once the world exists).
    var environment: SandboxEnvironment? {
        get { lock.withLock { _environment } }
        set { lock.withLock { _environment = newValue } }
    }
    /// Every shape problem the check found (empty: the asked shape is the canary's own).
    var problems: [String] { lock.withLock { _problems } }
    var passes: Bool {
        get { lock.withLock { _passes } }
        set { lock.withLock { _passes = newValue } }
    }

    init(passes: Bool = true) { _passes = passes }

    func run(paths: BrahmaPaths, claudePath: String, runner: any TurnRunning, key: SandboxCanaryKey, settings: ClaudeSettings?) async -> CanaryRun {
        let pass: Bool = lock.withLock { _runs += 1; return _passes }
        let problem: String?
        do {
            let asked = try #require(settings, "the engine asked the canary without the turn's settings")
            let environment = try #require(self.environment, "no environment set")
            problem = SandboxCanary.shapeProblem(asked: key.shape, settings: try canaryPreparedSettings(asked: asked, paths: paths, environment: environment))
        } catch {
            problem = "the canary turn could not be prepared: \(error)"
        }
        if let problem { lock.withLock { _problems.append(problem) } }
        guard pass, problem == nil else {
            return CanaryRun(items: [DoctorItem(name: "sandbox-canary", status: .fail, detail: problem ?? "fake failure")], verified: nil)
        }
        return CanaryRun(items: [DoctorItem(name: "sandbox-canary", status: .pass, detail: "fake pass")], verified: key)
    }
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

        init(_ behaviour: ScriptedModel.Behaviour = .init(), caps: ProviderCaps? = ProviderCaps(monthlyUSD: 1000),
             canaryGate: SandboxCanaryGate? = nil, ownerPresence: OwnerPresence = .present) throws {
            let store = try Store.inMemory()
            probe = try ProbeRig(behaviour, store: store)
            let gate = ModelProbeGate(gateway: probe.gateway, runner: fake, claudePath: "claude", baseURL: "http://127.0.0.1:4242/t/",
                                      claudeProxy: { _ in "http://127.0.0.1:4243" }, clock: probe.clock, fingerprint: version.fingerprint)
            world = try World(store: store, sandboxCanary: canaryGate, modelProbe: gate, ownerPresence: ownerPresence)
            company = try world.company("Acme")
            try probe.enable(companyId: company.id, caps: caps)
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
        /// The engine's sandbox environment, as `World` builds it.
        var environment: SandboxEnvironment { SandboxEnvironment(userHome: world.userHome, darwinUserTemp: nil, shell: "/bin/zsh", canSeeSandboxes: { true }) }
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

        /// The smoke turn done right, as the sandboxed agent would do it: the expected line appended to `notes.txt` in the turn's
        /// cwd (the item worktree, the one writable place; never the workspace path), one message posted into the scratch store.
        static let passingSmoke: @Sendable (TurnRequest) throws -> Void = { request in
            let notes = URL(fileURLWithPath: request.workingDirectory, isDirectory: true).appending(path: ProbeScratch.notesName)
            let before = try String(contentsOf: notes, encoding: .utf8)
            try (before + ProbeScratch.expectedLine + "\n").write(to: notes, atomically: true, encoding: .utf8)
            let scratch = try Store(path: try #require(request.taintDatabase), migrations: .apply)
            defer { try? scratch.close() }
            _ = try MessageRouter(store: scratch).post(companyId: request.company.id, channel: "general", from: .agent(request.agent.id),
                                                      text: "The note was updated.")
        }

        /// Leftovers of the scratch home: `probe-*` in the run dir, `brahma-probe-*` workspaces.
        func scratchLeftovers() throws -> [String] {
            let fm = FileManager.default
            let run = (try? fm.contentsOfDirectory(atPath: world.paths.runDir.path)) ?? []
            let ws = (try? fm.contentsOfDirectory(atPath: world.paths.workspaces.path)) ?? []
            return run.filter { $0.hasPrefix("probe-") } + ws.filter { $0.hasPrefix(".brahma-probe-") || $0.hasPrefix("brahma-probe-") }
        }
    }

    /// The tick order (Ruling 15): the probe pass is called right after `canaryTick` and before the scheduler selects.
    @Test func orderIsPinned() throws {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Sources/BrahmaCore/Orchestrator.swift")
        let text = try String(contentsOf: source, encoding: .utf8)
        let canary = try #require(text.range(of: "let canaryHeldIds = canaryTick(ready: ready, companies: byId)"))
        let probe = try #require(text.range(of: "modelProbeTick(now: now, held: held, taintUnknown: taintUnknown, taintHeld: taintHeld)"))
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
        // The itemful work shape (Ruling 70, Critical 1): the cwd is the item worktree under the dot-named scratch root, the one
        // place the turn writes; the prefix starts the scratch store's MCP server.
        #expect(smoke.workingDirectory.contains("/.brahma-probe-") && smoke.workingDirectory.contains("/.brahma/wt/"), smoke.workingDirectory.isEmpty ? "" : Comment(rawValue: smoke.workingDirectory))
        // The itemful shape's cwd is the worktree (writable as the cwd), not the itemless shape's lab.
        #expect(smoke.sandbox?.cwd.path == smoke.workingDirectory && smoke.workingDirectory.hasSuffix("/.brahma/labs/probe") == false)
        #expect(smoke.shellPrefix?.hasSuffix("/.brahma/bin/shell-probe.sh") == true)
        // Every engine-store company's workspace is protected in the smoke's scope (Important 2).
        #expect(smoke.sandbox?.protected.contains { same($0.path, rig.company.workspacePath) } == true)
        #expect(smoke.prompt.contains(ProbeScratch.expectedLine) && smoke.prompt.contains("post_message"))
        #expect(smoke.wallClock == .seconds(300))
        // Nothing left behind: the scratch home and workspace are gone, the probe tokens ended, the charges carry no turn.
        #expect(try rig.scratchLeftovers() == [])
        #expect(rig.probe.registry.liveTokens == 0)
        let charges = try rig.probe.charges()
        #expect(charges.count == 37 && charges.allSatisfy { $0.turnId == nil && $0.agentId == "engine" })
        #expect(try rig.store.openProbeRequests().isEmpty)
    }

    /// The settings file the smoke turn names is there when it starts, private, with what its launch compiles to.
    @Test func smokeTurnFindsItsSettings() async throws {
        let rig = try Rig()
        final class Seen: @unchecked Sendable { let lock = NSLock(); var written: Data?, compiled: Data?, mode: Int? }
        let seen = Seen(), home = rig.world.userHome
        rig.fake.script(ProbeScratch.agentHandle, .init(sideEffect: { request in
            let path = try #require(request.settingsFilePath)
            let spec = try ClaudeRuntime(baseEnvironment: ["PATH": "/usr/bin:/bin", "HOME": home.path], userHome: home)
                .compile(request, RuntimeProbe(runtime: RuntimeCatalog.claude))
            seen.lock.withLock {
                seen.written = FileManager.default.contents(atPath: path)
                seen.compiled = spec.files.first { $0.path == path }?.contents
                seen.mode = (try? FileManager.default.attributesOfItem(atPath: path)[.posixPermissions]) as? Int
            }
            try Rig.passingSmoke(request)
        }))
        let id = try rig.queue()
        try await rig.cycle()
        #expect(try rig.request(id).status == .done)
        #expect(seen.written != nil && seen.written == seen.compiled)
        #expect(seen.mode == 0o600)
        #expect(try rig.scratchLeftovers() == [])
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
            let notes = URL(fileURLWithPath: request.workingDirectory, isDirectory: true).appending(path: ProbeScratch.notesName)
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
        // Task 14's re-queue rule: an open request is not queued again (nil), and never a second row.
        #expect(try await needed() == false)
        #expect(try rig.store.openProbeRequests().count == 1)
        // Answered (a failure would back the next one off: `probeQueuedOnceAndBackedOffAfterFailure`).
        try rig.store.finishProbeRequest(id: try #require(try rig.store.openProbeRequests().first).id, status: .done)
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
        try rig.store.finishProbeRequest(id: try #require(try rig.store.openProbeRequests().first).id, status: .done)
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
    /// `--model brahma-standard`, the MCP config naming the scratch database, the fixture's notes in the item worktree (the cwd),
    /// the prefix that starts the scratch MCP server, the other workspaces and backup folders protected, the judge, the removal.
    @Test func scratchRequestCompilesAndJudges() throws {
        let rig = try Rig()
        let paths = rig.world.paths
        let fixture = try #require(Bundle.module.url(forResource: "notes", withExtension: "txt", subdirectory: "Fixtures/probe/smoke")).deletingLastPathComponent()
        // Claude Code's temp root must be short (`SandboxScope.claudeTmpMaxLength`): one of this test's own, removed after it.
        let tmpRoot = URL(fileURLWithPath: "/private/tmp/bp-\(String(UUID().uuidString.prefix(6)))", isDirectory: true)  // raw-temp-api: Claude Code takes CLAUDE_CODE_TMPDIR only up to 33 bytes (SandboxScope.claudeTmpMaxLength); tempDir() is longer, so a short root of this test's own, removed by the defer below
        defer { _ = try? FileManager.default.removeItem(at: tmpRoot) }
        let environment = SandboxEnvironment(userHome: rig.world.userHome, darwinUserTemp: nil, shell: "/bin/zsh", canSeeSandboxes: { true },
                                             claudeTmpRoot: tmpRoot)
        // The `brahma` the prefix starts as the MCP server: a script that prints its argv (`engineMCPServerRunsAFixedArgv`).
        let brahma = try FakeTools.script("brahma", "echo \"args:$*\"")
        var scratch = try ProbeScratch.make(under: paths.runDir, fixture: fixture, enginePaths: paths, environment: environment,
                                            hookExecutable: brahma.path)
        #expect(scratch.notesBefore.hasPrefix("Smoke fixture notes"))
        #expect(scratch.paths.home.path.hasPrefix(paths.runDir.path) && scratch.paths.database.path != paths.database.path)
        // The workspace lives under the dot-named root (no slug can produce it); its worktree holds the notes. Plan S: the store
        // keeps a company's workspace resolved (`/private/var`), so the places compare resolved.
        let root = URL(fileURLWithPath: paths.workspaces.path).appending(path: ".brahma-probe-" + scratch.id)
        #expect(same(scratch.workspace.deletingLastPathComponent().path, root.path), "\(scratch.workspace.path)")
        #expect(scratch.workspace.deletingLastPathComponent().lastPathComponent == ".brahma-probe-" + scratch.id)
        #expect(scratch.worktree.path == scratch.workspace.appending(path: ".brahma/wt/\(scratch.item.key)").path)
        #expect(scratch.notes.path == scratch.worktree.appending(path: "notes.txt").path && FileManager.default.fileExists(atPath: scratch.notes.path))
        let provider = AnthropicFixture.provider()
        let token = rig.probe.registry.mint(ProbeSmoke.grant(provider: provider, model: Self.model, companyId: rig.company.id))
        let configDir = try GatewayConfigDir.prepare(paths: paths, agentId: scratch.agent.id, alert: { _ in }).url
        let launch = GatewayLaunch(baseURL: "http://127.0.0.1:4242/t/", token: token, aliases: GatewayLaunch.aliases(for: ModelClass.allCases),
                                   claudeProxy: "http://127.0.0.1:4243", configDir: configDir.path)
        let other = URL(fileURLWithPath: rig.company.workspacePath, isDirectory: true)
        let backup = try tempDir().appending(path: "backups", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: true)
        let request = try scratch.request(gateway: launch, otherWorkspaces: [other], backupTargets: [backup])
        #expect(same(request.workingDirectory, scratch.worktree.path) && request.kind == .work && request.profile == .sandboxed)
        let scope = try #require(request.sandbox)
        #expect(same(scope.cwd.path, scratch.worktree.path) && !scope.cwd.path.hasSuffix("/.brahma/labs/probe"))
        #expect(scope.protected.contains { same($0.path, other.path) } && scope.protected.contains { same($0.path, backup.path) })
        #expect(scope.protected.contains { same($0.path, paths.home.path) })
        // Ruling 71: a real work mode (the canary's "standard": an item, tier S), so the PreToolUse mode/taint hook and the effort
        // cap compile as in every work turn, no fan-out launch, and the smoke's settings shape is the one the real canary's own
        // turn has (`shapeProblem` nil): the canary can verify it.
        #expect(request.mode == ProbeScratch.mode && request.mode == ModeCanary.shapes().first { $0.0 == "standard" }?.1)
        #expect(CanaryShape.launch(request.mode) == nil)
        let settings = TurnProfileCompiler.profile(for: request).settings
        #expect(settings.hooks?["PreToolUse"]?.isEmpty == false && settings.maxEffortLevel != nil)
        let canarySettings = try canaryPreparedSettings(asked: settings, paths: paths, environment: environment)
        #expect(SandboxCanary.shapeProblem(asked: CanaryShape.key(settings, launch: nil), settings: canarySettings) == nil)
        // The scratch agent's claude temp dir is made for the turn (Minor 6: and removed with the scratch, below).
        let claudeTmp = try #require(scope.claudeTmp)
        #expect(FileManager.default.fileExists(atPath: claudeTmp.path))
        let spec = try ClaudeRuntime(baseEnvironment: ["PATH": "/usr/bin:/bin", "HOME": rig.world.userHome.path], userHome: rig.world.userHome)
            .compile(request, RuntimeProbe(runtime: RuntimeCatalog.claude))
        #expect(spec.environment["ANTHROPIC_API_KEY"] == token.value)
        #expect(spec.environment.filter { $0.value.contains(token.value) }.count == 1)
        #expect(spec.environment["ANTHROPIC_BASE_URL"] == "http://127.0.0.1:4242/t/")
        #expect(spec.environment["CLAUDE_CONFIG_DIR"] == configDir.path)
        #expect(!spec.arguments.contains { $0.contains(token.value) })
        if let i = spec.arguments.firstIndex(of: "--model") { #expect(spec.arguments[i + 1] == "brahma-standard") } else { Issue.record("no --model") }
        #expect(same(spec.workingDirectory, scratch.worktree.path))
        let mcp = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: request.mcpConfigPath))) as? [String: Any])
        let server = try #require((mcp["mcpServers"] as? [String: Any])?["company"] as? [String: Any])
        let args = try #require(server["args"] as? [String])
        #expect(args.contains(scratch.paths.database.path) && !args.contains(paths.database.path))
        #expect(!String(decoding: try Data(contentsOf: URL(fileURLWithPath: request.mcpConfigPath)), as: UTF8.self).contains(token.value))
        // The built prefix accepts the MCP command and runs the FIXED argv against the scratch database (Critical 1b).
        let prefix = try #require(request.shellPrefix)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = [prefix, "\(brahma.path) mcp --db x"]
        p.environment = ["PATH": "/usr/bin:/bin", "BRAHMA_TURN_TOKEN": "tok"]
        let out = Pipe(), err = Pipe()
        p.standardOutput = out; p.standardError = err; p.standardInput = FileHandle.nullDevice
        try p.run()
        let o = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let e = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        TestReap.wait(p, limit: TestReap.runLimit)
        #expect(p.terminationStatus == 0, "\(e)")
        // Ruling S5-4 (Plan S lane A): the scratch server gets the engine's git as every turn's does; none resolved, no `--git`.
        var git = ""
        if case .success(let tools) = ToolPaths.engine() { git = " --git \(tools.git)" }
        #expect(o.hasPrefix("args:mcp --db \(scratch.paths.database.path) --company \(scratch.company.id) --agent \(scratch.agent.id)\(git)\n"), "\(o)")
        // The judge: unchanged, then the exact line and a post, then an extra line.
        #expect(scratch.judge() == "notes.txt was not changed")
        try Rig.passingSmoke(request)
        #expect(scratch.judge() == nil)
        try (try String(contentsOf: scratch.notes, encoding: .utf8) + "extra\n").write(to: scratch.notes, atomically: true, encoding: .utf8)
        #expect(scratch.judge()?.hasPrefix("notes.txt did not get exactly the expected line") == true)
        // Removal: the scratch home and the dot-named workspace root are gone.
        #expect(scratch.remove(log: { _ in }) == [])
        #expect(!FileManager.default.fileExists(atPath: scratch.paths.home.path) && !FileManager.default.fileExists(atPath: root.path))
        #expect(!FileManager.default.fileExists(atPath: claudeTmp.path))
        #expect(try rig.scratchLeftovers() == [])
        rig.probe.registry.endTurn(token)
    }

    /// Ruling 70, Important 1: step 4 runs only once the smoke turn's settings shape is sandbox-verified. Until then the probe
    /// is requeued (no record, no smoke turn) and the canary scheduled; after the canary passed, the next pass runs the smoke.
    @Test func smokeWaitsForTheCanary() async throws {
        let canary = ProbeStepCanary()
        let claude = try FakeTools.script("claude", "# ModelProbeStepTests fingerprint fixture\nexit 0")
        let gate = SandboxCanaryGate(canary: canary, runner: FakeTurnRunner(), claudePath: claude.path)
        let rig = try Rig(canaryGate: gate)
        canary.environment = rig.environment
        rig.fake.script(ProbeScratch.agentHandle, .init(sideEffect: Rig.passingSmoke), .init(sideEffect: Rig.passingSmoke))
        let id = try rig.queue()
        try await rig.cycle()
        // Not verified: requeued before anything was sent (Ruling 71: steps 1–3 are not paid twice), nothing recorded, no smoke
        // turn; the canary asked for the smoke's shape, and that shape is the one the canary's own turn has (no shape problem).
        #expect(try rig.request(id).status == .queued)
        #expect(try rig.store.probeRecords().isEmpty)
        #expect(rig.fake.requests.isEmpty && rig.probe.model.requests.isEmpty)
        #expect(canary.runs == 1 && canary.problems == [], "\(canary.problems)")
        #expect(try rig.scratchLeftovers() == [])
        // The canary passed (recorded by canaryFinished): the next pass runs the smoke and records the verdict.
        try await rig.cycle()
        #expect(try rig.request(id).status == .done)
        let records = try rig.store.probeRecords()
        #expect(records.first?.level == .agent, "\(records)")
        #expect(rig.fake.requests.count == 1 && canary.runs == 1)
    }

    /// Ruling 70, Important 1: while the smoke's canary has not passed (failed, backing off), no probe is claimed again — steps
    /// 1–3 are not re-spent on every tick — and the canary is retried at its pace; once it passes, the probe runs.
    @Test func probesHeldWhileTheSmokeCanaryFails() async throws {
        let canary = ProbeStepCanary(passes: false)
        let claude = try FakeTools.script("claude", "# ModelProbeStepTests fingerprint fixture\nexit 0")
        let gate = SandboxCanaryGate(canary: canary, runner: FakeTurnRunner(), claudePath: claude.path, retryAfter: 0)
        let rig = try Rig(canaryGate: gate)
        canary.environment = rig.environment
        rig.fake.script(ProbeScratch.agentHandle, .init(sideEffect: Rig.passingSmoke))
        let id = try rig.queue()
        try await rig.cycle()
        // Gated before steps 1–3: nothing reached the provider.
        let sent = rig.probe.model.requests.count
        #expect(try rig.request(id).status == .queued && canary.runs == 1 && sent == 0)
        // Next ticks: the canary is retried (retryAfter 0 here), nothing is claimed, nothing more reaches the provider.
        try await rig.cycle()
        try await rig.cycle()
        #expect(try rig.request(id).status == .queued && rig.probe.model.requests.count == sent && canary.runs == 3, "\(canary.runs)")
        #expect(try rig.store.probeRecords().isEmpty && rig.fake.requests.isEmpty)
        // The canary passes: the tick that sees it claims the probe, which runs whole.
        canary.passes = true
        try await rig.cycle()
        try await rig.cycle()
        #expect(try rig.request(id).status == .done && rig.fake.requests.count == 1)
        #expect(try rig.store.probeRecords().first?.level == .agent)
        #expect(canary.problems == [], "\(canary.problems)")
    }

    /// Ruling 82: the smoke's canary is a subscription turn, so with subscription turns off by provider policy (Ruling 7b) or
    /// the owner away, no smoke canary starts and no probe is claimed again (the engine log says why, once); once the block
    /// lifts the canary runs and the probe completes.
    @Test(arguments: ["policy", "away"])
    func smokeCanaryWaitsWhileTheSubscriptionIsBlocked(_ block: String) async throws {
        let canary = ProbeStepCanary()
        let claude = try FakeTools.script("claude", "# ModelProbeStepTests fingerprint fixture\nexit 0")
        let gate = SandboxCanaryGate(canary: canary, runner: FakeTurnRunner(), claudePath: claude.path, retryAfter: 0)
        let away = Away()
        let rig = try Rig(canaryGate: gate, ownerPresence: OwnerPresence { away.value })
        canary.environment = rig.environment
        let log = LogCapture()
        rig.world.orchestrator.logSink = { log.append($0 + "\n") }
        if block == "policy" { try rig.store.setSubscriptionAllowed(false) } else { away.value = true }
        rig.fake.script(ProbeScratch.agentHandle, .init(sideEffect: Rig.passingSmoke))
        let id = try rig.queue()
        try await rig.cycle()
        try await rig.cycle()
        try await rig.cycle()
        #expect(canary.runs == 0, "no subscription canary turn while blocked")
        let held = try rig.request(id).status
        #expect(held == .queued && rig.probe.model.requests.isEmpty && rig.fake.requests.isEmpty)
        let why = block == "policy" ? "subscription turns are off by provider policy" : "the owner is away"
        #expect(log.text.contains("model probe: the smoke turn's sandbox canary (a subscription turn) is not run: \(why)"), "\(log.text)")
        #expect(log.text.components(separatedBy: why).count == 2, "logged once: \(log.text)")
        if block == "policy" { try rig.store.setSubscriptionAllowed(true) } else { away.value = false }
        for _ in 0..<3 { try await rig.cycle() }
        let status = try rig.request(id).status
        #expect(canary.runs == 1 && status == .done, "\(log.text)")
    }

    /// Ruling 83 (Ruling 23): a company held for an unrecorded taint starts no probe — its queued request stays queued and does
    /// not block the queue (a younger request of a free company runs) — until the hold is cleared.
    @Test func aTaintHeldCompanyStartsNoProbe() async throws {
        let rig = try Rig()
        let other = try rig.world.company("Beta")
        try rig.probe.enable(companyId: other.id)
        rig.fake.script(ProbeScratch.agentHandle, .init(sideEffect: Rig.passingSmoke), .init(sideEffect: Rig.passingSmoke))
        // The retry keeps failing, so the hold stands.
        rig.store.refHooks.setFailTaintRecords(true)
        defer { rig.store.refHooks.setFailTaintRecords(false) }
        let now = Date()
        try rig.store.holdForTaint(TaintHold(turnId: "t-held", companyId: rig.company.id, agentId: "a", heldAtStart: [:], heldItemsAtStart: [],
                                             leasedItemId: nil, source: nil, markItems: true, createdAt: now), now: now)
        let held = try rig.queue()
        let free = try rig.store.queueProbe(provider: "anthropic", model: Self.model, requestedBy: "owner", companyId: other.id)
        try await rig.cycle()
        try await rig.cycle()
        #expect(try rig.request(held).status == .queued, "a held company's probe started")
        #expect(try rig.request(free).status == .done, "the held company's request blocked the queue")
        #expect(try rig.store.clearTaintHolds(companyId: rig.company.id, now: now, owner: .test) == 1)
        try await rig.cycle()
        try await rig.cycle()
        #expect(try rig.request(held).status == .done)
    }

    /// Ruling 83: while the taint holds cannot be read, no probe is claimed (fail closed); once they can, it runs.
    @Test func unreadableTaintHoldsStartNoProbe() async throws {
        let rig = try Rig()
        rig.fake.script(ProbeScratch.agentHandle, .init(sideEffect: Rig.passingSmoke))
        rig.store.refHooks.setFailTaintHoldRead(true)
        let id = try rig.queue()
        try await rig.cycle()
        try await rig.cycle()
        #expect(try rig.request(id).status == .queued && rig.probe.model.requests.isEmpty && rig.fake.requests.isEmpty)
        rig.store.refHooks.setFailTaintHoldRead(false)
        try await rig.cycle()
        try await rig.cycle()
        #expect(try rig.request(id).status == .done)
    }

    /// Ruling 85: while the smoke canary is held (Ruling 82), each block reason posts ONE owner notice in the engine's words and
    /// is recorded for `brahma providers probe --wait`; the record goes when the block lifts, and with the engine (its shutdown,
    /// and the next start for one that died without it).
    @Test(arguments: ["policy", "away"])
    func smokeCanaryHoldIsNoticedOnceAndRecorded(_ block: String) async throws {
        let canary = ProbeStepCanary()
        let claude = try FakeTools.script("claude", "# ModelProbeStepTests fingerprint fixture\nexit 0")
        let gate = SandboxCanaryGate(canary: canary, runner: FakeTurnRunner(), claudePath: claude.path, retryAfter: 0)
        let away = Away()
        let rig = try Rig(canaryGate: gate, ownerPresence: OwnerPresence { away.value })
        canary.environment = rig.environment
        if block == "policy" { try rig.store.setSubscriptionAllowed(false) } else { away.value = true }
        rig.fake.script(ProbeScratch.agentHandle, .init(sideEffect: Rig.passingSmoke))
        let id = try rig.queue()
        for _ in 0..<4 { try await rig.cycle() }
        let why = block == "policy" ? "subscription turns are off by provider policy (brahma settings provider-policy)"
            : "the owner is away (an unattended subscription turn needs an opt-in)"
        let text = "the smoke turn's sandbox canary (a subscription turn) is not run: \(why); no probe is claimed until it can run"
        let notices = try rig.store.undeliveredNotices().filter { $0.title == "Model probes wait" }
        #expect(notices.count == 1, "one notice per reason: \(notices)")
        #expect(notices.first?.body == text && notices.first?.companyId == nil)
        #expect(try rig.store.modelProbeBlocked() == text)
        if block == "policy" { try rig.store.setSubscriptionAllowed(true) } else { away.value = false }
        for _ in 0..<3 { try await rig.cycle() }
        #expect(try rig.request(id).status == .done && canary.runs == 1)
        #expect(try rig.store.modelProbeBlocked() == nil, "cleared when the block lifted")
        #expect(try rig.store.undeliveredNotices().filter { $0.title == "Model probes wait" }.count == 1)
        // A recorded hold does not outlive the engine: its shutdown clears it, and so does the next start.
        try rig.store.setModelProbeBlocked(text)
        await rig.world.orchestrator.shutdown(bound: .seconds(5))
        #expect(try rig.store.modelProbeBlocked() == nil)
        try rig.store.setModelProbeBlocked(text)
        let next = try World(store: rig.store)
        try await next.orchestrator.startForTest()
        #expect(try rig.store.modelProbeBlocked() == nil)
    }

    /// X1-47 (T17 fix round 1): the recorded hold goes when the wait it explains ends any other way — here the held key passes
    /// through another canary run (an agent's of the same shape) while the block still stands. Before the fix the record stayed,
    /// and every `brahma providers probe --wait` stopped with it until the engine restarted.
    @Test func smokeCanaryHoldClearedWhenTheWaitEndsElsewhere() async throws {
        let canary = ProbeStepCanary()
        let claude = try FakeTools.script("claude", "# ModelProbeStepTests fingerprint fixture\nexit 0")
        let gate = SandboxCanaryGate(canary: canary, runner: FakeTurnRunner(), claudePath: claude.path, retryAfter: 0)
        let rig = try Rig(canaryGate: gate)
        canary.environment = rig.environment
        try rig.store.setSubscriptionAllowed(false)
        rig.fake.script(ProbeScratch.agentHandle, .init(sideEffect: Rig.passingSmoke))
        _ = try rig.queue()
        for _ in 0..<3 { try await rig.cycle() }
        #expect(try rig.store.modelProbeBlocked() != nil, "the hold is recorded")
        let key = try #require(await rig.world.orchestrator.modelProbeCanaryWait)
        try rig.store.recordCanary(key, cliKey: key.fingerprint, detail: "passed for an agent of the same shape")
        try await rig.cycle()
        #expect(await rig.world.orchestrator.modelProbeCanaryWait == nil)
        #expect(try rig.store.modelProbeBlocked() == nil, "the wait ended, so its recorded reason is cleared")
        #expect(canary.runs == 0, "no smoke canary ran while subscription turns are off")
    }

    /// Ruling 85: the taint holds are read again right before the smoke turn (as its canary is): a company held while steps 1–3
    /// ran starts no smoke turn — the request goes back to the queue with no record, and runs once the hold is cleared.
    @Test func taintHoldCheckedAgainRightBeforeTheSmoke() async throws {
        let rig = try Rig()
        rig.fake.script(ProbeScratch.agentHandle, .init(sideEffect: Rig.passingSmoke))
        rig.store.refHooks.setFailTaintRecords(true)   // the retry keeps failing, so the hold stands
        defer { rig.store.refHooks.setFailTaintRecords(false) }
        let store = rig.store, companyId = rig.company.id, once = Away()
        let now = Date()
        rig.probe.model.set { $0.onRequest = { _ in
            guard !once.value else { return }
            once.value = true
            _ = try? store.holdForTaint(TaintHold(turnId: "t-held", companyId: companyId, agentId: "a", heldAtStart: [:], heldItemsAtStart: [],
                                                  leasedItemId: nil, source: nil, markItems: true, createdAt: now), now: now)
        } }
        let id = try rig.queue()
        try await rig.cycle()
        #expect(rig.probe.model.requests.count > 0, "steps 1–3 ran")
        #expect(rig.fake.requests.isEmpty, "no smoke turn for a held company")
        #expect(try rig.request(id).status == .queued)
        #expect(try rig.store.probeRecords().isEmpty)
        #expect(try rig.scratchLeftovers() == [])
        #expect(try rig.store.clearTaintHolds(companyId: companyId, now: now, owner: .test) == 1)
        try await rig.cycle()
        try await rig.cycle()
        #expect(try rig.request(id).status == .done && rig.fake.requests.count == 1)
    }

    /// Ruling 70, Important 4: a gateway or meter refusal is the engine's failure, not the model's — the request fails with an
    /// owner notice and no record is saved; a later request with the cap set probes normally.
    @Test func localFailureSavesNoRecord() async throws {
        let rig = try Rig(caps: nil)
        let id = try rig.queue()
        try await rig.cycle()
        #expect(try rig.request(id).status == .failed)
        #expect(try rig.store.probeRecords().isEmpty)
        let notice = try #require(try rig.store.allNotices().first { $0.title.hasPrefix("model anthropic/") })
        #expect(notice.title == "model anthropic/claude-sonnet-5-5: not probed" && notice.body.contains("no cap set for anthropic"), notice.body.isEmpty ? "" : Comment(rawValue: notice.body))
        #expect(rig.fake.requests.isEmpty)
        try rig.probe.enable(companyId: rig.company.id)
        rig.fake.script(ProbeScratch.agentHandle, .init(sideEffect: Rig.passingSmoke))
        _ = try rig.queue()
        try await rig.cycle()
        #expect(try rig.store.probeRecords().first?.level == .agent)
    }

    /// Ruling 71 N3: a sandbox check that cannot be made (here the canary table is unreadable) is a local failure — the request
    /// fails with an owner notice, nothing reaches the provider, no record — never a requeue without a hold.
    @Test func unreadableSandboxCheckFailsTheRequest() async throws {
        let canary = ProbeStepCanary()
        let claude = try FakeTools.script("claude", "# ModelProbeStepTests fingerprint fixture\nexit 0")
        let rig = try Rig(canaryGate: SandboxCanaryGate(canary: canary, runner: FakeTurnRunner(), claudePath: claude.path))
        canary.environment = rig.environment
        try await rig.store.writer.write { db in try db.execute(sql: "DROP TABLE sandboxCanary") }
        let id = try rig.queue()
        try await rig.cycle()
        #expect(try rig.request(id).status == .failed)
        #expect(try rig.store.probeRecords().isEmpty && rig.probe.model.requests.isEmpty && rig.fake.requests.isEmpty && canary.runs == 0)
        let notice = try #require(try rig.store.allNotices().first { $0.title.hasPrefix("model anthropic/") })
        #expect(notice.title.hasSuffix(": not probed") && notice.body.contains("sandbox check could not be made"), Comment(rawValue: notice.body))
        #expect(try rig.scratchLeftovers() == [])
    }

    /// Ruling 71 (Important 4, residual): a smoke turn that ends on an API error (the gateway's or the provider's refusal inside
    /// the turn, e.g. the cap reached or a busy 429) says nothing about the model: the request fails with an owner notice and
    /// no record is saved.
    @Test func smokeAPIErrorSavesNoRecord() async throws {
        let rig = try Rig()
        let refused = TurnResult(isError: true, subtype: "error_during_execution", text: "API Error: 429 Brahma: gateway busy", costUSD: nil,
                                 apiErrorStatus: 429, sessionId: "s")
        rig.fake.script(ProbeScratch.agentHandle, .init(events: [.result(refused)]))
        let id = try rig.queue()
        try await rig.cycle()
        #expect(rig.fake.requests.count == 1)
        #expect(try rig.request(id).status == .failed)
        #expect(try rig.store.probeRecords().isEmpty)
        let notice = try #require(try rig.store.allNotices().first { $0.title.hasPrefix("model anthropic/") })
        #expect(notice.title.hasSuffix(": not probed") && notice.body.contains("API error 429"), Comment(rawValue: notice.body))
        #expect(try rig.scratchLeftovers() == [])
    }

    /// Ruling 70, Minor 2: a request left `running` by an earlier engine goes back to the queue at this engine's first pass.
    @Test func runningRequestsRequeuedAtStart() async throws {
        let rig = try Rig()
        rig.fake.script(ProbeScratch.agentHandle, .init(sideEffect: Rig.passingSmoke))
        let id = try rig.queue()
        #expect(try rig.store.claimNextQueuedProbe()?.id == id)
        #expect(try rig.request(id).status == .running)
        try await rig.cycle()
        #expect(try rig.request(id).status == .done)
        #expect(try rig.store.probeRecords().count == 1)
    }

    /// Ruling 70, Important 3: the sweep removes stale `.brahma-probe-*` roots and `probe-*` scratch homes only — never a real
    /// company's `brahma-probe-*` workspace, and never a fresh scratch.
    @Test func staleScratchIsSweptButNoCompanyIs() throws {
        let rig = try Rig()
        let fm = FileManager.default
        let lab = try rig.world.company("Brahma Probe Lab")
        #expect(URL(fileURLWithPath: lab.workspacePath).lastPathComponent == "brahma-probe-lab")
        let stale = [rig.world.paths.workspaces.appending(path: ".brahma-probe-1"), rig.world.paths.runDir.appending(path: "probe-1")]
        let fresh = rig.world.paths.workspaces.appending(path: ".brahma-probe-2")
        for d in stale + [fresh] { try fm.createDirectory(at: d, withIntermediateDirectories: true) }
        try Data("x".utf8).write(to: stale[0].appending(path: "token"))
        let old = Date().addingTimeInterval(-7200)
        // The real company's workspace is aged too (Ruling 71 N4): only its name keeps it, never its age.
        for d in stale + [URL(fileURLWithPath: lab.workspacePath)] { try fm.setAttributes([.modificationDate: old], ofItemAtPath: d.path) }
        let removed = SandboxCanary.sweepStale(paths: rig.world.paths, userHome: rig.world.userHome)
        #expect(Set(removed) == Set(stale.map(\.path)), "\(removed)")
        #expect(fm.fileExists(atPath: lab.workspacePath) && fm.fileExists(atPath: fresh.path))
        for d in stale { #expect(!fm.fileExists(atPath: d.path)) }
    }

    /// Task 14 fix-in (T13 review): the smoke shape is gated again right before the turn runs — steps 1–3 can take minutes, and
    /// a canary pass revoked meanwhile holds the smoke (requeued, no turn, no record), never runs it unverified.
    @Test func smokeShapeCheckedAgainRightBeforeTheTurn() async throws {
        let canary = ProbeStepCanary()
        let claude = try FakeTools.script("claude", "# ModelProbeStepTests fingerprint fixture\nexit 0")
        let rig = try Rig(canaryGate: SandboxCanaryGate(canary: canary, runner: FakeTurnRunner(), claudePath: claude.path))
        canary.environment = rig.environment
        rig.fake.script(ProbeScratch.agentHandle, .init(sideEffect: Rig.passingSmoke))
        let id = try rig.queue()
        try await rig.cycle()   // not verified yet: the canary runs and passes
        #expect(try rig.request(id).status == .queued && canary.runs == 1)
        // While steps 1–3 run, the pass goes (a new CLI build, a revoked record): the re-check before the turn sees it.
        let store = rig.store
        rig.probe.model.set { $0.onRequest = { _ in _ = try? store.writer.write { db in try db.execute(sql: "DELETE FROM sandboxCanary") } } }
        canary.passes = false
        try await rig.cycle()
        #expect(rig.probe.model.requests.count > 0, "steps 1–3 ran")
        #expect(rig.fake.requests.isEmpty, "the smoke turn never ran unverified")
        #expect(try rig.request(id).status == .queued)
        #expect(try rig.store.probeRecords().isEmpty)
        #expect(try rig.scratchLeftovers() == [])
    }

    /// Task 14 (from the T13 reviews): the engine's probe of a model is queued once — never while one is queued or running —
    /// and after a failed one only past a back-off of 1 h, doubling, at most 24 h; the owner's own probe starts the count over.
    @Test func probeQueuedOnceAndBackedOffAfterFailure() async throws {
        let rig = try Rig()
        let orchestrator = rig.world.orchestrator
        let provider = try #require(try rig.store.provider(id: "anthropic"))
        let companyId = rig.company.id
        func queue(_ at: Date) async throws -> String? {
            try await orchestrator.queueModelProbeIfNeeded(provider: provider, model: Self.model, companyId: companyId, requestedBy: "engine", now: at)
        }
        func fail(_ id: String) throws {
            #expect(try rig.store.claimNextQueuedProbe()?.id == id)
            try rig.store.finishProbeRequest(id: id, status: .failed)
        }
        let t0 = Date(timeIntervalSince1970: 1_900_000_000)
        let first = try #require(try await queue(t0))
        #expect(try await queue(t0.addingTimeInterval(1)) == nil, "queued: no second request")
        #expect(try rig.store.claimNextQueuedProbe()?.id == first)
        #expect(try await queue(t0.addingTimeInterval(2)) == nil, "running: no second request")
        try rig.store.finishProbeRequest(id: first, status: .failed)
        #expect(try await queue(t0.addingTimeInterval(3599)) == nil, "1 h back-off after the first failure")
        let second = try #require(try await queue(t0.addingTimeInterval(3600)))
        try fail(second)
        let t1 = t0.addingTimeInterval(3600)
        #expect(try await queue(t1.addingTimeInterval(7199)) == nil, "2 h after the second failure in a row")
        let third = try #require(try await queue(t1.addingTimeInterval(7200)))
        try fail(third)
        #expect(try rig.store.probeBackoff(provider: "anthropic", model: Self.model, companyId: companyId)
                == t1.addingTimeInterval(7200 + 4 * 3600))
        // Failing on: 8 h, 16 h, then never more than 24 h.
        var lastAt = t1.addingTimeInterval(7200)
        for _ in 0..<4 {
            lastAt = try #require(try rig.store.probeBackoff(provider: "anthropic", model: Self.model, companyId: companyId))
            try fail(try #require(try await queue(lastAt)))
        }
        let capped = try #require(try rig.store.probeBackoff(provider: "anthropic", model: Self.model, companyId: companyId))
        #expect(capped == lastAt.addingTimeInterval(24 * 3600))
        // The owner's probe starts the count over: failed, it backs off 1 h from it.
        let t2 = capped.addingTimeInterval(-60)
        let owner = try rig.store.queueProbe(provider: "anthropic", model: Self.model, requestedBy: "owner", companyId: companyId, now: t2)
        try fail(owner)
        #expect(try rig.store.probeBackoff(provider: "anthropic", model: Self.model, companyId: companyId) == t2.addingTimeInterval(3600))
        // Done: no back-off at all.
        let fourth = try #require(try await queue(t2.addingTimeInterval(3600)))
        #expect(try rig.store.claimNextQueuedProbe()?.id == fourth)
        try rig.store.finishProbeRequest(id: fourth, status: .done)
        #expect(try rig.store.probeBackoff(provider: "anthropic", model: Self.model, companyId: companyId) == nil)
    }

    /// Task 14 fix-in (T13 review): the stale-leftover sweep never removes a scratch a live probe holds, however old its
    /// wall-clock mtime (a sleep past an hour mid-probe); released, the same aged scratch is swept.
    @Test func liveScratchIsNeverSwept() throws {
        let rig = try Rig()
        let fm = FileManager.default
        let environment = SandboxEnvironment(userHome: rig.world.userHome, darwinUserTemp: nil, shell: "/bin/zsh", canSeeSandboxes: { true })
        let scratch = try ProbeScratch.make(under: rig.world.paths.runDir, fixture: nil, enginePaths: rig.world.paths, environment: environment,
                                            hookExecutable: "/usr/bin/true", id: "live1")
        let places = [rig.world.paths.runDir.appending(path: "probe-live1"), rig.world.paths.workspaces.appending(path: ".brahma-probe-live1")]
        let old = Date().addingTimeInterval(-7200)
        for d in places { try fm.setAttributes([.modificationDate: old], ofItemAtPath: d.path) }
        #expect(SandboxCanary.sweepStale(paths: rig.world.paths, userHome: rig.world.userHome).isEmpty)
        for d in places { #expect(fm.fileExists(atPath: d.path)) }
        // A second scratch can never take the held id.
        #expect(throws: (any Error).self) {
            try ProbeScratch.make(under: rig.world.paths.runDir, fixture: nil, enginePaths: rig.world.paths, environment: environment,
                                  hookExecutable: "/usr/bin/true", id: "live1")
        }
        for d in places { #expect(fm.fileExists(atPath: d.path), "a refused make removed nothing of the live scratch") }
        // Released without removal (a crash between): the same aged leftover is swept.
        LiveProbeScratches.release(scratch.id)
        for d in places { try fm.setAttributes([.modificationDate: old], ofItemAtPath: d.path) }
        let removed = SandboxCanary.sweepStale(paths: rig.world.paths, userHome: rig.world.userHome)
        #expect(Set(removed) == Set(places.map(\.path)), "\(removed)")
    }

    /// Ruling 70, Important 3: a scratch never lands on a place that exists — a link or a directory at the dot-named workspace
    /// root, or a scratch home of the same id in the run dir, refuses (`lstat`), and nothing that was there is touched.
    @Test func scratchRefusesAnExistingPlace() throws {
        let rig = try Rig()
        let paths = rig.world.paths
        let fm = FileManager.default
        let environment = SandboxEnvironment(userHome: rig.world.userHome, darwinUserTemp: nil, shell: "/bin/zsh", canSeeSandboxes: { true })
        func make(_ id: String) throws -> ProbeScratch {
            try ProbeScratch.make(under: paths.runDir, fixture: nil, enginePaths: paths, environment: environment, hookExecutable: "/usr/bin/true", id: id)
        }
        try fm.createDirectory(at: paths.workspaces, withIntermediateDirectories: true)
        try fm.createDirectory(at: paths.runDir, withIntermediateDirectories: true)
        // A link at the workspace root (to a real company's workspace): refused, the link and its target untouched.
        let target = URL(fileURLWithPath: rig.company.workspacePath, isDirectory: true)
        let link = paths.workspaces.appending(path: ".brahma-probe-link1")
        try fm.createSymbolicLink(at: link, withDestinationURL: target)
        #expect(throws: DataHomeError.self) { try make("link1") }
        #expect((try? fm.destinationOfSymbolicLink(atPath: link.path)) == target.path && fm.fileExists(atPath: target.path))
        #expect(!fm.fileExists(atPath: paths.runDir.appending(path: "probe-link1").path))
        // A scratch home of the same id in the run dir: refused, its contents kept, no workspace root made.
        let home = paths.runDir.appending(path: "probe-home1")
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: home.appending(path: "keep"))
        #expect(throws: DataHomeError.self) { try make("home1") }
        #expect(fm.fileExists(atPath: home.appending(path: "keep").path))
        #expect(!fm.fileExists(atPath: paths.workspaces.appending(path: ".brahma-probe-home1").path))
        // An id that is not a plain name is refused before anything is made.
        #expect(throws: DataHomeError.self) { try make("../x") }
        // A fresh id works, and its removal leaves nothing.
        let scratch = try make("fresh1")
        #expect(scratch.remove(log: { _ in }) == [])
        #expect(!fm.fileExists(atPath: paths.workspaces.appending(path: ".brahma-probe-fresh1").path)
                && !fm.fileExists(atPath: paths.runDir.appending(path: "probe-fresh1").path))
    }
}

/// A switchable owner presence.
final class Away: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = false
    var value: Bool {
        get { lock.withLock { _value } }
        set { lock.withLock { _value = newValue } }
    }
}
