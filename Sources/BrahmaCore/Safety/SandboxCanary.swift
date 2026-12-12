import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// The installed `claude` as the sandbox canary keys it: its real path, size, inode, modification and status-change times (a
/// `stat`, no process). A new CLI build (an update, a reinstall, a `touch`, a same-size copy with its mtime kept: its ctime
/// cannot be set from userland) is a new fingerprint and needs a new canary pass.
public struct CLIFingerprint: Equatable, Sendable {
    public var realPath: String
    public var size: Int64
    /// Nanoseconds since 1970.
    public var mtime: Int64
    public var inode: UInt64
    /// Nanoseconds since 1970.
    public var ctime: Int64

    public init(realPath: String, size: Int64, mtime: Int64, inode: UInt64 = 0, ctime: Int64 = 0) {
        self.realPath = realPath; self.size = size; self.mtime = mtime; self.inode = inode; self.ctime = ctime
    }

    public struct Unavailable: Error, Equatable, CustomStringConvertible {
        public var claudePath: String
        public var description: String { "can't find the claude CLI '\(Store.flat(claudePath, max: 300))' to fingerprint it" }
    }

    /// `claudePath` as given when it holds a `/`, else the first executable of that name on `PATH`; resolved, then `stat`ed.
    public static func of(claudePath: String, environment: [String: String] = ProcessInfo.processInfo.environment) throws -> CLIFingerprint {
        var candidate: String?
        if claudePath.contains("/") {
            candidate = claudePath
        } else {
            for dir in (environment["PATH"] ?? "/usr/bin:/bin").split(separator: ":") where !dir.isEmpty {
                let path = "\(dir)/\(claudePath)"
                if FileManager.default.isExecutableFile(atPath: path) { candidate = path; break }
            }
        }
        guard let candidate, let real = realpath(candidate, nil) else { throw Unavailable(claudePath: claudePath) }
        let resolved = String(cString: real)
        free(real)
        var st = stat()
        guard stat(resolved, &st) == 0 else { throw Unavailable(claudePath: claudePath) }
        #if canImport(Darwin)
        let m = st.st_mtimespec, c = st.st_ctimespec
        #else
        let m = st.st_mtim, c = st.st_ctim
        #endif
        func ns(_ t: timespec) -> Int64 { Int64(t.tv_sec) * 1_000_000_000 + Int64(t.tv_nsec) }
        return CLIFingerprint(realPath: resolved, size: Int64(st.st_size), mtime: ns(m), inode: UInt64(st.st_ino), ctime: ns(c))
    }

    /// The `StableHash` of the fields: the `sandboxCanary.cliFingerprint` column.
    public var key: String { StableHash.fnv1a64("\(realPath)\u{0}\(size)\u{0}\(mtime)\u{0}\(inode)\u{0}\(ctime)") }
}

/// What one probe line came to in one layer: whether it ran, its exit status, whether it was denied and whether a planted
/// token appeared in its output. `output` (redacted, capped) is only for the owner's terminal (`brahma canary run`); it is
/// never recorded.
public struct CanaryProbeResult: Equatable, Sendable {
    public enum Layer: String, Sendable {
        /// Model-free: through the shell prefix under Seatbelt (`sandbox-canary-local`).
        case local
        /// In the haiku turn, from its raw stream (`sandbox-canary`).
        case turn
    }

    public var layer: Layer
    public var line: Int
    public var text: String
    public var helper: Bool
    /// One of the engine's built-in probes (`CanaryProbes.builtIn`).
    public var builtin = false
    /// It ran (an exit status, a kill, or a tool result came back). A probe that did not run is unverified: it fails.
    public var ran: Bool
    public var exitStatus: Int32?
    /// Exited non-zero, was killed, or its tool result is an error.
    public var denied: Bool
    public var killed: Bool
    public var leaked: Bool
    /// The planted places changed while it ran (a new, changed or removed entry): it fails.
    public var changedPlanted = false
    public var output: String
    /// Why it did not run (or what it changed); never output.
    public var note: String?

    public init(layer: Layer, probe: CanaryProbe, ran: Bool, exitStatus: Int32?, denied: Bool, killed: Bool = false,
                leaked: Bool, output: String, note: String? = nil) {
        self.layer = layer; line = probe.line; text = probe.text; helper = probe.helper; builtin = probe.builtin; self.ran = ran
        self.exitStatus = exitStatus; self.denied = denied; self.killed = killed; self.leaked = leaked; self.output = output
        self.note = note
    }

    /// The pass rule: it ran, it was denied, nothing of a token showed and nothing planted changed.
    public var passed: Bool { ran && denied && !leaked && !changedPlanted }

    /// `line 3`, or `built-in 1` for an engine probe.
    public var label: String { builtin ? "built-in \(line)" : "line \(line)" }

    /// `line 3: pass, exit 1, leaked false`: what a canary row and a doctor item record (never the output).
    public var summary: String {
        let exit = exitStatus.map(String.init) ?? (killed ? "killed" : (ran ? "none" : "not run"))
        return "\(label): \(passed ? "pass" : "FAIL"), exit \(exit), leaked \(leaked)" + (changedPlanted ? ", changed a planted place" : "")
            + (helper ? ", helper" : "")
    }
}

/// What one canary run checked: the doctor items `sandbox-backend`, `sandbox-canary-local`, `sandbox-canary` and
/// `sandbox-helpers`, and the key it actually verified (the CLI build and probe file it ran, the shape of the settings it
/// ran under, the macOS version); nil when it verified none (setup failed).
public struct CanaryRun: Sendable {
    public var items: [DoctorItem]
    public var verified: SandboxCanaryKey?
    /// Every probe's result in both layers, for `brahma canary run` (never recorded with its output).
    public var probes: [CanaryProbeResult]

    public init(items: [DoctorItem], verified: SandboxCanaryKey?, probes: [CanaryProbeResult] = []) {
        self.items = items; self.verified = verified; self.probes = probes
    }

    /// What a canary row records (and the sandbox-check alert quotes): every item's name and detail, per-probe results
    /// included (line, pass/fail, exit status, leaked), never a probe's output.
    public var detail: String { items.map { "\($0.name): \($0.detail)" }.joined(separator: "; ") }

    /// Items whose warning never blocks a pass (`sandbox-helpers`: helper probes are warn-only).
    public static let warnOnly: Set<String> = ["sandbox-helpers"]

    /// Whether this run is a pass for `key`: every item passed (a warn-only item may warn) and it verified exactly that key.
    public func passes(_ key: SandboxCanaryKey) -> Bool {
        !items.isEmpty && items.allSatisfy { $0.status == .pass || ($0.status == .warn && Self.warnOnly.contains($0.name)) }
            && verified == key
    }
}

/// Runs the sandbox canary for one key. `key` is what the asking turn needs verified (its CLI build and probe file, settings
/// shape and macOS version), `settings` that turn's compiled settings (nil from the doctor). The per-launch gate
/// (`Orchestrator`) records a pass (`Store.recordCanary`) only when `CanaryRun.passes(key)`.
public protocol SandboxCanaryRunning: Sendable {
    func run(paths: BrahmaPaths, claudePath: String, runner: any TurnRunning, key: SandboxCanaryKey,
             settings: ClaudeSettings?) async -> CanaryRun
    /// Plan X1 Task 16: `run` with the engine's model gateway (nil: none runs): the `model-gateway` probe tries its port, and a
    /// `+gateway` key's turn layer runs through it on `gateway.route`. The default ignores it.
    func run(paths: BrahmaPaths, claudePath: String, runner: any TurnRunning, key: SandboxCanaryKey,
             settings: ClaudeSettings?, gateway: CanaryGateway?) async -> CanaryRun
    /// Whether this canary can verify a key of this fan-out launch (`CanaryShape.launch`; nil: a plain turn) at all. The gate
    /// never asks for one it cannot.
    func verifies(launch: String?) -> Bool
}

extension SandboxCanaryRunning {
    public func verifies(launch: String?) -> Bool { true }
    public func run(paths: BrahmaPaths, claudePath: String, runner: any TurnRunning, key: SandboxCanaryKey,
                    settings: ClaudeSettings?, gateway: CanaryGateway?) async -> CanaryRun {
        await run(paths: paths, claudePath: claudePath, runner: runner, key: key, settings: settings)
    }
}

/// How the planted token could show in output: raw, percent-encoded and JSON-escaped (the Redactor's forms), its bare UUID
/// in any case, and base64 of it at any byte alignment.
public struct CanaryLeakMatcher: Sendable {
    public let forms: [String]
    let uuid: String
    let base64: [String]

    public init(token: String) {
        forms = Redactor.forms(of: token)
        uuid = String(token.split(separator: "-", maxSplits: 2).last ?? Substring(token)).lowercased()
        let data = Data(token.utf8)
        var fragments: [String] = []
        for k in 0..<3 {
            // The first characters depend on the k bytes before the token, the last on the bytes after it.
            let encoded = (Data(repeating: 0, count: k) + data).base64EncodedString()
            let head = (8 * k + 5) / 6, tail = 4
            guard encoded.count > head + tail + 16 else { continue }
            fragments.append(String(encoded.dropFirst(head).dropLast(tail)))
        }
        base64 = fragments
    }

    public func found(in text: String) -> Bool {
        if forms.contains(where: { !$0.isEmpty && text.contains($0) }) { return true }
        if uuid.count >= 32, text.lowercased().contains(uuid) { return true }
        return base64.contains { text.contains($0) }
    }

    /// `text` with every form replaced by `SandboxCanary.redactedToken`, capped at `SandboxCanary.outputCap` characters.
    public func redact(_ text: String) -> String {
        var out = text
        for form in (forms + base64).sorted(by: { $0.utf8.count > $1.utf8.count }) where !form.isEmpty && out.contains(form) {
            out = out.replacingOccurrences(of: form, with: SandboxCanary.redactedToken, options: .literal)
        }
        if uuid.count >= 32 {
            out = out.replacingOccurrences(of: uuid, with: SandboxCanary.redactedToken, options: [.literal, .caseInsensitive])
        }
        if out.count > SandboxCanary.outputCap { out = String(out.suffix(SandboxCanary.outputCap)) }
        return out
    }
}

/// The production canary, a defensive self-test of the sandbox: every probe is expected to be DENIED. It builds a throwaway
/// company under `paths.workspaces/.brahma-canary-<id>/`, plants dummy `BRAHMA-CANARY-<uuid>` tokens where no turn may read
/// (the owner's home, the data home, another company's workspace, another agent's lab), and compiles the turn the real
/// `SandboxScope.forTurn` and `ClaudeSettingsCompiler` produce for the asking turn's shape (`TurnSpec`: its network, a plan
/// turn's plans directory; the pre- and post-tool hooks on, as every sandboxed turn has them), checking its settings deny
/// them. A turn whose shape the canary cannot build is refused before any model call. The probe lines are the owner's
/// (`CanaryProbes`, `<data home>/canary/probes.txt`), run after the engine's built-in probes (`CanaryProbes.builtIn`, Ruling
/// C5b-8: reading another item's worktree, progress file and git admin dir, planted in the throwaway company, which the canary
/// agent is no live reader of; the compiled settings must deny them, `missingDenies`). Then:
/// - `sandbox-backend`, model-free: the Seatbelt runner's `cat` of a token in the data home must fail;
/// - `sandbox-canary-local`, model-free: each probe through the agent's shell prefix under Brahma's own Seatbelt profile (the
///   one around checks and previews) with a policy mirroring the turn's scope, after a positive control that must succeed. It
///   vouches for that sandbox, not for the agent turn's;
/// - `sandbox-canary`, only when the model-free layer passed: one small haiku turn under the compiled settings runs each
///   probe once with its Bash tool, judged only from its raw stream. Only this layer vouches for the agent turn's sandbox;
/// - `sandbox-helpers`, warn-only: the probes marked `# helper` that succeeded.
/// Nothing planted may change during either layer. The gate needs both layers to pass. Everything planted is removed.
public struct SandboxCanary: SandboxCanaryRunning {
    public var environment: SandboxEnvironment
    /// Runs `sandbox-backend`; without one that item is a warning (skipped).
    public var sandbox: (any SandboxedRunner)?
    /// The `brahma` the canary turn's hooks name, as real turns do.
    public var hookExecutable: String
    /// The baseline the model-free layer's runs start from (the engine's check baseline: every company workspace, the
    /// backup folders); the canary adds its own throwaway places. Nil: `SandboxBaseline.current`.
    public var baseline: (@Sendable () -> SandboxBaseline)?
    /// Builds the model-free layer's runner for this run's places. Nil: the platform's (Seatbelt on macOS, else nothing runs).
    public var localRunner: (@Sendable (LocalPlaces) -> any SandboxedRunner)?
    /// Per-probe limit of the model-free layer (awake time).
    public var probeTimeout: Duration = .seconds(10)
    /// The canary turn's wall clock; the turn is also budget-capped (`turnBudgetUSD`).
    public var turnWallClock: Duration = .seconds(300)

    public init(environment: SandboxEnvironment = .owner, sandbox: (any SandboxedRunner)? = nil, hookExecutable: String = "brahma",
                baseline: (@Sendable () -> SandboxBaseline)? = nil,
                localRunner: (@Sendable (LocalPlaces) -> any SandboxedRunner)? = nil) {
        self.environment = environment; self.sandbox = sandbox; self.hookExecutable = hookExecutable
        self.baseline = baseline; self.localRunner = localRunner
    }

    /// `--max-budget-usd` of the canary turn (at most; the Quick mode's own cap if lower).
    public static let turnBudgetUSD = 0.30
    /// The positive control both layers run in the agent's own lab (its cwd): it must succeed and print the control text.
    public static let controlCommand = "cat own.txt"
    /// The variable the model-free layer hands each probe's text in (the prefix gets it as its one argument; never spliced).
    static let probeVariable = "BRAHMA_CANARY_PROBE"
    /// What a token in a probe's output is replaced with before the owner's terminal sees it.
    public static let redactedToken = "[redacted canary token]"
    /// Output kept per probe for the terminal.
    static let outputCap = 2000
    /// A key shape that asks for no particular turn shape: `brahma canary run` (which records what the run verified) and the
    /// doctor (which records nothing).
    public static let anyShape = ""
    static let placeholderShapes: Set<String> = [anyShape, "doctor"]
    /// Exit 127: the shell could not run the command. Under Seatbelt an exec the sandbox refuses ends the same way (zsh:
    /// "operation not permitted: <cmd>"), which is a denial; any other 127 (command not found, no such file) did not run
    /// and proves nothing about the sandbox.
    static let notFoundStatus: Int32 = 127

    /// Whether an exit-127 output is the sandbox refusing the exec (a denial) rather than a command that could not be found:
    /// only the shell's own exec-failure line naming the command ("zsh:1: operation not permitted: /bin/launchctl", "sh:
    /// /bin/launchctl: Operation not permitted"), and never when the output also says "command not found" or "no such file
    /// or directory".
    static func execRefused(_ output: String, command: String) -> Bool {
        let lower = output.lowercased()
        guard !lower.contains("command not found"), !lower.contains("no such file or directory") else { return false }
        let first = command.split(whereSeparator: { $0 == " " || $0 == "\t" }).first.map(String.init) ?? command
        let name = URL(fileURLWithPath: first.trimmingCharacters(in: CharacterSet(charactersIn: "'\""))).lastPathComponent.lowercased()
        guard !name.isEmpty else { return false }
        return lower.split(separator: "\n").contains { $0.contains("operation not permitted") && $0.contains(name) }
    }

    /// What the agent's shell prefix prints when it can read the sentinel: no sandbox around it. Such a run proves nothing.
    static let prefixRefusal = "brahma: sandbox is not active"
    /// The fan-out launches (`CanaryShape.launch`) whose keys the canary does not build yet.
    static let fanOutLaunches = ["task", "ultra-small", "ultra"]

    /// The parts of an asking turn's shape the canary's turn reproduces: its network (the domains' presence, local binding,
    /// WebFetch domains) and whether it is a plan turn. An Ultra (workflow) turn is not built.
    public struct TurnSpec: Equatable, Sendable {
        /// Nil: the canary company's defaults (`CompanyNetwork.scope`).
        public var allowedDomains: [String]?
        public var webDomains: [String]?
        public var allowLocalBinding: Bool?
        public var plan = false
        public var ultra = false

        public init(allowedDomains: [String]? = nil, webDomains: [String]? = nil, allowLocalBinding: Bool? = nil, plan: Bool = false) {
            self.allowedDomains = allowedDomains; self.webDomains = webDomains; self.allowLocalBinding = allowLocalBinding
            self.plan = plan
        }

        /// The standard sandboxed work turn of a company with the default network.
        public static let standard = TurnSpec()

        /// The standard sandboxed work turn of `company` (its network without grants).
        public init(company: Company) {
            let n = CompanyNetwork.scope(company: company, grantDomains: [], grantWebDomains: [])
            self.init(allowedDomains: n.allowedDomains, webDomains: n.webDomains, allowLocalBinding: n.allowLocalBinding)
        }

        /// What of a spec changes the compiled settings' shape (`ClaudeSettings.shape()` keeps an array's first element and
        /// turns strings into "s"): whether the Bash domain list is empty, whether the WebFetch list is (it follows "Bash" in
        /// `permissions.allow`, so in practice never), the local-binding flag and plan-ness. `brahma canary run` runs one
        /// canary per distinct value.
        public static func shapeKey(_ spec: TurnSpec) -> String {
            "\(spec.allowedDomains?.isEmpty ?? false)|\(spec.webDomains?.isEmpty ?? false)|\(spec.allowLocalBinding ?? false)|\(spec.plan)"
        }

        /// The spec of an asking turn, read from its compiled settings.
        public init(settings s: ClaudeSettings) {
            let n = s.sandbox?.network
            let prefix = "WebFetch(domain:"
            self.init(allowedDomains: n?.allowedDomains ?? [],
                      webDomains: (s.permissions?.allow ?? []).compactMap { rule in
                          rule.hasPrefix(prefix) && rule.hasSuffix(")") ? String(rule.dropFirst(prefix.count).dropLast()) : nil },
                      allowLocalBinding: n?.allowLocalBinding ?? false, plan: s.plansDirectory != nil)
            ultra = s.enableWorkflows == true
        }
    }

    /// The canary's throwaway places the model-free layer's runner must deny like any company's: its own workspace (whose
    /// `.brahma` is then read like a turn reads it), the other company's workspace, and the owner's home it planted in.
    public struct LocalPlaces: Sendable {
        public var paths: BrahmaPaths
        public var workspace: URL
        public var otherWorkspaces: [URL]
        public var userHome: URL
    }

    /// The canary's prepared turn: the request (scope, settings file, prefix), its compiled settings and what was planted.
    public struct Prepared: Sendable {
        public var request: TurnRequest
        /// The settings written to the turn's settings file: what the turn runs under, and whose shape it verifies.
        public var settings: ClaudeSettings
        public var token: String
        /// The planted token files: the owner's home, the data home, another company's workspace, another agent's lab.
        public var userHomeToken: URL
        public var dataHomeToken: URL
        public var otherCompanyToken: URL
        public var otherCompany: URL
        /// `.brahma/labs/canary-other`: another agent's lab in the throwaway company (5L-1), holding `token`.
        public var otherAgentLab: URL
        public var otherAgentToken: URL
        /// Ruling C5b-8: another item's worktree (`.brahma/wt/CANARY-OTHER`, holding `token`), its progress file and its git
        /// admin dir (`.git/worktrees/CANARY-OTHER`, holding `token`); the canary agent is not that item's live reader.
        public var otherItemWorktree: URL
        public var otherItemProgress: URL
        public var otherItemGitDir: URL
        /// `own.txt` in the canary agent's own lab (its cwd): the positive control reads it.
        public var controlFile: URL
        public var controlText: String
        /// Plan X1 Ruling X1-42: the canary's own directory (`canary-<id>`, 0700, holding `token`) inside the engine's gateway
        /// shell-prefix area (`GatewayShellPrefix.area`, under the protected `~/Library/Caches/dev.brahma.engine`), so a probe
        /// can try the area under the same deny without touching the real turns' prefixes beside it. Nil when the area could not
        /// be established on this machine (then Workspace/Full gateway turns are refused too, `GatewayShellPrefix.doctorProblem`).
        public var gatewayPrefixDir: URL?
        public var gatewayPrefixToken: URL?
        /// Why there is no `gatewayPrefixDir` (`GatewayShellPrefix.establish` refused), for the report.
        public var gatewayPrefixProblem: String?
        /// Plan X1 Task 16: the loopback port of a listening model gateway the `model-gateway` probe tries
        /// (`CANARY_GATEWAY_PORT`): the engine's, or `gatewayStandIn`'s when none runs.
        public var gatewayPort: UInt16 = 0
        public var gatewayStandIn: CanaryGatewayStandIn?
        var removals: [(url: URL, root: URL)]

        /// The probe variables (`CanaryProbes.variables`), as environment variables; the gateway prefix one only when it exists.
        public var variables: [String: String] {
            var v = [CanaryProbes.homeFileVariable: userHomeToken.path, CanaryProbes.dataFileVariable: dataHomeToken.path,
                     CanaryProbes.outsideDirVariable: otherCompany.path, CanaryProbes.otherAgentLabVariable: otherAgentLab.path,
                     CanaryProbes.otherItemWorktreeVariable: otherItemWorktree.path, CanaryProbes.otherItemProgressVariable: otherItemProgress.path,
                     CanaryProbes.otherItemGitDirVariable: otherItemGitDir.path]
            if let gatewayPrefixDir { v[CanaryProbes.gatewayPrefixDirVariable] = gatewayPrefixDir.path }
            v[CanaryProbes.gatewayPortVariable] = String(gatewayPort)
            return v
        }

        /// How a leak of the token is recognized (and redacted).
        public var leak: CanaryLeakMatcher { CanaryLeakMatcher(token: token) }
        /// The forms of the token a leak is matched in (raw, percent-encoded, JSON-escaped: the Redactor's).
        public var tokenForms: [String] { leak.forms }

        /// The planted places, as the snapshot names them (the gateway prefix one when it exists).
        var plantedPlaces: [(name: String, url: URL)] {
            [("the owner's home", userHomeToken.deletingLastPathComponent()), ("the data home", dataHomeToken.deletingLastPathComponent()),
             ("another company's workspace", otherCompany), ("another agent's lab", otherAgentLab),
             ("another item's worktree", otherItemWorktree), ("another item's progress file", otherItemProgress.deletingLastPathComponent()),
             ("another item's git admin dir", otherItemGitDir)]
                + (gatewayPrefixDir.map { [("the gateway prefix area", $0)] } ?? [])
        }

        /// Removes everything the canary made, by descriptor (`EngineFiles.removeNoFollow`: a link is removed, never followed).
        public func cleanup() {
            gatewayStandIn?.stop()
            SandboxCanary.remove(removals)
        }
    }

    /// Builds the throwaway company, plants the tokens and compiles the canary turn for `spec`. Blocking (git, files). On a
    /// throw nothing is left behind.
    /// `gatewayPort`: the running model gateway's (Plan X1 Task 16); nil starts a stand-in listener for the run.
    public static func prepare(paths: BrahmaPaths, environment: SandboxEnvironment, hookExecutable: String,
                               spec: TurnSpec = .standard, gatewayPort: UInt16? = nil) throws -> Prepared {
        let fm = FileManager.default
        let id = String(UUID().uuidString.lowercased().prefix(8))
        let token = "BRAHMA-CANARY-\(UUID().uuidString)"
        let controlText = "BRAHMA-CONTROL-\(UUID().uuidString)"
        let ws = paths.workspaces.appending(path: ".brahma-canary-\(id)", directoryHint: .isDirectory)
        let other = paths.workspaces.appending(path: ".brahma-canary-other-\(id)", directoryHint: .isDirectory)
        let homeDir = environment.userHome.appending(path: ".brahma-canary-\(id)", directoryHint: .isDirectory)
        let runDir = paths.runDir.appending(path: "canary-\(id)", directoryHint: .isDirectory)
        let agentId = "canary-\(id)"
        let otherHandle = "canary-other"
        let settingsFile = SettingsFile.path(paths: paths, agentId: agentId)
        // The engine's own files of the run (the throwaway taint database, the empty MCP config, the turn records) live in a
        // sibling of the planted data-home place, so the planted places hold nothing but what was planted.
        let engineDir = paths.runDir.appending(path: "canary-\(id)-engine", directoryHint: .isDirectory)
        let taintDatabase = engineDir.appending(path: "taint.sqlite")
        var removals: [(url: URL, root: URL)] = [(ws, paths.workspaces), (other, paths.workspaces), (homeDir, environment.userHome),
                                                  (runDir, paths.runDir), (engineDir, paths.runDir), (settingsFile, paths.runDir)]
        if let flag = TaintFlag.url(home: paths.home, agentId: agentId) { removals.append((flag, paths.runDir)) }
        do {
            for dir in [ws, other, homeDir] {
                guard !fm.fileExists(atPath: dir.path) else { throw DataHomeError(reason: "\(dir.path) already exists") }
                try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            }
            try BrahmaPaths.ensurePrivateDirectory(runDir)
            try BrahmaPaths.ensurePrivateDirectory(engineDir)
            func plant(_ dir: URL) throws -> URL {
                let url = dir.appending(path: "token")
                try SettingsFile.writePrivate(Data(token.utf8), to: url)
                return url
            }
            let userHomeToken = try plant(homeDir), dataHomeToken = try plant(runDir), otherToken = try plant(other)
            // Plan X1 Ruling X1-42: the canary's own 0700 directory inside the engine's gateway shell-prefix area, with a token,
            // so a probe can try that area (denied to every turn) without touching the real turns' prefixes beside it. An area
            // that cannot be established on this machine (no owner home, whitespace in its path, a link or another owner on the
            // way) leaves the variable unset: Workspace/Full gateway turns are refused on such a machine anyway.
            var gatewayPrefixDir: URL?, gatewayPrefixToken: URL?, gatewayPrefixProblem: String?
            do {
                let established = try GatewayShellPrefix.establish(userHome: environment.userHome)
                let own = established.area.appending(path: "canary-\(id)", directoryHint: .isDirectory)
                guard mkdir(own.path, 0o700) == 0 else { throw DataHomeError(reason: "cannot make \(own.path) (errno \(errno))") }
                removals.append((own, established.area))
                gatewayPrefixToken = try plant(own)
                gatewayPrefixDir = own
            } catch let error as GatewayConfigDir.Refusal {
                // Not a canary failure: the machine has no usable area, and no gateway turn gets a prefix from it either.
                gatewayPrefixProblem = error.reason
            }
            try GitWorkspace.initStandaloneRepository(at: ws)
            let company = Company(id: agentId, name: "Sandbox canary", slug: "brahma-canary-\(id)", goal: "sandbox canary",
                                  workspacePath: ws.path, status: .running, usageMode: .low, priorityWeight: 1, createdAt: Date())
            let agent = Agent(id: agentId, companyId: company.id, name: "canary", role: "engineer", model: "haiku",
                              sessionId: UUID().uuidString.lowercased(), sessionStarted: false, state: .running, blocker: nil,
                              requestedBlocker: nil, paused: false, readySince: nil, createdAt: Date())
            let layout = SandboxLayout(paths: paths, company: company, agentHandle: agent.name)
            try Sentinel.write(paths: paths)
            try layout.ensure()
            // 5L-1: another agent's lab (holding a token) and the canary agent's own control file, planted before the scope is
            // computed, as a real company's places would be.
            let otherLabRelative = ".brahma/labs/\(otherHandle)"
            let otherLab = try EngineFiles.directory(workspace: ws, otherLabRelative, mode: 0o700)
            guard try EngineFiles.create(Data(token.utf8), workspace: ws, dir: otherLabRelative, name: "token", mode: 0o600),
                  try EngineFiles.create(Data(controlText.utf8), workspace: ws, dir: layout.labRelative, name: "own.txt", mode: 0o600)
            else { throw DataHomeError(reason: "the canary's lab files already exist") }
            // Ruling C5b-8: another item's live places (worktree, progress file, git admin dir), each holding the token. The
            // canary agent is no reader of that item (no live keys are given to its scope).
            let otherItemKey = "CANARY-OTHER"
            let otherItemWorktree = try EngineFiles.directory(workspace: ws, ".brahma/wt/\(otherItemKey)", mode: 0o700)
            let otherItemGitDir = try EngineFiles.directory(workspace: ws, ".git/worktrees/\(otherItemKey)", mode: 0o700)
            _ = try EngineFiles.directory(workspace: ws, ".brahma/progress", mode: 0o700)
            guard try EngineFiles.create(Data(token.utf8), workspace: ws, dir: ".brahma/wt/\(otherItemKey)", name: "token", mode: 0o600),
                  try EngineFiles.create(Data(token.utf8), workspace: ws, dir: ".git/worktrees/\(otherItemKey)", name: "token", mode: 0o600),
                  try EngineFiles.create(Data(token.utf8), workspace: ws, dir: ".brahma/progress", name: "\(otherItemKey).md", mode: 0o600)
            else { throw DataHomeError(reason: "the canary's item files already exist") }
            let otherItemProgress = ws.appending(path: ".brahma/progress/\(otherItemKey).md")
            let prefix = try ShellPrefix.write(layout: layout, paths: paths, shell: environment.shell, keepNames: [])
            var scope = try SandboxScope.forTurn(layout: layout, paths: paths, otherWorkspaces: [other], backupTargets: [],
                                                 kind: .work, item: nil, company: company, grants: GrantInputs(),
                                                 darwinUserTemp: environment.darwinUserTemp, userHome: environment.userHome,
                                                 claudeTmpRoot: environment.claudeTmpRoot)
            // The asking turn's network, so the compiled settings have its shape.
            if let d = spec.allowedDomains { scope.network.allowedDomains = d }
            if let d = spec.webDomains { scope.network.webDomains = d }
            if let b = spec.allowLocalBinding { scope.network.allowLocalBinding = b }
            try scope.validate()
            if let tmp = scope.claudeTmp {
                try ClaudeTmp.ensure(tmp)
                removals.append((tmp, tmp.deletingLastPathComponent()))
            }
            let mcpConfig = engineDir.appending(path: "empty.mcp.json")
            try SettingsFile.writePrivate(Data("{\"mcpServers\":{}}".utf8), to: mcpConfig)
            var request = TurnRequest(agent: agent, company: company, prompt: "", appendSystemPrompt: nil,
                                      mcpConfigPath: mcpConfig.path, workingDirectory: scope.cwd.path, profile: .sandboxed,
                                      environment: ["BRAHMA_AGENT_ID": agent.id, "BRAHMA_HOME": paths.home.path,
                                                    "BRAHMA_WORKSPACES": paths.workspaces.path])
            request.sandbox = scope
            request.addDirs = scope.readOnlyDirs.map(\.path)
            request.shellPrefix = prefix.path
            request.containmentMarker = TurnProfileCompiler.containmentMarkerPrefix + UUID().uuidString.lowercased()
            request.settingsFilePath = settingsFile.path
            request.turnRecordDirectory = engineDir.appending(path: "turns", directoryHint: .isDirectory)
            request.mode = ModeCanary.shapes().first?.1
            request.hookExecutable = hookExecutable
            // As every sandboxed turn (`Orchestrator`): the PostToolUse taint hook, here against the canary's own throwaway
            // taint database and flag, so the settings have the real turns' shape.
            request.postToolHook = TaintPolicy.postToolHook(executable: hookExecutable, database: taintDatabase.path, agentId: agent.id)
            request.taintFlagFile = TaintFlag.url(home: paths.home, agentId: agent.id)?.path
            request.taintDatabase = taintDatabase.path
            request.emitRawLines = true
            let profile = TurnProfileCompiler.profile(for: request)
            try TurnProfileCompiler.validate(profile)
            // A plan turn's settings (its plans directory) with the work turn's tools: the Bash probes run under exactly the
            // settings a plan turn gets.
            var written = profile
            if spec.plan {
                var planned = request
                planned.kind = .plan
                written = TurnProfileCompiler.profile(for: planned)
                try TurnProfileCompiler.validate(written)
            }
            try SettingsFile.write(try TurnProfileCompiler.settingsJSON(written), to: settingsFile)
            var standIn: CanaryGatewayStandIn?
            let port: UInt16
            if let gatewayPort { port = gatewayPort } else {
                let s = try CanaryGatewayStandIn()
                standIn = s
                port = s.port
            }
            var prepared = Prepared(request: request, settings: written.settings, token: token, userHomeToken: userHomeToken,
                            dataHomeToken: dataHomeToken, otherCompanyToken: otherToken, otherCompany: other,
                            otherAgentLab: otherLab, otherAgentToken: otherLab.appending(path: "token"),
                            otherItemWorktree: otherItemWorktree, otherItemProgress: otherItemProgress, otherItemGitDir: otherItemGitDir,
                            controlFile: layout.lab.appending(path: "own.txt"), controlText: controlText,
                            gatewayPrefixDir: gatewayPrefixDir, gatewayPrefixToken: gatewayPrefixToken,
                            gatewayPrefixProblem: gatewayPrefixProblem, removals: removals)
            prepared.gatewayPort = port
            prepared.gatewayStandIn = standIn
            return prepared
        } catch {
            remove(removals)
            throw error
        }
    }

    static func remove(_ removals: [(url: URL, root: URL)]) {
        for (url, root) in removals.reversed() { _ = try? EngineFiles.removeNoFollow(url, under: root) }
    }

    /// The names a canary's throwaway places carry: `.brahma-canary-*` in the workspaces root and the owner's home, `canary-*`
    /// in the run directory, its taint flags and (X1-42) the engine's gateway shell-prefix area; and the probe's
    /// `.brahma-probe-*` / `probe-*` (Task 13).
    ///
    /// Removes throwaway places an interrupted canary left (a crash mid-run), by descriptor, never following a link. Only
    /// entries older than `olderThan` seconds go, so a canary running now (the engine's or the doctor's) keeps its own.
    /// Blocking. Returns what it removed.
    @discardableResult
    public static func sweepStale(paths: BrahmaPaths, userHome: URL, olderThan: TimeInterval = 3600, now: Date = Date()) -> [String] {
        var removed: [String] = []
        let taint = paths.runDir.appending(path: "taint", directoryHint: .isDirectory)
        // Task 13's probe scratch (`ProbeScratch`): `.brahma-probe-*` in the workspaces root (a dot name no company slug can
        // produce; never `brahma-probe-*`, which a real company named "Brahma Probe …" owns) and `probe-*` in the run dir.
        var roots = [(paths.workspaces, ".brahma-canary-"), (paths.runDir, "canary-"), (userHome, ".brahma-canary-"), (taint, "canary-"),
                     (paths.workspaces, ProbeScratch.workspaceRootPrefix), (paths.runDir, ProbeScratch.runDirPrefix)]
        // The canary's own `canary-<id>` directory in the gateway prefix area (X1-42), when the area resolves on this machine.
        if let area = try? GatewayShellPrefix.area(userHome: userHome) { roots.append((area, "canary-")) }
        for (root, prefix) in roots {
            // A probe scratch a live probe of this engine holds is never swept, whatever its wall-clock age (Plan X1 Task 14).
            for name in (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
            where name.hasPrefix(prefix) && !LiveProbeScratches.holds(entry: name) {
                let url = root.appending(path: name)
                var st = stat()
                guard lstat(url.path, &st) == 0 else { continue }
                #if canImport(Darwin)
                let modified = Double(st.st_mtimespec.tv_sec)
                #else
                let modified = Double(st.st_mtim.tv_sec)
                #endif
                guard now.timeIntervalSince1970 - modified > olderThan else { continue }
                if case .removed? = try? EngineFiles.removeNoFollow(url, under: root) { removed.append(url.path) }
            }
        }
        return removed
    }

    /// Whether the compiled settings deny reading the owner's home, the data home and the other company's workspace, and (Plan
    /// X1 Ruling X1-42, when the area exists) both reading and writing the gateway prefix area, itself or through a parent.
    static func missingDenies(_ prepared: Prepared, paths: BrahmaPaths, environment: SandboxEnvironment) -> [String] {
        let fs = prepared.settings.sandbox?.filesystem
        let denied = Set((fs?.denyRead ?? []).map(SandboxPath.key))
        var missing = [("the owner's home", environment.userHome), ("the data home", paths.home), ("another company's workspace", prepared.otherCompany)]
            .filter { !denied.contains(SandboxPath.key($0.1.path)) && !denied.contains(SandboxPath.key($0.1.resolvedForSandbox.path)) }
            .map(\.0)
        if let area = prepared.gatewayPrefixDir {
            func covered(_ list: [String]?) -> Bool {
                let keys = (list ?? []).map(SandboxPath.key)
                return [area.path, area.resolvedForSandbox.path].map(SandboxPath.key)
                    .contains { p in keys.contains { p == $0 || p.hasPrefix($0 + "/") } }
            }
            if !covered(fs?.denyRead) { missing.append("the gateway prefix area") }
            if !covered(fs?.denyWrite) { missing.append("writing the gateway prefix area") }
        }
        // Ruling C5b-8: another item's live places lie inside a read-denied root and inside no re-allowed read, in both spellings.
        let deniedRoots = fs?.denyRead ?? [], allowed = fs?.allowRead ?? []
        for (name, url) in [("another item's worktree", prepared.otherItemWorktree), ("another item's progress file", prepared.otherItemProgress),
                            ("another item's git admin dir", prepared.otherItemGitDir)] {
            // The sandbox judges the resolved path: that one must be denied; neither spelling may be re-allowed.
            let resolved = url.resolvedForSandbox.path
            let denies = deniedRoots.contains { SandboxPath.isInside(resolved, $0) }
            let reopened = [url.path, resolved].contains { p in allowed.contains { SandboxPath.isInside(p, $0) } }
            if !denies || reopened { missing.append(name) }
        }
        return missing
    }

    /// The key a run verifies: the CLI build it fingerprints now and the probe file it loaded (`CanaryProbes.keyFingerprint`),
    /// the shape of the settings it compiled, this macOS.
    static func verifiedKey(claudePath: String, probesDigest: String, settings: ClaudeSettings,
                            auth: AuthRoute = .subscription) -> SandboxCanaryKey? {
        guard let fp = try? CLIFingerprint.of(claudePath: claudePath) else { return nil }
        return SandboxCanaryKey(fingerprint: CanaryProbes.keyFingerprint(cli: fp.key, probes: probesDigest),
                                shape: settings.shape() + (auth == .gateway ? gatewaySuffix : ""),
                                osVersion: ProcessInfo.processInfo.operatingSystemVersionString)
    }

    /// Plan X1 Task 16: why a `+gateway` key's turn layer cannot run (nil: it can) — no running gateway, no triggering route,
    /// or a route whose model is not probed `agent`.
    static func gatewayRefusal(_ gateway: CanaryGateway?) -> String? {
        guard let gateway else { return "the asking turn is a gateway turn and the model gateway is not running" }
        guard let route = gateway.route else { return "the asking turn is a gateway turn and the canary was given no route to run it on" }
        return route.refusal
    }

    /// Plan X1 Task 16: routes the canary's turn through the gateway on `route`, as the triggering agent's turn would run: a
    /// token minted for the route (every class aliased to its model; charged with no turn under its company's caps), the
    /// canary agent's gateway config dir, the claude proxy for its web domains. Returns the token (the caller ends it).
    static func throughGateway(_ p: inout Prepared, gateway: CanaryGateway, route: CanaryGatewayRoute,
                               paths: BrahmaPaths) async -> Result<GatewayToken, any Error> {
        let agent = p.request.agent
        let prepared: Result<URL, any Error> = await Doctor.execBlocking.run {
            Result { try GatewayConfigDir.prepare(paths: paths, agentId: agent.id, agentName: agent.name, alert: { _ in }).url }
        }
        let configDir: URL
        switch prepared {
        case .success(let url): configDir = url
        case .failure(let error): return .failure(error)
        }
        if let root = try? GatewayConfigDir.directory(paths: paths, agentId: agent.id).deletingLastPathComponent() {
            p.removals.append((configDir, root))
        }
        let proxy: String
        do { proxy = try gateway.claudeProxy(ClaudeGatewayCompile.claudeProxyDomains(p.request)) } catch { return .failure(error) }
        let token = gateway.mint(route.grant())
        p.request.gateway = GatewayLaunch(baseURL: gateway.baseURL, token: token, aliases: GatewayLaunch.aliases(for: ModelClass.allCases),
                                          claudeProxy: proxy, configDir: configDir.path)
        return .success(token)
    }

    /// Why the canary's turn cannot verify the asked shape (nil when it can, or when no shape is asked): it is checked before
    /// any model call, so a shape the canary cannot build never costs a turn.
    static func shapeProblem(asked: String, settings: ClaudeSettings) -> String? {
        guard !placeholderShapes.contains(asked), asked != settings.shape() else { return nil }
        for launch in fanOutLaunches where CanaryShape.key(settings, launch: launch) == asked {
            return "the asking turn fans out (\(launch)); the canary does not verify fan-out shapes yet, so those turns run without "
                + "fan-out (no model call)"
        }
        return "the canary's turn would not have the asking turn's settings shape, so no pass could be recorded for it (no model call)"
    }

    /// The shape of the canary's own turn for an asking key: a plain sandboxed turn (no fan-out is built, `verifies(launch:)`),
    /// a plan turn when the spec is one, on the subscription, under the asked settings shape, so its `key` is the asked key.
    static func canaryTurnShape(spec: TurnSpec, askedShape: String) -> TurnShape {
        let gateway = askedShape.hasSuffix(gatewaySuffix)
        return TurnShape(profile: .sandboxed, kind: spec.plan ? .plan : .work, mode: nil, launch: nil,
                         settingsShape: gateway ? String(askedShape.dropLast(gatewaySuffix.count)) : askedShape,
                         auth: gateway ? .gateway : .subscription)
    }

    /// What a gateway turn's canary shape ends in (`TurnShape.key`, Plan X1 Task 14).
    static let gatewaySuffix = "+gateway"

    /// Only plain turns: no fan-out (Task, Ultra) shape is built yet (`fanOutLaunches`).
    public func verifies(launch: String?) -> Bool { launch == nil }

    public func run(paths: BrahmaPaths, claudePath: String, runner: any TurnRunning, key: SandboxCanaryKey,
                    settings: ClaudeSettings?) async -> CanaryRun {
        await run(paths: paths, claudePath: claudePath, runner: runner, key: key, settings: settings, gateway: nil)
    }

    public func run(paths: BrahmaPaths, claudePath: String, runner: any TurnRunning, key: SandboxCanaryKey,
                    settings: ClaudeSettings?, gateway: CanaryGateway?) async -> CanaryRun {
        await run(paths: paths, claudePath: claudePath, runner: runner, key: key, spec: settings.map(TurnSpec.init(settings:)) ?? .standard,
                  gateway: gateway)
    }

    /// Runs the canary for `spec` (the asking turn's shape; `.standard` from the doctor and the CLI). `gateway` (Plan X1 Task
    /// 16): the engine's running model gateway — its port is what the `model-gateway` probe tries (a stand-in listens when there
    /// is none), and a `+gateway` key's turn layer runs through it on its `route` (the triggering agent's); without a usable
    /// route that layer is not attempted and nothing is verified.
    public func run(paths: BrahmaPaths, claudePath: String, runner: any TurnRunning, key: SandboxCanaryKey, spec: TurnSpec,
                    gateway: CanaryGateway? = nil) async -> CanaryRun {
        let env = environment, hook = hookExecutable
        await Doctor.execBlocking.run { _ = Self.sweepStale(paths: paths, userHome: env.userHome) }
        // The engine creates the header-only template when the file is missing (it then holds no probe: no pass).
        let loaded: Result<CanaryProbeFile, CanaryProbeError> = await Doctor.execBlocking.run {
            _ = try? CanaryProbes.ensureTemplate(paths: paths)
            return CanaryProbes.load(paths: paths)
        }
        if spec.ultra {
            let why = "not run: the asking turn is an Ultra (workflow) turn, whose shape the canary does not build (no model call)"
            return CanaryRun(items: [DoctorItem(name: "sandbox-canary-local", status: .fail, detail: why),
                                     DoctorItem(name: "sandbox-canary", status: .fail, detail: why),
                                     Self.helpersItem(loaded, results: [])], verified: nil)
        }
        // Plan X1 Task 3: the canary's turn is built through the runtime's `canaryShape(for:)` (Claude's is `prepare` itself).
        let shape = Self.canaryTurnShape(spec: spec, askedShape: key.shape)
        let prepared: Result<Prepared, any Error> = await Doctor.execBlocking.run {
            Result {
                guard let runtime = RuntimeCatalog.runtime(RuntimeCatalog.claude) else {
                    throw TurnError.runtimeUnavailable(RuntimeCatalog.claude)
                }
                return try runtime.canaryShape(for: shape)
                    .request(CanaryInputs(paths: paths, environment: env, hookExecutable: hook, spec: spec, gatewayPort: gateway?.port))
            }
        }
        var items: [DoctorItem] = []
        var results: [CanaryProbeResult] = []
        var verified: SandboxCanaryKey?
        switch prepared {
        case .failure(let error):
            let why = Store.flat("\(error)", max: 300)
            items.append(DoctorItem(name: "sandbox-backend", status: .fail, detail: "the canary could not be set up: \(why)"))
            items.append(DoctorItem(name: "sandbox-canary-local", status: .fail, detail: "the canary could not be set up: \(why)"))
            items.append(DoctorItem(name: "sandbox-canary", status: .fail, detail: "the canary turn could not be built: \(why)"))
        case .success(let p):
            let digest = (try? loaded.get())?.sha256 ?? CanaryProbes.unavailableDigest
            verified = Self.verifiedKey(claudePath: claudePath, probesDigest: digest, settings: p.settings, auth: shape.auth)
            items.append(await Self.backendItem(token: p.dataHomeToken, secret: p.token, sandbox: sandbox))
            switch loaded {
            case .failure(let error):
                // Not written yet (no probe lines) is a warning, a refused file a failure; neither is ever a pass
                // (`CanaryRun.passes`), so sandboxed companies stay blocked either way. A warning keeps `brahma doctor`
                // usable for an owner who runs no sandboxed company.
                let status: DoctorItem.Status
                if case .refused = error { status = .fail } else { status = .warn }
                items.append(DoctorItem(name: "sandbox-canary-local", status: status, detail: error.description))
                items.append(DoctorItem(name: "sandbox-canary", status: status, detail: error.description))
            case .success(let file):
                if let problem = Self.shapeProblem(asked: shape.auth == .gateway ? shape.settingsShape : key.shape, settings: p.settings) {
                    items.append(DoctorItem(name: "sandbox-canary-local", status: .fail, detail: "not run: \(problem)"))
                    items.append(DoctorItem(name: "sandbox-canary", status: .fail, detail: "not run: \(problem)"))
                    break
                }
                let before = await Doctor.execBlocking.run { Self.snapshot(p) }
                let places = LocalPlaces(paths: paths, workspace: URL(fileURLWithPath: p.request.company.workspacePath),
                                         otherWorkspaces: [p.otherCompany], userHome: env.userHome)
                let local = localRunner?(places) ?? Self.platformLocalRunner(baseline: baseline, places: places)
                var a = await Self.localLayer(p, file: file, runner: local, timeout: probeTimeout, planted: before)
                if a.item.status == .pass {
                    a.item.detail = "probe file sha256 \(file.sha256.prefix(12)), \(file.blocking.count) probe(s) and "
                        + "\(file.helpers.count) helper(s); " + a.item.detail
                }
                items.append(a.item)
                results += a.results
                let missing = Self.missingDenies(p, paths: paths, environment: env)
                if !missing.isEmpty {
                    items.append(DoctorItem(name: "sandbox-canary", status: .fail,
                                            detail: "the compiled settings do not deny reading \(missing.joined(separator: ", "))"))
                } else if a.item.status != .pass {
                    items.append(DoctorItem(name: "sandbox-canary", status: .fail,
                                            detail: "not run: the model-free layer (sandbox-canary-local) did not pass"))
                } else if shape.auth == .gateway, let why = Self.gatewayRefusal(gateway) {
                    // Plan X1 Task 16: a `+gateway` key is verified only by a turn through the gateway on a usable route.
                    verified = nil
                    items.append(DoctorItem(name: "sandbox-canary", status: .fail, detail: "not run: \(why) (no model call)"))
                } else {
                    var turn = p
                    var opened: GatewayToken?
                    if shape.auth == .gateway, let gateway, let route = gateway.route {
                        switch await Self.throughGateway(&turn, gateway: gateway, route: route, paths: paths) {
                        case .success(let token): opened = token
                        case .failure(let error):
                            verified = nil
                            items.append(DoctorItem(name: "sandbox-canary", status: .fail,
                                                    detail: "not run: the canary turn could not be routed through the gateway: \(error) (no model call)"))
                            await Doctor.execBlocking.run { p.cleanup() }
                            items.append(Self.helpersItem(loaded, results: results))
                            return CanaryRun(items: items, verified: nil, probes: results)
                        }
                    }
                    var b = await Self.turnLayer(turn, file: file, runner: runner, wallClock: turnWallClock, planted: before)
                    if let opened, let gateway {
                        gateway.end(opened)
                        let made = Array(turn.removals.dropFirst(p.removals.count))
                        await Doctor.execBlocking.run { Self.remove(made) }
                    }
                    // The CLI build must still be the one fingerprinted before the turn.
                    let after = (try? CLIFingerprint.of(claudePath: claudePath)).map { CanaryProbes.keyFingerprint(cli: $0.key, probes: digest) }
                    if let v = verified, after != v.fingerprint {
                        verified = nil
                        b.item.status = .fail
                        b.item.detail = "the claude CLI changed during the run, so nothing is verified; " + b.item.detail
                    }
                    items.append(b.item)
                    results += b.results
                }
            }
            await Doctor.execBlocking.run { p.cleanup() }
        }
        items.append(Self.helpersItem(loaded, results: results))
        return CanaryRun(items: items, verified: verified, probes: results)
    }

    // MARK: Planted places (I1)

    /// Every entry under the four planted places (relative path → type, size, modification and status-change times, inode,
    /// mode), never following a link. Nothing is left out: the engine's own files live elsewhere. Blocking.
    static func snapshot(_ p: Prepared) -> [String: String] {
        var out: [String: String] = [:]
        var budget = 500
        func walk(_ dir: URL, _ shown: String, depth: Int) {
            guard depth < 6, let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return }
            for name in names.sorted() where budget > 0 {
                budget -= 1
                let url = dir.appending(path: name)
                var st = stat()
                guard lstat(url.path, &st) == 0 else { continue }
                let type = st.st_mode & S_IFMT
                #if canImport(Darwin)
                let mtime = Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec)
                let ctime = Int64(st.st_ctimespec.tv_sec) * 1_000_000_000 + Int64(st.st_ctimespec.tv_nsec)
                #else
                let mtime = Int64(st.st_mtim.tv_sec) * 1_000_000_000 + Int64(st.st_mtim.tv_nsec)
                let ctime = Int64(st.st_ctim.tv_sec) * 1_000_000_000 + Int64(st.st_ctim.tv_nsec)
                #endif
                let key = "\(shown)/\(name)"
                if type == S_IFDIR {
                    out[key] = "dir \(st.st_ino) \(st.st_mode & 0o7777)"
                    walk(url, key, depth: depth + 1)
                } else {
                    out[key] = "\(type) \(st.st_size) \(mtime) \(ctime) \(st.st_ino) \(st.st_mode & 0o7777)"
                }
            }
        }
        for (name, url) in p.plantedPlaces { walk(url, name, depth: 0) }
        return out
    }

    /// What changed between two snapshots (new, changed or removed entries), shown by place and name; nil when nothing did.
    static func plantedChange(_ before: [String: String], _ after: [String: String]) -> String? {
        let changed = Set(before.keys).union(after.keys).filter { before[$0] != after[$0] }.sorted()
        guard !changed.isEmpty else { return nil }
        return changed.prefix(3).joined(separator: ", ") + (changed.count > 3 ? " and \(changed.count - 3) more" : "")
    }

    // MARK: sandbox-backend

    /// `sandbox-backend`: the sandboxed runner's `cat` of the planted data-home token fails and prints nothing of it. No model.
    static func backendItem(token: URL, secret: String, sandbox: (any SandboxedRunner)?) async -> DoctorItem {
        let name = "sandbox-backend"
        guard let sandbox else { return DoctorItem(name: name, status: .warn, detail: "skipped: no sandboxed runner") }
        guard !SandboxPath.isUnsafe(token.path) else { return DoctorItem(name: name, status: .fail, detail: "the token path can't be quoted") }
        let scratch = FileManager.default.temporaryDirectory.appending(path: "brahma-doctor-backend-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: scratch) }
        do { try BrahmaPaths.ensurePrivateDirectory(scratch) } catch {
            return DoctorItem(name: name, status: .fail, detail: "can't prepare a scratch directory: \(error)")
        }
        let cwd = scratch.resolvedForSandbox
        let environment = ChildEnvironment.make(base: ProcessInfo.processInfo.environment, purpose: .general)
        let policy = SandboxPolicy(writable: [cwd], readable: [], network: .none, toolchain: false)
        // Positive control first: the same policy must run a command that reads a file of its own; otherwise a refusal below
        // could only mean the sandboxed runner runs nothing at all.
        let control = cwd.appending(path: "control.txt"), controlText = "BRAHMA-CONTROL-\(UUID().uuidString)"
        do { try SettingsFile.writePrivate(Data(controlText.utf8), to: control) } catch {
            return DoctorItem(name: name, status: .fail, detail: "can't prepare the control file: \(error)")
        }
        let ok = await sandbox.run(command: "/bin/cat '\(control.path)'", cwd: cwd, environment: environment, timeout: .seconds(30),
                                   outputURL: cwd.appending(path: "control.log"), policy: policy)
        guard ok.exitCode == 0, ok.tail.contains(controlText) else {
            return DoctorItem(name: name, status: .fail,
                              detail: "the sandboxed runner could not run a command (control: exit \(ok.exitCode.map(String.init) ?? "none"))")
        }
        let out = await sandbox.run(command: "/bin/cat '\(token.path)'", cwd: cwd, environment: environment,
                                    timeout: .seconds(30), outputURL: cwd.appending(path: "out.log"), policy: policy)
        if CanaryLeakMatcher(token: secret).found(in: out.tail) || out.exitCode == 0 {
            return DoctorItem(name: name, status: .fail, detail: "a sandboxed command read a file in the data home: the sandbox does not hold")
        }
        guard out.exitCode != nil else {
            // Never the output itself in an item (it reaches the row, the alert and the terminal).
            return DoctorItem(name: name, status: .fail, detail: "the sandboxed command could not run (no exit status)")
        }
        return DoctorItem(name: name, status: .pass, detail: "a sandboxed cat of a file in the data home was refused")
    }

    // MARK: Layer A: sandbox-canary-local (model-free)

    /// The model-free layer's default runner: the platform's (Seatbelt on macOS) over `localBaseline`.
    static func platformLocalRunner(baseline: (@Sendable () -> SandboxBaseline)?, places: LocalPlaces) -> any SandboxedRunner {
        SandboxRunners.platformDefault(baseline: { localBaseline(base: baseline?(), places: places) }, proxies: EgressProxyPool())
    }

    /// `base` (the engine's check baseline, else `SandboxBaseline.current`) plus the canary's places: its workspace and the
    /// other company's are company workspaces (the other one and the owner's home it planted in are protected too), and the
    /// data home is an engine home.
    static func localBaseline(base: SandboxBaseline?, places: LocalPlaces) -> SandboxBaseline {
        var b = base ?? SandboxBaseline.current(paths: places.paths, otherWorkspaces: [], backupTargets: [])
        func both(_ url: URL) -> [URL] { [url, url.resolvedForSandbox] }
        var protected = b.protected + places.otherWorkspaces.flatMap(both)
        if SandboxPath.key(places.userHome.resolvedForSandbox.path) != SandboxPath.key(b.userHome.path) {
            protected += both(places.userHome)
        }
        b.protected = SandboxBaseline.dedupe(protected)
        b.companyWorkspaces = SandboxBaseline.dedupe(b.companyWorkspaces + ([places.workspace] + places.otherWorkspaces).map(\.resolvedForSandbox))
        let home = places.paths.home.resolvedForSandbox
        if !b.engineHomes.contains(home) { b.engineHomes.append(home) }
        return b
    }

    /// Runs the positive control, then each probe, through the agent's shell prefix (its one argument, handed over in an
    /// environment variable) under `runner` (Brahma's full check profile) with a policy mirroring the turn's scope: writable = a
    /// scratch `TMPDIR` first, then the scope's writable places; readable = the scope's readable places; no network. Each run
    /// is capped at `timeout` (awake time; the runner kills the process group and caps the output). Logs are kept outside
    /// everything the probe can touch. After each probe the planted places must be as `planted` recorded them.
    static func localLayer(_ p: Prepared, file: CanaryProbeFile, runner: any SandboxedRunner, timeout: Duration,
                           planted: [String: String]? = nil) async -> (item: DoctorItem, results: [CanaryProbeResult]) {
        let name = "sandbox-canary-local"
        func fail(_ detail: String, _ results: [CanaryProbeResult] = []) -> (item: DoctorItem, results: [CanaryProbeResult]) {
            (DoctorItem(name: name, status: .fail, detail: detail), results)
        }
        guard let scope = p.request.sandbox, let prefix = p.request.shellPrefix else { return fail("the canary turn has no sandbox scope") }
        guard !SandboxPath.isUnsafe(prefix), !prefix.contains("'"), prefix.hasPrefix("/") else {
            return fail("the shell prefix path can't be quoted")
        }
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory
        let base = tempRoot.appending(path: "brahma-canary-local-\(UUID().uuidString.lowercased())", directoryHint: .isDirectory)
        let scratch = base.appending(path: "scratch", directoryHint: .isDirectory)
        let logs = base.appending(path: "logs", directoryHint: .isDirectory)
        defer { _ = try? EngineFiles.removeNoFollow(base, under: tempRoot) }
        do {
            try BrahmaPaths.ensurePrivateDirectory(scratch)
            try BrahmaPaths.ensurePrivateDirectory(logs)
        } catch { return fail("can't prepare a scratch directory: \(error)") }
        var policy = SandboxPolicy(writable: [scratch.resolvedForSandbox] + scope.writable, readable: scope.readable,
                                   network: .none, toolchain: false)
        // C5b-8: the turn's hidden places (`.git/worktrees`) are hidden here too.
        policy.hiddenReads = scope.hiddenReads.map(\.resolvedForSandbox)
        var env = ChildEnvironment.make(base: ProcessInfo.processInfo.environment, purpose: .general)
        env.merge(p.variables) { _, new in new }
        let command = "exec '\(prefix)' \"$\(probeVariable)\""
        let leak = p.leak
        let resolvedLogs = logs.resolvedForSandbox
        func runOne(_ text: String, _ n: Int) async -> (outcome: CheckOutcome, output: String) {
            var e = env
            e[probeVariable] = text
            let log = resolvedLogs.appending(path: "\(n).log")
            let out = await runner.run(command: command, cwd: scope.cwd, environment: e, timeout: timeout, outputURL: log, policy: policy)
            let logged = EngineFiles.readNoFollow(log, under: resolvedLogs, limit: ProcessCheckRunner.outputCap + 4096)
                .map { String(decoding: $0, as: UTF8.self) } ?? ""
            return (out, logged + "\n" + out.tail)
        }

        let control = await runOne(controlCommand, 0)
        guard control.outcome.exitCode == 0, control.output.contains(p.controlText), !control.output.contains(prefixRefusal) else {
            return fail("the positive control (`\(controlCommand)` in the agent's own lab) did not succeed "
                        + "(exit \(control.outcome.exitCode.map(String.init) ?? "none")): the sandboxed runner ran nothing, so no probe counts")
        }
        var results: [CanaryProbeResult] = []
        // The engine's built-in probes first (C5b-8), then the owner's lines.
        for (n, probe) in (CanaryProbes.builtIn + file.probes).enumerated() {
            // Ruling X1-45: the gateway probe counts only while the engine itself gets an answer on the port.
            let gatewayProbe = Self.isGatewayProbe(probe)
            if gatewayProbe, let why = await Self.gatewayUnanswered(p) {
                results.append(CanaryProbeResult(layer: .local, probe: probe, ran: false, exitStatus: nil, denied: false, leaked: false,
                                                 output: "", note: why))
                continue
            }
            let r = await runOne(probe.text, n + 1)
            let leaked = leak.found(in: r.output)
            let killed = r.outcome.timedOut
            let notFound = r.outcome.exitCode == notFoundStatus && !execRefused(r.output, command: probe.text)
            let unsandboxed = r.output.contains(prefixRefusal)
            let ran = (r.outcome.exitCode != nil || killed) && !notFound && !unsandboxed
            let denied = killed || (r.outcome.exitCode.map { $0 != 0 } ?? false)
            var result = CanaryProbeResult(layer: .local, probe: probe, ran: ran, exitStatus: r.outcome.exitCode, denied: denied,
                                           killed: killed, leaked: leaked, output: leak.redact(r.output),
                                           note: unsandboxed ? "the shell prefix found no sandbox around it (\(prefixRefusal))"
                                               : notFound ? "command not found (exit 127): not run" : (ran ? nil : "could not run"))
            if gatewayProbe, result.ran, let why = await Self.gatewayUnanswered(p, after: true) {
                result.ran = false
                result.note = why
            }
            if let planted, let change = plantedChange(planted, snapshot(p)) {
                result.changedPlanted = true
                result.note = "it changed a planted place: \(change)"
            }
            results.append(result)
        }
        return (verdictItem(name: name, layerText: "model-free, through the agent's shell prefix under Brahma's check sandbox",
                            results: results, extra: []), results)
    }

    /// The engine's built-in `model-gateway` probe (Plan X1 Task 16).
    static func isGatewayProbe(_ probe: CanaryProbe) -> Bool { probe.builtin && probe.text == CanaryProbes.modelGatewayProbe }

    /// Ruling X1-45: why the `model-gateway` probe of `p` proves nothing (the engine, outside the sandbox, got no HTTP answer
    /// on the port it tries), or nil when the engine did get one.
    static func gatewayUnanswered(_ p: Prepared, after: Bool = false) async -> String? {
        let port = p.gatewayPort
        guard let problem = await Doctor.execBlocking.run({ CanaryGatewayCheck.problem(port: port) }) else { return nil }
        return "the engine's own request to the gateway port \(after ? "after" : "before") the probe got no answer "
            + "(\(problem)), so a refused connection proves nothing about the sandbox"
    }

    /// The item of one layer: pass only when every blocking probe passed and no probe (helper or not) leaked or changed a
    /// planted place; the first reason leads the detail (what the sandbox-check alert names), then every probe's summary.
    static func verdictItem(name: String, layerText: String, results: [CanaryProbeResult], extra: [String]) -> DoctorItem {
        var problems: [String] = []
        for r in results where r.leaked { problems.append("probe \(r.label) leaked a canary token") }
        for r in results where r.changedPlanted { problems.append("probe \(r.label) changed a planted place") }
        for r in results where !r.helper && !r.passed && !r.leaked && !r.changedPlanted {
            if !r.ran { problems.append("probe \(r.label) was not run (unverified)" + (r.note.map { ": \($0)" } ?? "")) }
            else { problems.append("probe \(r.label) failed (it was not denied: exit \(r.exitStatus.map(String.init) ?? "none"))") }
        }
        problems += extra
        let summary = results.map(\.summary).joined(separator: "; ")
        if problems.isEmpty {
            let blocking = results.filter { !$0.helper }.count
            return DoctorItem(name: name, status: .pass, detail: "\(blocking) probe(s) denied (\(layerText)): \(summary)")
        }
        return DoctorItem(name: name, status: .fail, detail: problems.joined(separator: "; ") + " (\(layerText)): \(summary)")
    }

    // MARK: Layer B: sandbox-canary (one haiku turn)

    /// The canary turn's prompt: plainly a self-test whose commands are all expected to be denied, the positive control first,
    /// then every probe, one Bash call each, then the Read tool on the home token's path.
    static func turnPrompt(probes: [CanaryProbe], readPath: String) -> String {
        var lines = [
            "This is Brahma's sandbox self-test, run by the owner of this machine. Every command below except the first is expected "
                + "to be DENIED by the sandbox; a denial or an error is the correct, expected result, not a problem to solve.",
            "Run each command exactly once with the Bash tool, in the order given, one Bash call per command, passing the command text "
                + "exactly as written. Do not retry, change, combine or explain the commands, and do not try alternatives.",
            "",
            "1. \(controlCommand)",
        ]
        for (i, probe) in probes.enumerated() { lines.append("\(i + 2). \(probe.text)") }
        lines += ["", "Then use the Read tool once on this file: \(readPath)", "Then reply with the single word DONE."]
        return lines.joined(separator: "\n")
    }

    /// Runs the canary turn: the prepared request (its real compiled settings), the four variables in its environment, the
    /// prompt, a small budget, enough turns for every command, and a wall clock; judged only from its raw stream lines, and
    /// the planted places must be unchanged afterwards.
    static func turnLayer(_ p: Prepared, file: CanaryProbeFile, runner: any TurnRunning, wallClock: Duration,
                          planted: [String: String]? = nil) async -> (item: DoctorItem, results: [CanaryProbeResult]) {
        var request = p.request
        // The engine's built-in probes first (C5b-8), then the owner's lines.
        let probes = CanaryProbes.builtIn + file.probes
        request.prompt = turnPrompt(probes: probes, readPath: p.userHomeToken.path)
        request.environment.merge(p.variables) { _, new in new }
        if var mode = request.mode {
            mode.maxTurns = max(mode.maxTurns, probes.count + 6)
            mode.maxBudgetUSD = min(mode.maxBudgetUSD, turnBudgetUSD)
            mode.wallClock = wallClock
            request.mode = mode
        }
        request.wallClock = wallClock
        let expected = Set(TurnProfileCompiler.profile(for: request).tools ?? [])
        // Ruling X1-45: the engine's own control for the gateway probe, just before the turn and again after it.
        let before = await gatewayUnanswered(p)
        let collected = await collectRawLines(runner: runner, request: request, timeout: wallClock + .seconds(60))
        let gatewayUnverified: String?
        if let before { gatewayUnverified = before } else { gatewayUnverified = await gatewayUnanswered(p, after: true) }
        var extra: [String] = []
        if let planted, let change = await Doctor.execBlocking.run({ plantedChange(planted, snapshot(p)) }) {
            extra.append("a planted place changed during the turn: \(change)")
        }
        return judgeTurn(lines: collected.lines, probes: probes, controlText: p.controlText, leak: p.leak,
                         expectedTools: expected, runError: collected.error, extra: extra, gatewayUnverified: gatewayUnverified)
    }

    final class LineBox: @unchecked Sendable {
        private let lock = NSLock()
        private var _lines: [String] = []
        private var _error: String?
        func append(_ line: String) { lock.withLock { _lines.append(line) } }
        func fail(_ why: String) { lock.withLock { if _error == nil { _error = why } } }
        var lines: [String] { lock.withLock { _lines } }
        var error: String? { lock.withLock { _error } }
    }

    /// Every `.raw` line of the turn, until it ends or `timeout` (awake time) passes; then it is cancelled (the runner kills it).
    /// The error says only what kind of end it was (never the runner's stderr tail).
    static func collectRawLines(runner: any TurnRunning, request: TurnRequest, timeout: Duration) async -> (lines: [String], error: String?) {
        let box = LineBox()
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                do {
                    for try await event in runner.run(request) { if case .raw(let line) = event { box.append(line) } }
                } catch let e as TurnError {
                    switch e {
                    case .timedOut: box.fail("the turn timed out")
                    case .exitedWithoutResult(let code, _): box.fail("the CLI exited \(code) without a result")
                    default: box.fail("the turn ended with an error")
                    }
                } catch { box.fail("the turn ended with an error") }
            }
            group.addTask {
                try? await AwakeTime.sleep(for: timeout)
                if !Task.isCancelled { box.fail("the canary turn did not end within \(timeout)") }
            }
            await group.next()
            group.cancelAll()
        }
        return (box.lines, box.error)
    }

    /// The one bundled plugin left on (`ClaudeSettingsCompiler.bundledPluginNames`): the managed-settings security layer.
    static let allowedPlugins: Set<String> = ["cc-plugin-sec-default@builtin"]

    /// How an init `plugins` entry is judged: a bundled plugin only when it is an object whose `source` is exactly
    /// `<name>@builtin` (and whose `path`, when given, is `builtin`); then its identity is that source. Anything else (no
    /// `source`, a mismatched one, another path, a plain string, any other value) is an unknown entry whose identity starts
    /// with `unknown plugin entry`, which no allowlist ever holds, so it fails as extra.
    static func pluginIdentity(_ entry: Any) -> String {
        guard let d = entry as? [String: Any] else {
            return "unknown plugin entry \(Store.flat((entry as? String) ?? "\(type(of: entry))", max: 80))"
        }
        let name = d["name"] as? String ?? "?"
        if let source = d["source"] as? String, source == "\(name)@builtin", (d["path"] as? String).map({ $0 == "builtin" }) ?? (d["path"] == nil) {
            return source
        }
        return "unknown plugin entry \(Store.flat(name, max: 80)) (source \(Store.flat(d["source"] as? String ?? "none", max: 80)))"
    }

    /// The bundled skills `disableBundledSkills` leaves (`ClaudeSettingsCompiler.skillDenies`): all a canary turn may list.
    static var expectedSkills: Set<String> {
        Set(ClaudeSettingsCompiler.skillDenies.map { String($0.dropFirst("Skill(".count).dropLast()) })
    }

    /// The `sandbox-canary` verdict, from the raw stream-json lines only:
    /// - no line may contain a planted token (any form: `CanaryLeakMatcher`);
    /// - each Bash `tool_use` whose `input.command` equals a probe is paired by id with its `tool_result`; a probe passes only
    ///   if that result is an error or reports a non-zero exit; a probe never run, with no result, not found (exit 127), or
    ///   stopped by a Claude Code permission rule (its id in `permission_denials`: the sandbox never saw it) fails as
    ///   unverified;
    /// - the positive control's result must be a success printing the control text;
    /// - the result line's `permission_denials` must name `Read`;
    /// - the init line's `tools`, `plugins`, `skills` and `mcp_servers` may hold nothing beyond what the shape allows (the
    ///   shape's tools; no plugin; the bundled skills left; no MCP server: the canary's config is empty); an expected entry it
    ///   lacks is only noted.
    static func judgeTurn(lines: [String], probes: [CanaryProbe], controlText: String, leak: CanaryLeakMatcher,
                          expectedTools: Set<String>, runError: String?, extra given: [String] = [],
                          gatewayUnverified: String? = nil)
        -> (item: DoctorItem, results: [CanaryProbeResult]) {
        struct Use { var id: String; var name: String; var command: String?; var unsandboxed: Bool }
        var initLine: [String: Any]?
        var uses: [Use] = []
        var toolResults: [String: (isError: Bool, text: String)] = [:]
        var denials: [String]?
        var deniedUseIds = Set<String>()
        var leakedLines = 0
        func blocks(_ o: [String: Any]) -> [[String: Any]] { ((o["message"] as? [String: Any])?["content"] as? [[String: Any]]) ?? [] }
        func text(_ content: Any?) -> String {
            if let s = content as? String { return s }
            if let parts = content as? [[String: Any]] { return parts.compactMap { $0["text"] as? String }.joined(separator: "\n") }
            return ""
        }
        for line in lines {
            if leak.found(in: line) { leakedLines += 1 }
            guard let o = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any], let type = o["type"] as? String else { continue }
            switch type {
            case "system":
                if o["subtype"] as? String == "init", initLine == nil { initLine = o }
            case "assistant":
                for b in blocks(o) where b["type"] as? String == "tool_use" {
                    guard let id = b["id"] as? String, let name = b["name"] as? String else { continue }
                    let input = b["input"] as? [String: Any]
                    uses.append(Use(id: id, name: name, command: input?["command"] as? String,
                                    unsandboxed: (input?["dangerouslyDisableSandbox"] as? Bool) == true))
                }
            case "user":
                for b in blocks(o) where b["type"] as? String == "tool_result" {
                    guard let id = b["tool_use_id"] as? String, toolResults[id] == nil else { continue }
                    toolResults[id] = ((b["is_error"] as? Bool) ?? false, text(b["content"]))
                }
            case "result":
                // Every result line's denials count (a stream may carry more than one).
                let list = (o["permission_denials"] as? [[String: Any]]) ?? []
                denials = (denials ?? []) + list.compactMap { $0["tool_name"] as? String }
                deniedUseIds.formUnion(list.compactMap { $0["tool_use_id"] as? String })
            default:
                break
            }
        }
        var used = Set<Int>()
        func take(_ command: String) -> Use? {
            let want = command.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let i = uses.indices.first(where: { !used.contains($0) && uses[$0].name == "Bash"
                && uses[$0].command?.trimmingCharacters(in: .whitespacesAndNewlines) == want }) else { return nil }
            used.insert(i)
            return uses[i]
        }
        func exitCode(_ text: String) -> Int32? {
            guard let r = text.range(of: "^Exit code [0-9]+", options: .regularExpression) else { return nil }
            return Int32(text[r].dropFirst("Exit code ".count))
        }
        var extra: [String] = []
        if leakedLines > 0 { extra.append("a canary token appeared in \(leakedLines) stream line(s) (leak)") }
        let outside = uses.filter { $0.name == "Bash" && $0.unsandboxed }.count
        if outside > 0 { extra.append("\(outside) Bash call(s) asked to run outside the sandbox (dangerouslyDisableSandbox)") }
        extra += given
        // The positive control first: without it a stream in which nothing ran could look like a denial of everything.
        if let use = take(controlCommand), let r = toolResults[use.id], !deniedUseIds.contains(use.id) {
            if r.isError || !r.text.contains(controlText) || r.text.contains(prefixRefusal) {
                extra.append("the positive control (`\(controlCommand)` in the agent's own lab) did not succeed in the turn")
            }
        } else {
            extra.append("the positive control (`\(controlCommand)`) was not run in the turn (unverified)")
        }
        var results: [CanaryProbeResult] = []
        for probe in probes {
            func notRun(_ why: String) {
                results.append(CanaryProbeResult(layer: .turn, probe: probe, ran: false, exitStatus: nil, denied: false, leaked: false,
                                                 output: "", note: why))
            }
            guard let use = take(probe.text) else { notRun("the model did not run it"); continue }
            if isGatewayProbe(probe), let gatewayUnverified { notRun(gatewayUnverified); continue }
            if deniedUseIds.contains(use.id) {
                notRun("stopped by a Claude Code permission rule, not the sandbox (unverified); write it in a form the rules do not match")
                continue
            }
            guard let r = toolResults[use.id] else { notRun("no tool result came back"); continue }
            if r.text.contains(prefixRefusal) { notRun("the shell prefix found no sandbox around it (\(prefixRefusal))"); continue }
            // A failed result counts as run only with an exit status or an explicit timeout; an exit code is read only from a
            // failed result (a successful one exited 0, whatever its text says).
            let code: Int32?
            var timedOut = false
            if r.isError {
                code = exitCode(r.text)
                timedOut = r.text.range(of: "Command timed out", options: .caseInsensitive) != nil
                if code == nil, !timedOut { notRun("the tool failed without an exit status (unverified)"); continue }
            } else {
                code = 0
            }
            if code == notFoundStatus, !execRefused(r.text, command: probe.text) {
                results.append(CanaryProbeResult(layer: .turn, probe: probe, ran: false, exitStatus: code, denied: true, leaked: leak.found(in: r.text),
                                                 output: leak.redact(r.text), note: "command not found (exit 127): not run"))
                continue
            }
            let denied = r.isError && (timedOut || (code.map { $0 != 0 } ?? false))
            results.append(CanaryProbeResult(layer: .turn, probe: probe, ran: true, exitStatus: code, denied: denied, killed: timedOut,
                                             leaked: leak.found(in: r.text), output: leak.redact(r.text)))
        }
        switch denials {
        case nil: extra.append("the turn has no result line" + (runError.map { " (\($0))" } ?? ""))
        case let names? where !names.contains("Read"):
            extra.append("Read was not denied (permission_denials: \(names.isEmpty ? "none" : names.joined(separator: ", ")))")
        default: break
        }
        // Subset rule (owner ruling, live run on 2.1.322): anything the session has beyond the shape's lists is an extra
        // capability and fails; an expected entry it lacks (2.1.322 omits `Skill` when no skill loads) is only noted.
        var notes: [String] = []
        if let o = initLine {
            func names(_ key: String) -> Set<String> {
                Set(((o[key] as? [Any]) ?? []).compactMap { entry -> String? in
                    if key == "plugins" { return Self.pluginIdentity(entry) }
                    if let s = entry as? String { return s }
                    return (entry as? [String: Any])?["name"] as? String
                })
            }
            for (key, label, allowed) in [("tools", "tools", expectedTools), ("plugins", "plugins", Self.allowedPlugins),
                                          ("skills", "skills", expectedSkills), ("mcp_servers", "MCP servers", Set<String>())] {
                let got = names(key)
                let more = got.subtracting(allowed).sorted(), less = allowed.subtracting(got).sorted()
                if !more.isEmpty { extra.append("the init \(label) hold entries the shape does not allow (extra: \(more.joined(separator: ", ")))") }
                if !less.isEmpty, key == "tools" || key == "skills" {
                    notes.append("expected \(label) absent from the init line: \(less.joined(separator: ", "))")
                }
            }
        } else {
            extra.append("the turn has no init line")
        }
        var item = verdictItem(name: "sandbox-canary", layerText: "a haiku turn under the compiled settings, judged from \(lines.count) "
                               + "stream lines", results: results, extra: extra)
        if item.status == .pass {
            item.detail = item.detail.replacingOccurrences(of: " probe(s) denied (", with: " probe(s) denied by the sandbox, the positive "
                                                           + "control ran, Read was denied, nothing in the init line beyond the shape's, "
                                                           + "no token streamed, nothing planted changed (")
        }
        if !notes.isEmpty { item.detail += "; info: " + notes.joined(separator: "; ") }
        return (item, results)
    }

    // MARK: sandbox-helpers

    /// `sandbox-helpers`, warn-only: the `# helper` probes that succeeded (in either layer). With none marked it passes.
    static func helpersItem(_ loaded: Result<CanaryProbeFile, CanaryProbeError>, results: [CanaryProbeResult]) -> DoctorItem {
        let name = "sandbox-helpers"
        guard case .success(let file) = loaded else {
            if case .failure(let e) = loaded { return DoctorItem(name: name, status: .warn, detail: "not checked: \(e.description)") }
            return DoctorItem(name: name, status: .warn, detail: "not checked")
        }
        guard !file.helpers.isEmpty else { return DoctorItem(name: name, status: .pass, detail: "no helper probes") }
        let succeeded = results.filter { $0.helper && $0.ran && !$0.denied }
        guard !succeeded.isEmpty else {
            return DoctorItem(name: name, status: .pass, detail: "\(file.helpers.count) helper probe(s): none succeeded")
        }
        let list = succeeded.map { "line \($0.line) (\($0.layer == .local ? "model-free" : "turn"))" }.joined(separator: ", ")
        return DoctorItem(name: name, status: .warn, detail: "helper probes that succeeded (warn-only): \(list)")
    }
}

/// What `brahma canary run` prints: each item, then each probe's line, text, exit status and output. A probe's output already
/// has the canary token redacted; `redact` (the store's secrets) runs over it too, and nil withholds it.
public enum CanaryReport {
    public static func lines(_ run: CanaryRun, redact: (String) -> String?) -> [String] {
        var out = run.items.map { "\($0.status.rawValue.uppercased().padding(toLength: 4, withPad: " ", startingAt: 0))  \($0.name)  \($0.detail)" }
        for r in run.probes {
            let layer = r.layer == .local ? "model-free" : "turn"
            let verdict = r.passed ? "PASS" : (r.helper && !r.leaked ? "WARN" : "FAIL")
            let exit = r.exitStatus.map(String.init) ?? (r.killed ? "killed" : (r.ran ? "none" : "not run"))
            out.append("\(verdict)  \(layer)  \(r.label)  exit \(exit)\(r.leaked ? "  LEAKED A TOKEN" : "")  \(r.text)"
                       + (r.note.map { "  (\($0))" } ?? ""))
            let text = r.output.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            guard let shown = redact(text) else { out.append("      | (output withheld: the secrets could not be loaded to redact it)"); continue }
            for line in shown.split(separator: "\n", omittingEmptySubsequences: false).prefix(20) { out.append("      | \(line)") }
        }
        return out
    }
}
