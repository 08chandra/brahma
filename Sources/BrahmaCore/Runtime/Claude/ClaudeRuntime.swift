import Foundation

// Plan X1 Task 3: the Claude Code adapter behind the runtime seam (spec §8.1.1). It wraps today's compiler (`TurnProfileCompiler`
// with `ClaudeSettingsCompiler`) and parser (`StreamParser`) unchanged, so every launch it compiles is byte-identical to the one
// the runner built before the seam (`ClaudeParityGoldenTests` compiles through it against Task 1's goldens).
//
// Nothing here fails open (`GatewayFailOpenLintTests`: zero sites, no baseline): no `try?`, no `?? true` / `?? false`, no empty
// `catch`.

/// The Claude Code CLI (`claude -p --output-format stream-json`) as an `AgentRuntime`.
public struct ClaudeRuntime: AgentRuntime {
    /// The CLI's command name, resolved by the runner to the engine's absolute `ToolPaths.claude` (B9), never `/usr/bin/env`.
    public static let defaultExecutable = "claude"

    public var id: RuntimeId { RuntimeCatalog.claude }
    /// The CLI the launch starts: a bare command name (the runner resolves it to its absolute path in the safe `PATH`
    /// directories, `ToolPaths`, B9; never `/usr/bin/env`) or an absolute path.
    public var executable: String
    /// What `ChildEnvironment` filters into the launch's environment: the launcher's own environment (tests inject one).
    public var baseEnvironment: [String: String]
    /// The owner's home (the account database's, `SandboxEnvironment.owner`), under which a Workspace or Full gateway turn's
    /// shell prefix must lie (`GatewayShellPrefix.area(userHome:)`, Ruling X1-42); tests inject one. Nil: no such turn compiles.
    public var userHome: URL?

    public init(executable: String = ClaudeRuntime.defaultExecutable,
                baseEnvironment: [String: String] = ProcessInfo.processInfo.environment,
                userHome: URL? = SandboxEnvironment.owner.userHome) {
        self.executable = executable
        self.baseEnvironment = baseEnvironment
        self.userHome = userHome
    }

    /// No live call here: the probe gates are run by the doctor and `brahma mode gates` and recorded as `probeGate` rows, which
    /// the engine reads. This reports the CLI as described and the subscription route (the gateway route lands with the
    /// gateway), with no gate passed: a caller that trusts this alone gets nothing it did not verify (fail closed).
    public func probe(_ env: ProbeEnvironment) async -> RuntimeProbe {
        RuntimeProbe(runtime: id, cliVersion: env.cliVersion, passedGates: [], authRoutes: [.subscription], notes: [])
    }

    /// Today's probe gates for the shape (`ProbeGates.catalog`, the `probeGate` rows): the sandboxed Task fan-out, the Ultra
    /// workflow and the sandboxed plan turn each need theirs; any other shape needs none. The auth route does not change them.
    public func gates(for shape: TurnShape) -> [ProbeGateId] {
        guard let probeShape = Self.probeShape(shape) else { return [] }
        return ProbeGates.catalog(probeShape).map { ProbeGateId(rawValue: $0) }
    }

    /// The 5-lite probe shape a turn shape is gated by (`ProbeShape`), from its fan-out launch (`CanaryShape.launch`) and kind.
    static func probeShape(_ shape: TurnShape) -> ProbeShape? {
        guard shape.profile == .sandboxed else { return nil }
        switch shape.launch {
        case "task": return .sandboxedTask
        case "ultra", "ultra-small": return .ultra
        default: return shape.kind == .plan ? .sandboxedPlan : nil
        }
    }

    /// The launch of `r` as the runner built it before the seam: the compiled profile, validated (a refusal is the compiler's
    /// own text), its argv, the settings file it names (with the compiled settings' bytes; inline settings ride in the argv), the
    /// filtered child environment, the profile's working directory and wall clock, and the prompt for stdin. The probe result
    /// does not change a subscription launch today: the gates a turn needs are applied by the engine before it builds the
    /// request (`TurnRequest.taskWebTools`, the mode decision).
    ///
    /// A gateway turn (`r.gateway`, Plan X1 Task 12) differs only through `ClaudeGatewayCompile`: the routed aliases join the
    /// settings' `availableModels`, the child environment takes its `gateway:` variables (and the claude-proxy marker for the
    /// shell prefix), and `apply` checks the result and rewrites `--model`/`--fallback-model` for a routed class.
    ///
    /// A turn of the sandbox check (`r.answers`) is the same launch but for the few variables of `CanaryAnswers.apply`.
    public func compile(_ r: TurnRequest, _ caps: RuntimeProbe) throws(RuntimeCompileError) -> LaunchSpec {
        var profile = try Self.validatedProfile(r)
        var gatewayEnvironment: [String: String] = [:]
        if let g = r.gateway {
            let reachable = Self.reachablePlaces(r)
            gatewayEnvironment = try ClaudeGatewayCompile.environment(g, owner: baseEnvironment, reachable: reachable)
            profile.environment.merge(ClaudeGatewayCompile.extra(g, base: baseEnvironment)) { $1 }
            // Ruling 64(1), X1-40/41/42: on Workspace and Full, agent Bash runs through the engine's gateway prefix, written fresh
            // for the turn in exactly the engine's area under the owner's home (the sandboxed turn has its own); one missing,
            // misnamed, elsewhere, or in a place the turn reaches refuses the turn.
            var prefixArea: String?
            if r.profile != .sandboxed {
                guard let prefix = r.shellPrefix, ClaudeGatewayCompile.isGatewayShellPrefix(prefix) else {
                    throw .invalid("a gateway turn on the \(r.profile.rawValue) profile needs the engine's gateway shell prefix")
                }
                let area: URL
                do {
                    area = try GatewayShellPrefix.area(userHome: userHome)
                } catch {
                    throw .invalid("a gateway turn on the \(r.profile.rawValue) profile has no place for its shell prefix: \(error.reason)")
                }
                guard URL(fileURLWithPath: prefix).deletingLastPathComponent().path == area.path else {
                    throw .invalid("the gateway shell prefix must lie in \(area.path)")
                }
                try ClaudeGatewayCompile.checkOutsideReachable(prefix, what: "shell prefix", reachable: reachable)
                profile.environment["CLAUDE_CODE_SHELL_PREFIX"] = prefix
                prefixArea = area.path
            }
            ClaudeGatewayCompile.settings(&profile.settings, g, prefixArea: prefixArea)
        }
        var files: [LaunchFile] = []
        if let path = profile.settingsFilePath {
            files.append(LaunchFile(path: path, contents: Data(try Self.settingsText(profile).utf8)))
        }
        let sandbox: LaunchSandbox
        if profile.permission == .sandboxed {
            // `validate` refuses a sandboxed profile without its settings file; this keeps the refusal if it ever did not.
            guard let path = profile.settingsFilePath else {
                throw .invalid(TurnProfileError.sandboxIncomplete("no settings file").description)
            }
            sandbox = .claudeSettings(path: path)
        } else {
            sandbox = .unsandboxed(profile.permission)
        }
        var environment = Self.childEnvironment(r, profile, base: baseEnvironment, secrets: r.secrets, gateway: gatewayEnvironment)
        if let answers = r.answers { try answers.apply(to: &environment, through: r.gateway) }
        var spec = LaunchSpec(executable: executable, arguments: TurnProfileCompiler.arguments(profile), environment: environment,
                              files: files, sandbox: sandbox, workingDirectory: profile.workingDirectory, stdin: r.prompt.text,
                              wallClock: profile.wallClock)
        if let g = r.gateway { try ClaudeGatewayCompile.apply(&spec, g, decisionModel: profile.model) }
        if let answers = r.answers { try ClaudeGatewayCompile.refuseLeak(of: answers.token, in: spec, turn: "check") }
        return spec
    }

    /// The mode canary's control session (`TurnRunning.control`): the compiled launch with `--input-format stream-json` after
    /// `-p`, no prompt (control messages are written instead, so no model is called) and, as before the seam, no secrets.
    public func compileControl(_ r: TurnRequest, _ caps: RuntimeProbe) throws(RuntimeCompileError) -> LaunchSpec {
        var request = r
        request.secrets = [:]
        var spec = try compile(request, caps)
        spec.arguments.insert(contentsOf: ["--input-format", "stream-json"], at: 1)
        spec.stdin = ""
        return spec
    }

    public func parser() -> any RuntimeStreamParser { ClaudeStreamParser() }

    /// The canary's turn for a shape: today's builder (`SandboxCanary.prepare`) with the asking turn's spec, recorded under the
    /// shape's key (today's canary shape string for a subscription turn, so no recorded pass changes).
    public func canaryShape(for shape: TurnShape) -> CanaryTurnShape {
        CanaryTurnShape(shapeKey: shape.key) { inputs in
            try SandboxCanary.prepare(paths: inputs.paths, environment: inputs.environment, hookExecutable: inputs.hookExecutable,
                                      spec: inputs.spec, gatewayPort: inputs.gatewayPort)
        }
    }

    /// The PostToolUse hook marks a session tainted as the tool call returns.
    public var taintSignal: TaintSignalMode { .syncHook }

    /// The CLI's own `rate_limit_event`s on a subscription login; the gateway's metering on a gateway turn (no rate-limit
    /// events then, X1-0).
    public func usageSignal(for auth: AuthRoute) -> UsageSignalMode {
        switch auth {
        case .subscription: .rateLimitEvents
        case .gateway: .proxyMetered
        }
    }

    /// The places a turn's sandbox or tools can reach (Ruling 63: a gateway config dir must lie outside all of them): the
    /// workspace, the working and extra directories and, on a sandboxed turn, every writable, readable and read-only entry
    /// of its scope, its Claude temp dir and the toolchain temp dir.
    static func reachablePlaces(_ r: TurnRequest) -> [String] {
        var places = [r.company.workspacePath, r.workingDirectory] + r.addDirs + (r.planDirectory.map { [$0] } ?? [])
        if let scope = r.sandbox {
            places += ([scope.workspace, scope.cwd] + scope.writable + scope.readable + scope.readOnlyDirs).map(\.path)
            places += [scope.claudeTmp, scope.toolchainTempWrite].compactMap { $0?.path }
        }
        return places
    }

    /// The environment of the launch's `claude`: `ChildEnvironment`'s allowlist, the compiled per-turn variables (the only
    /// source of `CLAUDE_CODE_*` controls), the turn's test keys (`secrets`; none for a control session), a gateway turn's
    /// admitted `gateway:` variables, and the owner's hold on claude updates (Plan S Task S7c, B17: `DISABLE_AUTOUPDATER=1`,
    /// which the compiler also puts on the profile).
    static func childEnvironment(_ r: TurnRequest, _ profile: TurnProfile, base: [String: String], secrets: [String: String],
                                 gateway: [String: String] = [:]) -> [String: String] {
        ChildEnvironment.make(base: base, extra: profile.environment, engineClaudeVars: profile.environment, purpose: .claude,
                              secrets: secrets, allowBuiltinAgentsSwitch: profile.builtinAgentsDisabled,
                              holdClaudeUpdates: r.holdClaudeUpdates, gateway: gateway)
    }

    /// The compiled profile of `r`, validated: the runner's check before it starts a process.
    static func validatedProfile(_ r: TurnRequest) throws(RuntimeCompileError) -> TurnProfile {
        let profile = TurnProfileCompiler.profile(for: r)
        do {
            try TurnProfileCompiler.validate(profile)
        } catch {
            throw .invalid("\(error)")
        }
        return profile
    }

    /// The compiled settings' bytes (`TurnProfileCompiler.settingsJSON`); an encoding failure refuses the launch.
    static func settingsText(_ profile: TurnProfile) throws(RuntimeCompileError) -> String {
        do {
            return try TurnProfileCompiler.settingsJSON(profile)
        } catch {
            throw .invalid("the turn's settings could not be encoded: \(error)")
        }
    }
}

/// The adapter's line parser: `StreamParser.parseAll(line:now:)`, a line that is not JSON giving no events. Stateless.
public struct ClaudeStreamParser: RuntimeStreamParser {
    public init() {}

    public mutating func parse(line: String, now: Date) -> [TurnEvent] {
        StreamParser.parseAll(line: line, now: now) ?? []
    }
}
