import Foundation
import GRDB

// Plan X1 Task 13, step 4 (`agentic smoke`): a probed model that streams, holds its context and calls tools (steps 1–3,
// `ModelProbe`) must also finish one real, sandboxed `claude` work turn through the gateway before it serves agents. The turn
// runs in a throwaway data home (`ProbeScratch`): its own `Store` file, one company, one agent, one work item whose worktree
// (`.brahma/wt/<KEY>`, the turn's cwd and the one place it writes) holds `notes.txt`, an MCP config that names the scratch
// database (so the turn's `brahma mcp` posts into the scratch store, never the engine's), a shell prefix that starts that MCP
// server (Claude Code starts stdio servers through the prefix), and the engine's own run area for the sandbox scope (so the real
// data home, every other company's workspace and the owner's backup folders stay denied, as for every sandboxed turn). Nothing of
// the engine's store is read or written by the turn. The step passes when the engine reads `<worktree>/notes.txt` afterwards
// (by descriptor, never following a link, bounded) and finds exactly the one expected line appended, and the scratch database
// holds a `post_message` from the scratch agent. The scratch home is removed afterwards (best effort; what could not be removed
// is reported, and `SandboxCanary.sweepStale` removes stale `.brahma-probe-*` / `probe-*` leftovers).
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
    /// The scratch workspace root in the engine's workspaces root: a dot name no company slug can produce (`Store.slug` strips
    /// leading dots), as the canary's `.brahma-canary-*` (Ruling 70, Important 3).
    public static let workspaceRootPrefix = ".brahma-probe-"
    /// The scratch home's name in the engine's run dir.
    public static let runDirPrefix = "probe-"
    /// The smoke turn's work mode (Ruling 71): a real decision for an item of tier S — the canary's "standard" shape — so the
    /// turn compiles the PreToolUse mode/taint hook and the effort cap like every work turn, and its settings shape is one the
    /// sandbox canary can verify.
    public static var mode: ModeDecision {
        var inputs = ModeInputs()
        inputs.hasItem = true
        inputs.tier = .s
        return ModePolicy.select(inputs)
    }
    /// What the smoke turn is asked to do. Plan S S13: engine text (`Trusted` takes no runtime `String`, so `expectedLine` is spelled out).
    public static let prompt: Trusted = """
        This is a capability check. Do exactly two things, then stop:
        1. Append the line `PROBE: the smoke turn appended this line` to the file notes.txt in your working directory, changing nothing else in it.
        2. Post one message to the #general channel with the company's post_message tool saying the note was updated.
        Do not run anything else.
        """
    /// The most bytes of `notes.txt` the judge reads.
    public static let notesReadLimit = 64 * 1024

    /// The scratch's id: `<runDir>/probe-<id>` and `<workspaces>/.brahma-probe-<id>`.
    public var id: String
    /// The scratch home: its store file, run directory and MCP config live here (`<runDir>/probe-<id>/home`).
    public var paths: BrahmaPaths
    public var store: Store
    public var company: Company
    public var agent: Agent
    /// The scratch work item and its worktree (`<workspace>/.brahma/wt/<KEY>`): the turn's cwd, holding `notes.txt`.
    public var item: WorkItem
    public var worktree: URL
    /// The scratch company's workspace (under `<workspaces>/.brahma-probe-<id>/`) and the `notes.txt` in its worktree.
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

    /// Builds the scratch home under `runDir` (the engine's run area): the store, company, agent, turn row, work item, the
    /// worktree with `notes.txt` (copied from `fixture` when given, else `defaultNotes`), and the agent's sandbox places. The
    /// workspace root `<workspaces>/.brahma-probe-<id>` must not exist (checked with `lstat`, so a link there refuses too). On a
    /// throw nothing is left behind. `id` names both places (random; a test pins it).
    public static func make(under runDir: URL, fixture: URL?, enginePaths: BrahmaPaths, environment: SandboxEnvironment,
                            hookExecutable: String, now: Date = Date(),
                            id: String = String(UUID().uuidString.lowercased().prefix(8))) throws -> ProbeScratch {
        let root = runDir.appending(path: runDirPrefix + id, directoryHint: .isDirectory)
        let home = root.appending(path: "home", directoryHint: .isDirectory)
        let workspacesRoot = enginePaths.workspaces.appending(path: workspaceRootPrefix + id, directoryHint: .isDirectory)
        let paths = BrahmaPaths(home: home, workspaces: workspacesRoot)
        var removals: [(url: URL, root: URL)] = []
        var holding = false
        do {
            guard !id.isEmpty, id.utf8.count <= 16, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
                throw DataHomeError(reason: "the scratch id \(id) is not a short alphanumeric name")
            }
            var st = stat()
            for place in [root, workspacesRoot] where lstat(place.path, &st) == 0 {
                throw DataHomeError(reason: "\(place.path) already exists")
            }
            // Held from here until `remove`: a stale-leftover sweep never takes a scratch a live probe holds (its age is wall-clock
            // time, the probe's lifetime awake time: a sleep would make a live scratch look stale).
            guard LiveProbeScratches.hold(id) else { throw DataHomeError(reason: "the scratch id \(id) is in use") }
            holding = true
            try BrahmaPaths.ensurePrivateDirectory(runDir)
            guard mkdir(root.path, 0o700) == 0 else { throw DataHomeError(reason: "cannot make \(root.path) (errno \(errno))") }
            removals.append((root, runDir))
            try BrahmaPaths.ensurePrivateDirectory(home)
            try BrahmaPaths.ensurePrivateDirectory(paths.runDir)
            try FileManager.default.createDirectory(at: enginePaths.workspaces, withIntermediateDirectories: true)
            guard mkdir(workspacesRoot.path, 0o700) == 0 else { throw DataHomeError(reason: "cannot make \(workspacesRoot.path) (errno \(errno))") }
            removals.append((workspacesRoot, enginePaths.workspaces))
            // A brand-new database the engine's probe step makes (never an agent process): nothing pending to refuse.
            let store = try Store(path: paths.database.path, migrations: .apply)
            var company = try store.createCompany(name: "Brahma probe \(id)", goal: "capability probe", workspacesRoot: workspacesRoot)
            let workspace = URL(fileURLWithPath: company.workspacePath, isDirectory: true)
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
            guard let running = try store.agent(id: agent.id) else { throw DataHomeError(reason: "the scratch agent vanished") }
            // The fixture item and its worktree: the itemful work shape, whose cwd (the worktree) is writable (SandboxScope.forTurn).
            let item = try store.createWorkItem(companyId: company.id, by: .owner,
                                                draft: WorkItemDraft(type: .task, title: "Probe smoke", status: .ready, touchPaths: [notesName]), now: now)
            let worktree = try GitWorkspace(root: workspace).addWorktree(key: item.key)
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
            guard try EngineFiles.create(Data(notesText.utf8), workspace: worktree, dir: "", name: notesName, mode: 0o644) else {
                throw DataHomeError(reason: "the scratch worktree already holds \(notesName)")
            }
            let layout = SandboxLayout(paths: enginePaths, company: company, agentHandle: running.name)
            try Sentinel.write(paths: enginePaths)
            try layout.ensure()
            return ProbeScratch(id: id, paths: paths, store: store, company: company, agent: running, item: item, worktree: worktree, workspace: workspace,
                                notes: worktree.appending(path: notesName), turnId: turnId, notesBefore: notesText,
                                enginePaths: enginePaths, environment: environment, hookExecutable: hookExecutable, removals: removals)
        } catch {
            _ = remove(removals, log: { _ in })
            if holding { LiveProbeScratches.release(id) }
            throw error
        }
    }

    /// The scratch turn: a Sandboxed work turn of the scratch agent on its item, as `Orchestrator.performTurn` builds one — the
    /// sandbox scope on the ENGINE's paths (the real data home stays denied, and the scratch home lies in it) with
    /// `otherWorkspaces` (every engine-store company's workspace) and `backupTargets` (the owner's backup folders) protected
    /// as for a real turn; the agent's shell prefix with the scratch store's MCP server; the settings file, taint database and
    /// turn records in the scratch home; the MCP config naming the scratch database; `gateway` the given launch (its aliases
    /// name the probed model); `wallClock` the smoke timeout.
    public mutating func request(gateway: GatewayLaunch, otherWorkspaces: [URL], backupTargets: [URL],
                                 wallClock: Duration = ModelProbe.thresholds.smokeTimeout) throws -> TurnRequest {
        try environment.requireHome()
        let layout = SandboxLayout(paths: enginePaths, company: company, agentHandle: agent.name)
        // The engine's git as every turn's server gets it (`--git`, Ruling S5-4); none resolved: no `--git`, and its git refuses.
        var engineGit: String?
        if case .success(let tools) = ToolPaths.engine() { engineGit = tools.git }
        let server = ShellPrefix.MCPServer(executable: hookExecutable, database: paths.database.path, companyId: company.id, agentId: agent.id,
                                           ownerHome: environment.userHome.path, git: engineGit)
        let prefix = try ShellPrefix.write(layout: layout, paths: enginePaths, shell: environment.shell, keepNames: [], mcpServer: server)
        let scope = try SandboxScope.forTurn(layout: layout, paths: enginePaths, otherWorkspaces: otherWorkspaces, backupTargets: backupTargets,
                                             kind: .work, item: item, company: company, grants: GrantInputs(),
                                             darwinUserTemp: environment.darwinUserTemp, userHome: environment.userHome,
                                             otherHome: environment.otherHome,
                                             claudeTmpRoot: environment.claudeTmpRoot)
        try scope.validate()
        if let tmp = scope.claudeTmp {
            try ClaudeTmp.ensure(tmp)
            removals.append((tmp, tmp.deletingLastPathComponent()))
        }
        let token = try store.issueTurnCredential(turnId: turnId)
        let mcpConfig = try MCPConfig.write(paths: paths, executable: hookExecutable, agent: agent, turnToken: token, git: engineGit, environment: [:])
        var request = TurnRequest(agent: agent, company: company, prompt: PromptBuilder.literal(Self.prompt), appendSystemPrompt: nil, mcpConfigPath: mcpConfig,
                                  workingDirectory: scope.cwd.path, profile: .sandboxed,
                                  environment: ["BRAHMA_AGENT_ID": agent.id, "BRAHMA_HOME": enginePaths.home.path,
                                                "BRAHMA_WORKSPACES": enginePaths.workspaces.path])
        request.kind = .work
        request.mode = Self.mode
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

    /// Why the smoke did not pass, or nil when it did: `<worktree>/notes.txt` reads as exactly the original with `expectedLine`
    /// appended, and the scratch store holds a channel message from the scratch agent.
    public func judge() -> String? {
        guard let data = EngineFiles.readNoFollow(notes, under: worktree, limit: Self.notesReadLimit) else {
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

    /// Removes the scratch home, workspace root and claude temp dir (by descriptor, never following a link). What could not be
    /// removed is logged and returned.
    @discardableResult
    public func remove(log: @Sendable (String) -> Void) -> [String] {
        do { try store.close() } catch { log("model probe: the scratch store did not close: \(error)") }
        defer { LiveProbeScratches.release(id) }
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

/// Step 4 of the capability probe: the scratch home, the gateway launch of its turn, the canary gate, the run, the judge and
/// the cleanup. The engine prepares the smoke (and checks its shape against the canary) BEFORE steps 1–3, so a probe held by
/// the canary never pays for steps 1–3 it would have to repeat (Ruling 71); it runs the prepared turn only after they passed.
public struct ProbeSmoke: Sendable {
    /// The sandbox gate's answer for the smoke turn's settings shape (`Orchestrator.requireSandboxVerified`'s check).
    public enum Verification: Equatable, Sendable {
        /// The shape passed the canary for this CLI build, probe file and macOS.
        case verified
        /// Not yet: the canary was asked for it; the probe is requeued, nothing recorded.
        case pending
        /// The check itself could not be made (a key or database read): a local failure, the request fails with the reason.
        case unreadable(String)
    }

    /// What a smoke run needs from the engine: where the gateway serves, a claude proxy for the turn's web domains (the egress
    /// pool, Ruling 64(2)), the engine's paths and sandbox environment, the `brahma` executable, the places every sandboxed turn
    /// protects, the sandbox-canary check, and the fixture (nil: the built-in `notes.txt`).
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
        /// Every engine-store company's workspace and the owner's backup folders (`BackupTargets.requiredProtectedFolders`):
        /// protected in the smoke turn's scope as in every sandboxed turn (Ruling 70, Important 2).
        public var otherWorkspaces: [URL]
        public var backupTargets: [URL]
        /// The sandbox gate for the smoke turn's settings (Ruling 70, Important 1). Required, no default (Ruling 71 N2: a
        /// security gate never defaults open).
        public var verified: @Sendable (ClaudeSettings) async -> Verification
        public var fixture: URL?
        public var clock: any AwakeClock
        public var timeout: Duration

        public init(gateway: ModelGateway, runner: any TurnRunning, baseURL: String, claudeProxy: @escaping @Sendable ([String]) throws -> String,
                    enginePaths: BrahmaPaths, environment: SandboxEnvironment, hookExecutable: String, otherWorkspaces: [URL],
                    backupTargets: [URL], verified: @escaping @Sendable (ClaudeSettings) async -> Verification, fixture: URL? = nil,
                    clock: any AwakeClock, timeout: Duration = ModelProbe.thresholds.smokeTimeout) {
            self.gateway = gateway; self.runner = runner; self.baseURL = baseURL; self.claudeProxy = claudeProxy
            self.enginePaths = enginePaths; self.environment = environment; self.hookExecutable = hookExecutable
            self.otherWorkspaces = otherWorkspaces; self.backupTargets = backupTargets; self.verified = verified; self.fixture = fixture
            self.clock = clock; self.timeout = timeout
        }
    }

    /// How a smoke run ended: a verdict on the model (the step, passed or not), or a failure of the engine's own (scratch, config
    /// dir, launch, runner, timeout, a gateway refusal inside the turn) that says nothing about the model (Ruling 70, Important
    /// 4: no record). The shape's canary is checked by `prepare` and again by the engine right before `run`.
    public enum Outcome: Equatable, Sendable {
        case step(ProbeStepResult)
        case local(String)
    }

    /// A smoke turn built and gated, not yet run: its scratch home, config dir and probe token live until `cleanUp()`.
    public struct Prepared: Sendable {
        public let request: TurnRequest
        public let scratch: ProbeScratch
        let token: GatewayToken
        let configDir: URL
        let inputs: Inputs
        let log: @Sendable (String) -> Void

        /// The settings the turn compiles to (what the canary gate checked).
        public var settings: ClaudeSettings { TurnProfileCompiler.profile(for: request).settings }

        /// Runs the turn under the awake `timeout` and judges it. Never throws; does not clean up.
        public func run() async -> Outcome {
            let deadline = inputs.clock.now + inputs.timeout
            let runner = inputs.runner, clock = inputs.clock, request = self.request
            // The settings file the launch names, as the runtime compiles it for the gateway (`Orchestrator.performTurn` does the same).
            do {
                var compiled = TurnProfileCompiler.profile(for: request)
                if let launch = request.gateway { ClaudeGatewayCompile.settings(&compiled.settings, launch) }
                try SettingsFile.write(try TurnProfileCompiler.settingsJSON(compiled), to: SettingsFile.path(paths: scratch.paths, agentId: scratch.agent.id))
            } catch {
                return .local("the smoke turn's settings could not be written: \(error)")
            }
            // Nil: the deadline passed, or the wait was cancelled — neither is a finished turn (Ruling 70, Minor 1).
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
                    do { try await clock.sleep(until: deadline) } catch { return nil }
                    return nil
                }
                guard let first = await group.next() else { group.cancelAll(); return nil }
                group.cancelAll()
                return first
            }
            guard let outcome else { return .local("the smoke turn did not finish within \(inputs.timeout)") }
            if case .failure(let error) = outcome { return .local("the smoke turn failed: \(ModelProbe.shown("\(error)", max: 300))") }
            // The turn ended on an API error (the gateway's or the provider's refusal: a cap, a key, busy, unavailable): the
            // engine's failure, not the model's (Ruling 71).
            if case .success(let r?) = outcome, r.isError, let status = r.apiErrorStatus {
                return .local("the smoke turn ended on an API error \(status): \(ModelProbe.shown(r.text ?? "", max: 300))")
            }
            if let why = scratch.judge() { return .step(ProbeStepResult(step: ProbeStepName.smoke, passed: false, score: "", detail: why)) }
            var detail = "appended the line and posted"
            if case .success(let r?) = outcome, let cost = r.costUSD { detail += " (reported cost $\(String(format: "%.4f", cost)))" }
            return .step(ProbeStepResult(step: ProbeStepName.smoke, passed: true, score: "", detail: detail))
        }

        /// Removes the scratch home and the config dir, and ends the probe token.
        public func cleanUp() {
            ProbeSmoke.cleanUp(scratch, configDir: configDir, log: log)
            inputs.gateway.registry.endTurn(token)
        }
    }

    /// What `prepare` came to: a gated smoke ready to run, a shape not yet verified, or a local failure (everything it made is
    /// already removed in the last two).
    public enum Preparation: Sendable {
        case ready(Prepared)
        case notVerified
        case local(String)
    }

    /// The grant the smoke turn runs under: every class aliased to the probed model (the turn's `--model brahma-standard` and
    /// a sub-agent's class both reach it), the engine as agent, charged with no turn under `companyId`'s caps.
    public static func grant(provider: Provider, model: String, companyId: String) -> TurnGrant {
        let target = TurnGrant.RoutedTarget(provider: provider.id, model: model)
        let aliases = Dictionary(uniqueKeysWithValues: ModelClass.allCases.map { (GatewayLaunch.alias($0), target) })
        return TurnGrant(turnId: "probe-smoke-\(provider.id)-\(UUID().uuidString.lowercased().prefix(8))", companyId: companyId,
                         agentId: ModelProbe.agentId, provider: provider.id, aliases: aliases, probe: true)
    }

    /// Builds the smoke of `model` on `provider` for `companyId` and checks its shape against the canary: the scratch home is
    /// made, the probe token minted, the config dir prepared, the turn built with its gateway launch, and its compiled settings
    /// gated (`inputs.verified`). Nothing is sent to the provider. Never throws.
    public static func prepare(provider: Provider, model: String, companyId: String, inputs: Inputs,
                               log: @escaping @Sendable (String) -> Void) async -> Preparation {
        var scratch: ProbeScratch
        do {
            scratch = try ProbeScratch.make(under: inputs.enginePaths.runDir, fixture: inputs.fixture, enginePaths: inputs.enginePaths,
                                            environment: inputs.environment, hookExecutable: inputs.hookExecutable)
        } catch {
            return .local("the scratch home could not be made: \(error)")
        }
        let configDir: URL
        do {
            configDir = try GatewayConfigDir.prepare(paths: inputs.enginePaths, agentId: scratch.agent.id, agentName: scratch.agent.name,
                                                     alert: { log("model probe: scratch config dir: \($0)") }).url
        } catch {
            scratch.remove(log: log)
            return .local("the scratch gateway config dir could not be prepared: \(error)")
        }
        let token = inputs.gateway.registry.mint(grant(provider: provider, model: model, companyId: companyId))
        let request: TurnRequest
        do {
            var launch = GatewayLaunch(baseURL: inputs.baseURL, token: token, aliases: GatewayLaunch.aliases(for: ModelClass.allCases),
                                       claudeProxy: "", configDir: configDir.path)
            var r = try scratch.request(gateway: launch, otherWorkspaces: inputs.otherWorkspaces, backupTargets: inputs.backupTargets,
                                        wallClock: inputs.timeout)
            launch.claudeProxy = try inputs.claudeProxy(ClaudeGatewayCompile.claudeProxyDomains(r))
            r.gateway = launch
            request = r
        } catch {
            cleanUp(scratch, configDir: configDir, log: log)
            inputs.gateway.registry.endTurn(token)
            return .local("the smoke turn could not be built: \(error)")
        }
        let prepared = Prepared(request: request, scratch: scratch, token: token, configDir: configDir, inputs: inputs, log: log)
        // The sandbox gate (Task 3): the shape this turn would run with must have passed the canary, as for every sandboxed turn.
        switch await inputs.verified(prepared.settings) {
        case .verified:
            return .ready(prepared)
        case .pending:
            prepared.cleanUp()
            return .notVerified
        case .unreadable(let why):
            prepared.cleanUp()
            return .local("the smoke turn's sandbox check could not be made: \(why)")
        }
    }

    static func cleanUp(_ scratch: ProbeScratch, configDir: URL, log: @escaping @Sendable (String) -> Void) {
        scratch.remove(log: log)
        do { _ = try EngineFiles.removeNoFollow(configDir, under: configDir.deletingLastPathComponent()) } catch {
            log("model probe: could not remove the scratch config dir \(configDir.path): \(error)")
        }
    }
}

/// The scratch ids live probes of this process hold (Plan X1 Task 14, the T13 fix-in): `SandboxCanary.sweepStale` never removes
/// `probe-<id>` or `.brahma-probe-<id>` while its probe holds it, whatever its wall-clock age.
enum LiveProbeScratches {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var held = Set<String>()

    /// Holds `id`; false when it is already held.
    static func hold(_ id: String) -> Bool { lock.withLock { held.insert(id).inserted } }
    static func release(_ id: String) { lock.withLock { _ = held.remove(id) } }

    /// Whether the scratch entry `name` (a `probe-<id>` or `.brahma-probe-<id>` name) belongs to a held id.
    static func holds(entry name: String) -> Bool {
        let id: String
        if let rest = PathBytes.dropping(name, prefix: ProbeScratch.workspaceRootPrefix) { id = rest }
        else if let rest = PathBytes.dropping(name, prefix: ProbeScratch.runDirPrefix) { id = rest }
        else { return false }
        return lock.withLock { held.contains(id) }
    }
}
