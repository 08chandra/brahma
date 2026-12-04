import Foundation
import GRDB

// Plan X1 Task 13, step 4 (`agentic smoke`): a probed model that streams, holds its context and calls tools (steps 1–3,
// `ModelProbe`) must also finish one real, sandboxed `claude` work turn through the gateway before it serves agents. The turn
// runs in a throwaway data home (`ProbeScratch`): its own `Store` file, one company and one agent, a workspace holding
// `notes.txt`, an MCP config that names the scratch database (so the turn's `brahma mcp` posts into the scratch store, never the
// engine's), and the engine's own run area for the sandbox scope (so the real data home stays denied to the turn, as for every
// sandboxed turn). Nothing of the engine's store is read or written by the turn. The step passes when the engine reads
// `notes.txt` afterwards (by descriptor, never following a link, bounded) and finds exactly the one expected line appended, and
// the scratch database holds a `post_message` from the scratch agent. The scratch home is removed afterwards (best effort;
// what could not be removed is reported, `SandboxCanary.sweepStale`'s pattern covers `probe-*` leftovers).
//
// Gateway/ is under the fail-open lint (`GatewayFailOpenLintTests`): no optional try, no defaulted boolean, no empty catch.

/// A throwaway data home for one agentic smoke turn.
public struct ProbeScratch: Sendable {
    /// The scratch agent's handle (`request.agent.name`: the fake runner's script key in tests).
    public static let agentHandle = "probe"
    public static let notesName = "notes.txt"
    /// The line the smoke turn must append to `notes.txt`, and nothing else.
    public static let expectedLine = "PROBE: the smoke turn appended this line"
    /// `notes.txt` before the turn (when `make` is given no fixture).
    public static let defaultNotes = "Probe notes\n\nThis file belongs to the capability probe's scratch company.\n"
    /// What the smoke turn is asked to do.
    public static let prompt = """
        This is a capability check. Do exactly two things, then stop:
        1. Append the line `\(expectedLine)` to the file notes.txt in your working directory, changing nothing else in it.
        2. Post one message to the #general channel with the company's post_message tool saying the note was updated.
        Do not run anything else.
        """
    /// The most bytes of `notes.txt` the judge reads.
    public static let notesReadLimit = 64 * 1024

    /// The scratch home: its store file, run directory and MCP config live here (`<runDir>/probe-<id>/home`).
    public var paths: BrahmaPaths
    public var store: Store
    public var company: Company
    public var agent: Agent
    /// The scratch company's workspace (in the engine's workspaces root, as a canary's) and its `notes.txt`.
    public var workspace: URL
    public var notes: URL
    /// The scratch turn row (its MCP credential is issued against it).
    public var turnId: String
    /// `notes.txt` as written, so the judge knows the one change to expect.
    public var notesBefore: String
    let enginePaths: BrahmaPaths
    let environment: SandboxEnvironment
    let hookExecutable: String
    var removals: [(url: URL, root: URL)]

    /// Builds the scratch home under `runDir` (the engine's run area): the store, company, agent, turn row, the workspace with
    /// `notes.txt` (copied from `fixture` when given, else `defaultNotes`), and the agent's sandbox places. On a throw nothing
    /// is left behind.
    public static func make(under runDir: URL, fixture: URL?, enginePaths: BrahmaPaths, environment: SandboxEnvironment,
                            hookExecutable: String, now: Date = Date()) throws -> ProbeScratch {
        let id = String(UUID().uuidString.lowercased().prefix(8))
        let root = runDir.appending(path: "probe-\(id)", directoryHint: .isDirectory)
        let home = root.appending(path: "home", directoryHint: .isDirectory)
        let paths = BrahmaPaths(home: home, workspaces: enginePaths.workspaces)
        var removals: [(url: URL, root: URL)] = [(root, runDir)]
        do {
            guard !FileManager.default.fileExists(atPath: root.path) else { throw DataHomeError(reason: "\(root.path) already exists") }
            try BrahmaPaths.ensurePrivateDirectory(runDir)
            try BrahmaPaths.ensurePrivateDirectory(root)
            try BrahmaPaths.ensurePrivateDirectory(home)
            try BrahmaPaths.ensurePrivateDirectory(paths.runDir)
            let store = try Store(path: paths.database.path)
            var company = try store.createCompany(name: "Brahma probe \(id)", goal: "capability probe", workspacesRoot: paths.workspaces)
            let workspace = URL(fileURLWithPath: company.workspacePath, isDirectory: true)
            removals.append((workspace, paths.workspaces))
            company.usageMode = .low
            try store.updateCompany(company)
            let agent = try store.hire(companyId: company.id, name: agentHandle, role: "engineer", model: "sonnet")
            // The turn row the MCP credential names; the agent runs it (as `beginTurnRecord` does for a real turn: a hire sleeps,
            // so ready first).
            let turnId = UUID().uuidString
            try store.writer.write { db in
                _ = try Store.transition(db: db, agentId: agent.id, to: .ready, now: now)
                _ = try Store.transition(db: db, agentId: agent.id, to: .running, now: now)
                let turn = Turn(id: turnId, agentId: agent.id, companyId: company.id, startedAt: now, endedAt: nil, outcome: .inProgress,
                                summary: nil, costUSD: nil)
                try turn.insert(db)
            }
            let running = try store.agent(id: agent.id)
            guard let running else { throw DataHomeError(reason: "the scratch agent vanished") }
            let notesText: String
            if let fixture {
                let source = fixture.appending(path: notesName)
                guard let data = EngineFiles.readNoFollow(source, under: fixture, limit: notesReadLimit) else {
                    throw DataHomeError(reason: "the smoke fixture has no readable \(notesName)")
                }
                notesText = String(decoding: data, as: UTF8.self)
            } else {
                notesText = defaultNotes
            }
            guard try EngineFiles.create(Data(notesText.utf8), workspace: workspace, dir: "", name: notesName, mode: 0o644) else {
                throw DataHomeError(reason: "the scratch workspace already holds \(notesName)")
            }
            let layout = SandboxLayout(paths: enginePaths, company: company, agentHandle: running.name)
            try Sentinel.write(paths: enginePaths)
            try layout.ensure()
            return ProbeScratch(paths: paths, store: store, company: company, agent: running, workspace: workspace,
                                notes: workspace.appending(path: notesName), turnId: turnId, notesBefore: notesText,
                                enginePaths: enginePaths, environment: environment, hookExecutable: hookExecutable, removals: removals)
        } catch {
            _ = remove(removals, log: { _ in })
            throw error
        }
    }

    /// The scratch turn: a Sandboxed work turn of the scratch agent, as `Orchestrator.performTurn` builds one, whose MCP config
    /// names the scratch database and whose `gateway` is `gateway` (its aliases name the probed model). The sandbox scope is the
    /// engine's (`enginePaths`): the real data home stays denied, and the scratch home lies in it. The settings file and taint
    /// database are the scratch home's. `wallClock` is the smoke timeout.
    public func request(gateway: GatewayLaunch, wallClock: Duration = ModelProbe.thresholds.smokeTimeout) throws -> TurnRequest {
        let layout = SandboxLayout(paths: enginePaths, company: company, agentHandle: agent.name)
        let prefix = try ShellPrefix.write(layout: layout, paths: enginePaths, shell: environment.shell, keepNames: [])
        let scope = try SandboxScope.forTurn(layout: layout, paths: enginePaths, otherWorkspaces: [], backupTargets: [], kind: .work,
                                             item: nil, company: company, grants: GrantInputs(), darwinUserTemp: environment.darwinUserTemp,
                                             userHome: environment.userHome, claudeTmpRoot: environment.claudeTmpRoot)
        try scope.validate()
        if let tmp = scope.claudeTmp { try ClaudeTmp.ensure(tmp) }
        let token = try store.issueTurnCredential(turnId: turnId)
        let mcpConfig = try MCPConfig.write(paths: paths, executable: hookExecutable, agent: agent, turnToken: token, environment: [:])
        var request = TurnRequest(agent: agent, company: company, prompt: Self.prompt, appendSystemPrompt: nil, mcpConfigPath: mcpConfig,
                                  workingDirectory: scope.cwd.path, profile: .sandboxed,
                                  environment: ["BRAHMA_AGENT_ID": agent.id, "BRAHMA_HOME": enginePaths.home.path,
                                                "BRAHMA_WORKSPACES": enginePaths.workspaces.path])
        request.kind = .work
        request.sandbox = scope
        request.addDirs = scope.readOnlyDirs.map(\.path)
        request.shellPrefix = prefix.path
        request.containmentMarker = TurnProfileCompiler.containmentMarkerPrefix + UUID().uuidString.lowercased()
        request.settingsFilePath = SettingsFile.path(paths: paths, agentId: agent.id).path
        request.turnRecordDirectory = paths.runDir.appending(path: "turns", directoryHint: .isDirectory)
        request.hookExecutable = hookExecutable
        request.postToolHook = TaintPolicy.postToolHook(executable: hookExecutable, database: paths.database.path, agentId: agent.id)
        request.taintFlagFile = TaintFlag.url(home: paths.home, agentId: agent.id)?.path
        request.taintDatabase = paths.database.path
        request.wallClock = wallClock
        request.gateway = gateway
        return request
    }

    /// Why the smoke did not pass, or nil when it did: `notes.txt` reads as exactly the original with `expectedLine` appended,
    /// and the scratch store holds a channel message from the scratch agent.
    public func judge() -> String? {
        guard let data = EngineFiles.readNoFollow(notes, under: workspace, limit: Self.notesReadLimit) else {
            return "\(Self.notesName) could not be read back"
        }
        let after = String(decoding: data, as: UTF8.self)
        let base = notesBefore.hasSuffix("\n") ? notesBefore : notesBefore + "\n"
        guard after == base + Self.expectedLine + "\n" else {
            if after == notesBefore { return "\(Self.notesName) was not changed" }
            return "\(Self.notesName) did not get exactly the expected line: \(ModelProbe.shown(String(after.suffix(200))))"
        }
        let posted: Int
        do {
            posted = try store.writer.read { db in
                try Message.filter(Column("companyId") == company.id && Column("senderId") == agent.id).fetchCount(db)
            }
        } catch {
            return "the scratch store could not be read: \(error)"
        }
        guard posted > 0 else { return "no post_message from the agent in the scratch store" }
        return nil
    }

    /// Removes the scratch home and workspace (by descriptor, never following a link). What could not be removed is logged
    /// and returned.
    @discardableResult
    public func remove(log: @Sendable (String) -> Void) -> [String] {
        do { try store.close() } catch { log("model probe: the scratch store did not close: \(error)") }
        return Self.remove(removals, log: log)
    }

    static func remove(_ removals: [(url: URL, root: URL)], log: @Sendable (String) -> Void) -> [String] {
        var left: [String] = []
        for (url, root) in removals.reversed() {
            do { _ = try EngineFiles.removeNoFollow(url, under: root) } catch {
                left.append(url.path)
                log("model probe: could not remove \(url.path): \(error)")
            }
        }
        return left
    }
}

/// Step 4 of the capability probe: the scratch home, the gateway launch of its turn, the run, the judge and the cleanup.
public struct ProbeSmoke: Sendable {
    /// What a smoke run needs from the engine: where the gateway serves, a claude proxy for the turn's web domains (the egress
    /// pool, Ruling 64(2)), the engine's paths and sandbox environment, the `brahma` executable, and the fixture (nil: the
    /// built-in `notes.txt`).
    public struct Inputs: Sendable {
        public var gateway: ModelGateway
        public var runner: any TurnRunning
        /// `http://127.0.0.1:<port>/t/`.
        public var baseURL: String
        /// The claude proxy URL for the turn's web domains (`EgressProxyPool.proxy(for:)`, started by the engine).
        public var claudeProxy: @Sendable ([String]) throws -> String
        public var enginePaths: BrahmaPaths
        public var environment: SandboxEnvironment
        public var hookExecutable: String
        public var fixture: URL?
        public var clock: any AwakeClock
        public var timeout: Duration

        public init(gateway: ModelGateway, runner: any TurnRunning, baseURL: String, claudeProxy: @escaping @Sendable ([String]) throws -> String,
                    enginePaths: BrahmaPaths, environment: SandboxEnvironment, hookExecutable: String, fixture: URL? = nil,
                    clock: any AwakeClock, timeout: Duration = ModelProbe.thresholds.smokeTimeout) {
            self.gateway = gateway; self.runner = runner; self.baseURL = baseURL; self.claudeProxy = claudeProxy
            self.enginePaths = enginePaths; self.environment = environment; self.hookExecutable = hookExecutable; self.fixture = fixture
            self.clock = clock; self.timeout = timeout
        }
    }

    /// The grant the smoke turn runs under: every class aliased to the probed model (the turn's `--model brahma-standard` and
    /// a sub-agent's class both reach it), the engine as agent, charged with no turn under `companyId`'s caps.
    public static func grant(provider: Provider, model: String, companyId: String) -> TurnGrant {
        let target = TurnGrant.RoutedTarget(provider: provider.id, model: model)
        let aliases = Dictionary(uniqueKeysWithValues: ModelClass.allCases.map { (GatewayLaunch.alias($0), target) })
        return TurnGrant(turnId: "probe-smoke-\(provider.id)-\(UUID().uuidString.lowercased().prefix(8))", companyId: companyId,
                         agentId: ModelProbe.agentId, provider: provider.id, aliases: aliases, probe: true)
    }

    /// Runs the smoke of `model` on `provider` for `companyId`: the scratch home is made, the probe token minted, the turn run
    /// under the awake `timeout`, judged, and everything removed, the token ended. Never throws: a failure is the step's detail.
    public static func run(provider: Provider, model: String, companyId: String, inputs: Inputs,
                           log: @escaping @Sendable (String) -> Void) async -> ProbeStepResult {
        func failed(_ detail: String) -> ProbeStepResult { ProbeStepResult(step: ProbeStepName.smoke, passed: false, score: "", detail: detail) }
        let scratch: ProbeScratch
        do {
            scratch = try ProbeScratch.make(under: inputs.enginePaths.runDir, fixture: inputs.fixture, enginePaths: inputs.enginePaths,
                                            environment: inputs.environment, hookExecutable: inputs.hookExecutable)
        } catch {
            return failed("the scratch home could not be made: \(error)")
        }
        defer { scratch.remove(log: log) }
        let token = inputs.gateway.registry.mint(grant(provider: provider, model: model, companyId: companyId))
        defer { inputs.gateway.registry.endTurn(token) }
        let configDir: URL
        do {
            configDir = try GatewayConfigDir.prepare(paths: inputs.enginePaths, agentId: scratch.agent.id, agentName: scratch.agent.name,
                                                     alert: { log("model probe: scratch config dir: \($0)") }).url
        } catch {
            return failed("the scratch gateway config dir could not be prepared: \(error)")
        }
        defer {
            do { _ = try EngineFiles.removeNoFollow(configDir, under: configDir.deletingLastPathComponent()) } catch {
                log("model probe: could not remove the scratch config dir \(configDir.path): \(error)")
            }
        }
        let request: TurnRequest
        do {
            var launch = GatewayLaunch(baseURL: inputs.baseURL, token: token, aliases: GatewayLaunch.aliases(for: ModelClass.allCases),
                                       claudeProxy: "", configDir: configDir.path)
            var r = try scratch.request(gateway: launch, wallClock: inputs.timeout)
            launch.claudeProxy = try inputs.claudeProxy(ClaudeGatewayCompile.claudeProxyDomains(r))
            r.gateway = launch
            request = r
        } catch {
            return failed("the smoke turn could not be built: \(error)")
        }
        let deadline = inputs.clock.now + inputs.timeout
        let runner = inputs.runner, clock = inputs.clock
        let outcome: Result<TurnResult?, any Error>? = await withTaskGroup(of: Result<TurnResult?, any Error>?.self) { group in
            group.addTask {
                var result: TurnResult?
                do {
                    for try await event in runner.run(request) {
                        if case .result(let r) = event { result = r }
                    }
                    return .success(result)
                } catch {
                    return .failure(error)
                }
            }
            group.addTask {
                do { try await clock.sleep(until: deadline) } catch { return .success(nil) }
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        guard let outcome else { return failed("the smoke turn did not finish within \(inputs.timeout)") }
        if case .failure(let error) = outcome { return failed("the smoke turn failed: \(ModelProbe.shown("\(error)", max: 300))") }
        if let why = scratch.judge() { return failed(why) }
        var detail = "appended the line and posted"
        if case .success(let r?) = outcome, let cost = r.costUSD { detail += " (reported cost $\(String(format: "%.4f", cost)))" }
        return ProbeStepResult(step: ProbeStepName.smoke, passed: true, score: "", detail: detail)
    }
}
