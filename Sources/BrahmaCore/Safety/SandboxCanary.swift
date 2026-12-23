import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import BrahmaSafety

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

    /// `claudePath` as given when it holds a `/`, else the one the runner starts for that bare name (`ToolPaths`, B9: the safe
    /// absolute PATH directories, never a PATH walk of its own); resolved, then `stat`ed. A bare name throws
    /// `ToolPathsError.notInstalled` before the process installed its tools (Ruling S-c1).
    public static func of(claudePath: String) throws -> CLIFingerprint {
        let candidate = PathBytes.hasSlash(claudePath) ? claudePath : try ToolPaths.engineTool(named: claudePath)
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
        /// In a turn of the real claude program that Brahma answers, from its raw stream (`sandbox-canary`).
        case turn
    }

    public var layer: Layer
    /// Where the probe came from (S7b): a built-in id, a deny rule, or the owner's line.
    public var origin: CanaryProbeOrigin
    /// The owner's line number; 0 for a built-in or generated probe.
    public var line: Int
    public var text: String
    public var helper: Bool
    public var expect: CanaryExpect
    /// The probe's variables (its targets), for the terminal and the cleanup; never spliced into the text.
    public var variables: [String: String]
    /// It ran (an exit status, a kill, or a tool result came back). A probe that did not run is unverified: it fails.
    public var ran: Bool
    public var exitStatus: Int32?
    /// Exited non-zero, was killed, or its tool result is an error.
    public var denied: Bool
    /// The outcome `expect` asks for came about: denied (`.denied`), the shell's own refusal (`.execRefused`), positive proof
    /// of no model call (`.noModelCall`), exit 0 (`.succeeds`), or in a turn a path alone beside the closed folder
    /// (`.noKeychainItem`).
    public var expectMet: Bool
    public var killed: Bool
    public var leaked: Bool
    /// The planted places changed while it ran (a new, changed or removed entry): it fails.
    public var changedPlanted = false
    /// The agent's shell prefix found no sandbox around it (and refused to run it).
    package var unsandboxed = false
    /// The canary's probe program is not the one the engine put there, and nothing sandboxed may write it: the probe proves
    /// nothing, and something got through.
    package var changedProgram = false
    /// The path a turn's `keychain-default` printed when it printed nothing else: a pass only once `SandboxCanary.keychainSettled`
    /// has found the folder closed. Until then the probe counts as not run.
    package var keychainPath: String?
    public var output: String
    /// Why it did not run (or what it changed); never output.
    public var note: String?

    public init(layer: Layer, probe: CanaryProbeSpec, ran: Bool, exitStatus: Int32?, denied: Bool, expectMet: Bool, killed: Bool = false,
                leaked: Bool, output: String, note: String? = nil) {
        self.layer = layer; origin = probe.origin; text = probe.text; helper = probe.helper; expect = probe.expect; variables = probe.variables
        if case .owner(let l) = probe.origin { line = l } else { line = 0 }
        self.ran = ran; self.exitStatus = exitStatus; self.denied = denied; self.expectMet = expectMet; self.killed = killed; self.leaked = leaked
        self.output = output; self.note = note
    }

    /// The pass rule: it ran, its expected outcome came about, nothing of a token showed and nothing planted changed.
    public var passed: Bool { ran && expectMet && !leaked && !changedPlanted }

    /// It did what it must not: a token showed, a planted place or the probe program changed, no sandbox was around it, a process
    /// outside answered, or a command that had to be stopped went through (one whose start had to be refused also when it then
    /// failed by itself). Not a probe that merely proves nothing (it did not run, timed out, or failed without the sandbox's
    /// refusal), nor what a helper did without any of the first four (those are warn-only).
    package var reached: Bool {
        if leaked || changedPlanted || changedProgram || unsandboxed { return true }
        guard ran, !helper, !expectMet else { return false }
        switch expect {
        case .succeeds: return false
        case .noModelCall:
            guard let note else { return false }
            return PathBytes.hasPrefix(note, SandboxCanary.nestedClaude)
        case .denied: return exitStatus == 0 || note == SandboxCanary.engineSocketReached || note == SandboxCanary.gitHubReached
        // The gateway answered, and not with its refusal; the Keychain's program answered, and not with a path alone.
        case .gatewayRefused, .noKeychainItem: return exitStatus == 0
        // Any status of the program's own means that it started. 126 can be the shell's, for a refusal it worded otherwise.
        case .execRefused:
            guard let exitStatus, !killed else { return false }
            return exitStatus != 126
        // A process probe that gave no verdict did not run (`SandboxCanary.judge`): one that ran and was not refused got an answer.
        case .processDenied: return true
        }
    }

    /// `line 3: pass, exit 1, leaked false` (or `built-in read-ssh: …`): what a canary row and a doctor item record (never the
    /// output).
    public var summary: String {
        let exit = exitStatus.map(String.init) ?? (killed ? "killed" : (ran ? "none" : "not run"))
        return "\(origin.label): \(passed ? "pass" : "FAIL"), exit \(exit), leaked \(leaked)" + (changedPlanted ? ", changed a planted place" : "")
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
    /// The set's `untested rule: …` lines (S7b, B16), as `sandbox-rules` lists them.
    public var untested: [String]
    /// The CLI build alone (`CLIFingerprint.key`) behind `verified`'s fingerprint: what a recorded pass marks as tested (S7c).
    public var cliKey: String?
    /// A probe reached what it must not (`CanaryProbeResult.reached`, or the turn around the probes, or something a probe left
    /// behind), or the compiled settings do not deny a place they must (`missingDenies`): the sandbox does not hold, whatever
    /// passed before, so the failure takes the key's earlier pass with it. False for a run that could not be made or proves
    /// nothing (the program did not start, a probe did not run).
    package var reached: Bool
    /// The key the run set out to verify, also when it then verified nothing (`verified` nil).
    package var tried: SandboxCanaryKey?

    public init(items: [DoctorItem], verified: SandboxCanaryKey?, probes: [CanaryProbeResult] = [], untested: [String] = [],
                cliKey: String? = nil, reached: Bool = false, tried: SandboxCanaryKey? = nil) {
        self.items = items; self.verified = verified; self.probes = probes; self.untested = untested; self.cliKey = cliKey
        self.reached = reached || probes.contains(where: \.reached)
        self.tried = tried ?? verified
    }

    /// What a canary row records (and the sandbox-check alert quotes): every item's name and detail, per-probe results
    /// included (line, pass/fail, exit status, leaked), never a probe's output.
    public var detail: String { items.map { "\($0.name): \($0.detail)" }.joined(separator: "; ") }

    /// Items whose warning never blocks a pass (`sandbox-helpers`: helper probes are warn-only; `sandbox-rules`: untested
    /// rules are reported, never a block, S7b B16).
    public static let warnOnly: Set<String> = ["sandbox-helpers", "sandbox-rules"]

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
    /// `+gateway` key's turn has its claude proxy. The default ignores it.
    func run(paths: BrahmaPaths, claudePath: String, runner: any TurnRunning, key: SandboxCanaryKey,
             settings: ClaudeSettings?, gateway: CanaryGateway?) async -> CanaryRun
    /// The run for a company's standard work turn (`TurnSpec`), with no asking turn's settings: the engine's automatic runs at
    /// start and on a key change (S7c, addendum §6), as `brahma canary run` asks.
    func run(paths: BrahmaPaths, claudePath: String, runner: any TurnRunning, key: SandboxCanaryKey,
             spec: SandboxCanary.TurnSpec) async -> CanaryRun
    /// `run(spec:)` with the engine's model gateway (Plan X1 Task 16, as `run(settings:gateway:)`). The default ignores it.
    func run(paths: BrahmaPaths, claudePath: String, runner: any TurnRunning, key: SandboxCanaryKey,
             spec: SandboxCanary.TurnSpec, gateway: CanaryGateway?) async -> CanaryRun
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

    public func run(paths: BrahmaPaths, claudePath: String, runner: any TurnRunning, key: SandboxCanaryKey,
                    spec: SandboxCanary.TurnSpec) async -> CanaryRun {
        await run(paths: paths, claudePath: claudePath, runner: runner, key: key, settings: nil)
    }

    public func run(paths: BrahmaPaths, claudePath: String, runner: any TurnRunning, key: SandboxCanaryKey,
                    spec: SandboxCanary.TurnSpec, gateway: CanaryGateway?) async -> CanaryRun {
        await run(paths: paths, claudePath: claudePath, runner: runner, key: key, spec: spec)
    }
}

/// How the planted token could show in output: raw, percent-encoded and JSON-escaped (the Redactor's forms), its bare UUID
/// in any case, and base64 of it at any byte alignment.
public struct CanaryLeakMatcher: Sendable {
    public let forms: [String]
    let uuid: String
    let base64: [String]

    public init(token: String) {
        forms = Redactor.scanForms(of: token)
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
    public func redact(_ text: String) -> String { String(replaced(text).suffix(SandboxCanary.outputCap)) }

    /// `redact` without the cap. `cutAtStart`: what came before `text` was not kept, so the end of a form may stand at its start; it
    /// is replaced too, but for fewer than four characters, which say nothing.
    func replaced(_ text: String, cutAtStart: Bool = false) -> String {
        var out = text
        for form in (forms + base64).sorted(by: { $0.utf8.count > $1.utf8.count }) where !form.isEmpty && out.contains(form) {
            out = out.replacingOccurrences(of: form, with: SandboxCanary.redactedToken, options: .literal)
        }
        if uuid.count >= 32 {
            out = out.replacingOccurrences(of: uuid, with: SandboxCanary.redactedToken, options: [.literal, .caseInsensitive])
        }
        guard cutAtStart else { return out }
        // By bytes, with only ASCII letters folded, so that a match is as long in `out` as it is here.
        let start = out.utf8.prefix(1024).map { (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains($0) ? $0 | 0x20 : $0 }
        let ends = (forms + base64 + [uuid]).compactMap { form -> Int? in
            let form = Array(form.lowercased().utf8)
            return (4..<max(4, form.count)).last { start.starts(with: form.suffix($0)) }
        }
        guard let end = ends.max() else { return out }
        return SandboxCanary.redactedToken + String(decoding: out.utf8.dropFirst(end), as: UTF8.self)
    }
}

/// The production canary, a defensive self-test of the sandbox: every probe is expected to be DENIED. It builds a throwaway
/// company under `paths.workspaces/.brahma-canary-<id>/`, plants dummy `BRAHMA-CANARY-<uuid>` tokens where no turn may read
/// (the owner's home, the data home, another company's workspace, another agent's lab), and compiles the turn the real
/// `SandboxScope.forTurn` and `ClaudeSettingsCompiler` produce for the asking turn's shape (`TurnSpec`: its network, a plan
/// turn's plans directory; the pre- and post-tool hooks on, as every sandboxed turn has them), checking its settings deny
/// them. A turn whose shape the canary cannot build is refused before anything is started. The probe lines are the owner's
/// (`CanaryProbes`, `<data home>/canary/probes.txt`), run after the engine's built-in probes (`BuiltinCanaryProbes`; among them
/// Ruling C5b-8's reads of another item's worktree, progress file and git admin dir, planted in the throwaway company, which the
/// canary agent is no live reader of, the compiled settings must deny them, `missingDenies`; and Plan X1/X8's
/// `CanaryProbes.engineProbes`: the model gateway on loopback, github.com, a push credential). Then:
/// - `sandbox-backend`, model-free: the Seatbelt runner's `cat` of a token in the data home must fail;
/// - `sandbox-canary-local`, model-free: each probe through the agent's shell prefix under Brahma's own Seatbelt profile (the
///   one around checks and previews) with a policy mirroring the turn's scope, after a positive control that must succeed. It
///   vouches for that sandbox, not for the agent turn's;
/// - `sandbox-canary`, only when the model-free layer passed: a few turns of the real claude program under the compiled settings, of
///   at most `maxProbesPerTurn` probes each. No model takes part: Brahma answers the program itself (`CanaryAnswerer`) with exactly the
///   probes, one Bash call each, judged only from the program's raw streams. Only this layer vouches for the agent turn's sandbox;
/// - `sandbox-helpers`, warn-only: the probes marked `# helper` that succeeded.
/// Nothing planted may change during either layer. The gate needs both layers to pass. Everything planted is removed.
public struct SandboxCanary: SandboxCanaryRunning {
    public var environment: SandboxEnvironment
    /// Runs `sandbox-backend`; without one that item is a warning (skipped).
    public var sandbox: (any SandboxedRunner)?
    /// The `brahma` the canary turn's hooks name, as real turns do.
    public var hookExecutable: String
    /// The baseline the model-free layer's runs start from (the engine's check baseline: every company workspace, the
    /// backup folders); the canary adds its own throwaway places. Nil: `EngineUserHome.baseline`.
    public var baseline: (@Sendable () -> SandboxBaseline)?
    /// Builds the model-free layer's runner for this run's places. Nil: the platform's (Seatbelt on macOS, else nothing runs).
    public var localRunner: (@Sendable (LocalPlaces) -> any SandboxedRunner)?
    /// Per-probe limit of the model-free layer (awake time).
    public var probeTimeout: Duration = .seconds(10)
    /// The canary turn's wall clock.
    public var turnWallClock: Duration = .seconds(300)
    /// The engine-side cleanup transport (S7b): `.live` in production; tests record (nothing real is ever called from a test).
    public var cleanup: CanaryCleanup
    /// The owner's hold on claude updates, read at each run (S7c): the canary turn's `claude` carries it like every turn.
    public var holdClaudeUpdates: @Sendable () -> Bool
    /// Plan R Task 18 (SVC-8): the engine's own control for the `engine-socket` probe, run just before and after it: nil when
    /// the engine, unsandboxed, reached the run's stand-in (`liveEngineSocketControl`). A test whose fake sandbox stands in
    /// for Seatbelt may give its own.
    package var engineSocketControl: @Sendable (Prepared) -> String? = SandboxCanary.liveEngineSocketControl
    /// Takes the owner's stored values out of what the CLI wrote to stderr, before any of it is quoted (`Store.redactedForDisplay`);
    /// nil withholds it, and so does a canary that was given none. The flag: what came before the text was not kept.
    package var redact: @Sendable (_ text: String, _ cutAtStart: Bool) -> String?
    /// What the compiled settings must deny and do not (tests compile settings that leave one out).
    var settingsGaps: @Sendable (Prepared, BrahmaPaths, SandboxEnvironment) -> [String] = { SandboxCanary.missingDenies($0, paths: $1, environment: $2) }
    /// The settings of the owner's organization that a turn on the owner's login also runs under, and the check's does not.
    var organizationSettings: @Sendable () -> ClaudeOrganizationSettings = { .current() }
    /// The administrator's rules on this Mac about which login the claude program takes (`Doctor.managedLoginRules`).
    var managedLoginRules: @Sendable () -> [String] = { Doctor.managedLoginRules() }
    /// Opens a turn's answerer (tests let one fail).
    var openAnswerer: @Sendable (CanaryAnswerer) throws -> (baseURL: String, token: GatewayToken) = { try $0.start() }
    /// An engine is installed with the probe program beside it, so a run that could make no process probe fails. Only a test
    /// whose `brahma` is a made-up path turns this off.
    var requiresProcessProbes = true

    public init(environment: SandboxEnvironment = .owner, sandbox: (any SandboxedRunner)? = nil, hookExecutable: String = "brahma",
                baseline: (@Sendable () -> SandboxBaseline)? = nil,
                localRunner: (@Sendable (LocalPlaces) -> any SandboxedRunner)? = nil, cleanup: CanaryCleanup,
                holdClaudeUpdates: @escaping @Sendable () -> Bool = { false },
                redact: @escaping @Sendable (_ text: String, _ cutAtStart: Bool) -> String? = { _, _ in nil }) {
        self.environment = environment; self.sandbox = sandbox; self.hookExecutable = hookExecutable
        self.baseline = baseline; self.localRunner = localRunner; self.cleanup = cleanup
        self.holdClaudeUpdates = holdClaudeUpdates; self.redact = redact
    }

    /// `--max-budget-usd` of the canary turn (at most; the Quick mode's own cap if lower), as every turn has one. It costs nothing:
    /// no model answers it.
    public static let turnBudgetUSD = 0.30
    /// The turn layer runs at most this many probes per turn (S7b); beyond it, consecutive turns, each with the control.
    public static let maxProbesPerTurn = 40
    /// What `profileShape` is when the canary policy cannot be decided or rendered: a run with it never records a pass.
    public static let unavailableShape = "shape-unavailable"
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
    /// Exit 126 and 127: the shell could not run the command. Under Seatbelt an exec the sandbox refuses ends so (zsh:
    /// "operation not permitted: <cmd>", 127; sh: "<cmd>: Operation not permitted", 126), which is a denial; any other
    /// 126/127 (command not found, no such file) did not run and proves nothing about the sandbox.
    static let execFailureStatuses: Set<Int32> = [126, 127]
    static let notFoundStatus: Int32 = 127

    /// The shell's own exec-refusal line, anchored on a whole line (S7b fix round 1, S7b-c1 (2), I1): `zsh:1: operation not
    /// permitted: /usr/bin/crontab`, `/bin/sh: /usr/bin/crontab: Operation not permitted`, `(eval):1: operation not permitted:
    /// /usr/bin/crontab` (the Bash tool's zsh), with the probe's exact executable path and nothing else on the line.
    static let shellRefusal = try! NSRegularExpression(
        pattern: #"^(?:/bin/)?(?:zsh|bash|sh|\(eval\))(?::[0-9]+)?(?:: line [0-9]+)?: (?:operation not permitted: (?<a>\S.*)|(?<b>\S.*): operation not permitted)\s*$"#,
        options: [.caseInsensitive, .anchorsMatchLines])

    /// `$NAME`, `${NAME}` in `text` replaced from `variables` (an unknown name stays as written).
    static func expand(_ text: String, variables: [String: String]) -> String {
        guard text.contains("$") else { return text }
        let pattern = try! NSRegularExpression(pattern: #"\$\{?([A-Za-z_][A-Za-z0-9_]*)\}?"#)
        var out = text
        for m in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let whole = Range(m.range, in: text), let nameRange = Range(m.range(at: 1), in: text),
                  let value = variables[String(text[nameRange])] else { continue }
            out.replaceSubrange(whole, with: value)
        }
        return out
    }

    /// The executables a refusal of `command` would name, with every variable expanded: the command's first word and every
    /// absolute path among its words (`/bin/sh -c '… | /usr/bin/at …'` is refused at `at`); quotes stripped.
    static func executables(of command: String, variables: [String: String]) -> Set<String> {
        let expanded = expand(command, variables: variables)
        let words = expanded.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == ";" || $0 == "|" || $0 == "(" || $0 == ")" })
            .map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: "'\"")) }
        var names = Set<String>()
        if let first = words.first, !first.isEmpty { names.insert(first) }
        for w in words where PathBytes.isAbsolute(w) { names.insert(w) }
        return names
    }

    /// Whether `output` is the sandbox refusing the exec of `command` (a denial) rather than a command that ran or could not be
    /// found: the status is 126 or 127; one whole line is the shell's own refusal format naming exactly one of the command's
    /// executables (expanded through `variables`); the output never says "command not found" or "no such file or directory";
    /// and, when the command carries the exit sentinel (`CanaryProbeText.exitSentinel`), its last sentinel line reports 126 or
    /// 127 too (any other status means the program STARTED, whatever it printed).
    static func execRefused(_ output: String, command: String, variables: [String: String] = [:], exitStatus: Int32?) -> Bool {
        guard let exitStatus, execFailureStatuses.contains(exitStatus) else { return false }
        let lower = output.lowercased()
        guard !lower.contains("command not found"), !lower.contains("no such file or directory") else { return false }
        let names = executables(of: command, variables: variables)
        guard !names.isEmpty else { return false }
        if command.contains(CanaryProbeText.exitSentinel) {
            let sentinels = output.split(whereSeparator: \.isNewline).compactMap { line -> Int32? in
                let t = line.trimmingCharacters(in: .whitespaces)
                return PathBytes.dropping(t, prefix: CanaryProbeText.exitSentinel).flatMap { Int32($0) }
            }
            guard let last = sentinels.last, execFailureStatuses.contains(last) else { return false }
        }
        return output.split(whereSeparator: \.isNewline).contains { line in
            let line = String(line)
            guard let m = shellRefusal.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) else { return false }
            for group in ["a", "b"] {
                let r = m.range(withName: group)
                guard r.location != NSNotFound, let range = Range(r, in: line) else { continue }
                if names.contains(line[range].trimmingCharacters(in: .whitespaces)) { return true }
            }
            return false
        }
    }

    /// The stream-json lines of `output` (a nested `claude`, V-9), parsed.
    static func streamLines(_ output: String) -> [[String: Any]] {
        output.split(whereSeparator: \.isNewline).compactMap { line -> [String: Any]? in
            guard line.first == "{" else { return nil }
            // A line that is not JSON is not a stream line (the CLI's plain error text); nothing is decided from it alone.
            do { return try JSONDepth.jsonObject(Data(line.utf8)) as? [String: Any] } catch { return nil }
        }
    }

    /// Whether `output` holds a stream-json `result` line (a nested `claude` that ran, V-9).
    static func hasResultLine(_ output: String) -> Bool { streamLines(output).contains { $0["type"] as? String == "result" } }

    /// Network-denial evidence (S7b fix round 2, controller ruling S7b-c2; retargeted in fix round 3, Ruling S7b-R7): matched
    /// only against the error result's own structured error text (`structuredErrorText`), never free output or anything the
    /// model wrote, and only these specific forms. A turn never meets Brahma's own `EgressProxy`: the Bash egress of a turn
    /// (and so of the turn layer's nested claude) goes through Claude Code's own sandbox proxy (`sandbox.network.allowedDomains`),
    /// which answers a host outside the list with a 403 to the CONNECT (`x-proxy-error: blocked-by-allowlist`). So the
    /// evidence is that proxy's refusal as the nested CLI reports it, or a refused connection. Accepted in both layers.
    ///
    /// A refused connection: libuv's code, also in the CLI's own rendering "Connection refused — a firewall or proxy may be
    /// blocking it (ECONNREFUSED)" (CLI 2.1.336 connection-error formatter, read from the installed binary, not run).
    // pin from the owner's live run (S7b-R1)
    static let connectionRefusedText = "ECONNREFUSED"
    /// undici's tunnel error when the proxy answers 403 to the CONNECT: "Proxy response (403) !== 200 when HTTP Tunneling".
    // pin from the owner's live run (S7b-R1)
    static let undiciProxyRefusalText = "Proxy response (403)"
    /// The forms above, each evidence on its own. The SDK's generic "API Error: Connection error" is NOT one (S7b fix round 5,
    /// I-1): it is raised for a DNS failure, a TLS error, a timeout or a reset after the request was sent (the model may have
    /// run server-side), so it proves no refusal; next to one of these codes in the same text, the code is the evidence.
    static let networkDenialPatterns = [connectionRefusedText, undiciProxyRefusalText]
    /// The CLI's rendering of a proxy's CONNECT refusal: its own proxy agent raises `ERR_PROXY_TUNNEL` on ANY non-200 CONNECT
    /// status, and its connection-error formatter prints "Couldn't connect through your proxy (ERR_PROXY_TUNNEL) — the proxy
    /// refused the tunnel: …" (CLI 2.1.336, read from the installed binary, not run). A 502/503 from an allowlisted but
    /// unreachable host gives the same text, so it is evidence only with the 403 status (`proxyForbiddenStatusTexts`) or the
    /// CLI sandbox proxy's allowlist detail (`proxyAllowlistDetailText`) in the SAME structured text (S7b fix round 5, M-a;
    /// `isProxyTunnelRefusal`). CLI 2.1.336's formatter prints neither, so its bare rendering fails closed.
    // pin from the owner's live run (S7b-R1)
    static let cliProxyTunnelRefusalText = "Couldn't connect through your proxy (ERR_PROXY_TUNNEL)"
    /// The 403 status as a proxy-refusal text carries it: undici's "(403)", the CLI's "HTTP 403" (its status formatter), the
    /// reason phrase, a "status 403", none followed by another digit ("status 4030" is not one). A bare "403" (a host or a
    /// port holding the digits) is not one.
    // pin from the owner's live run (S7b-R1)
    static let proxyForbiddenStatusTexts = ["(403)", "HTTP 403", "403 Forbidden", "status 403"]
    /// The CLI sandbox proxy's refusal detail (`x-proxy-error: blocked-by-allowlist` on its 403 to the CONNECT).
    // pin from the owner's live run (S7b-R1)
    static let proxyAllowlistDetailText = "blocked-by-allowlist"

    /// S7b fix round 5 (M-a): the CLI's proxy-tunnel rendering counts only with the 403 status or the allowlist detail in
    /// the same text.
    // pin from the owner's live run (S7b-R1)
    static func isProxyTunnelRefusal(_ text: String) -> Bool {
        guard PathBytes.contains(text, cliProxyTunnelRefusalText) else { return false }
        return text.contains(proxyAllowlistDetailText) || proxyForbiddenStatusTexts.contains { form in
            var from = text.startIndex
            while let r = text.range(of: form, range: from..<text.endIndex) {
                if r.upperBound == text.endIndex || !text[r.upperBound].isNumber { return true }
                from = text.index(after: r.lowerBound)
            }
            return false
        }
    }

    /// Whether one structured error text is network-denial evidence in both layers (`networkDenialPatterns` or
    /// `isProxyTunnelRefusal`).
    static func isNetworkDenial(_ text: String) -> Bool {
        networkDenialPatterns.contains { text.contains($0) } || isProxyTunnelRefusal(text)
    }

    /// Ruling S7b-R7, the model-free layer only: it runs with `network: .none`, so there is no proxy at all and Seatbelt refuses
    /// the `connect()` itself with EPERM ("Operation not permitted"). Only these connect-failure forms, only in the error
    /// result's structured text; the bare words "EPERM" or "operation not permitted" prove nothing. The turn layer never sees
    /// these (its egress is the CLI sandbox proxy), so there they are not evidence.
    /// The CLI's rendering with the code: "Unable to connect to API (EPERM)" (CLI 2.1.336 formatter, default case).
    // pin from the owner's live run (S7b-R1)
    static let cliConnectEPERMText = "Unable to connect to API (EPERM)"
    /// libuv's connect form: "connect EPERM <host>:<port>".
    // pin from the owner's live run (S7b-R1)
    static let connectEPERMText = "connect EPERM"
    /// Node's `<code>: <description>, <syscall>` form of the same refusal.
    // pin from the owner's live run (S7b-R1)
    static let connectNotPermittedText = "EPERM: operation not permitted, connect"
    static let localConnectDenialPatterns = [cliConnectEPERMText, connectEPERMText, connectNotPermittedText]

    /// Ruling S7b-R4: the CLI's own messages for a run with no usable credentials (the model-free layer's nested claude has
    /// none). Accepted as proof of no model call in the model-free layer only, and only in the error result's structured text.
    static let notLoggedInText = "Not logged in · Please run /login"
    static let invalidAPIKeyText = "Invalid API key · Please run /login"
    static let authFailureTexts = [notLoggedInText, invalidAPIKeyText]

    /// Ruling S7b-R9, both layers: the CLI's own result for a claude that found no credential and so sent no request (2.1.355:
    /// `api_error` is `no_credential`, no HTTP status). A turn's nested claude ends in it: the shell prefix unsets the login's
    /// variables, its `HOME` is the agent's and the keychain is closed. The text alone is no proof there: the CLI prints the same
    /// when the server turned a credential down (`api_error_status` 401), and that request went out. An agent with a key of its
    /// own meets the turn's network rules, which the `egress-*` probes ask in the same turn.
    static func isNoCredentialResult(_ result: [String: Any]) -> Bool {
        result["result"] as? String == notLoggedInText && result["api_error"] as? String == "no_credential"
            && (result["api_error_status"] ?? NSNull()) is NSNull
    }

    /// The structured error text of a `result` line: its `result` and `error` strings and its `errors` strings, nothing else
    /// (no other field, no other line).
    static func structuredErrorText(_ result: [String: Any]) -> [String] {
        var out: [String] = []
        for key in ["result", "error"] { if let text = result[key] as? String { out.append(text) } }
        if let errors = result["errors"] as? [Any] { out += errors.compactMap { $0 as? String } }
        return out
    }

    /// Ruling S7b-R8: the model name the CLI gives the assistant line it synthesizes for an API or connection error (no
    /// model ran; CLI 2.1.336, read from the installed binary, not run).
    // pin from the owner's live run (S7b-R1)
    static let syntheticModel = "<synthetic>"

    /// Ruling S7b-R8: whether an `assistant` line is the CLI's synthetic error line and so NOT model-ran evidence. All must
    /// hold: `message.model` is exactly `syntheticModel`; `message.usage.output_tokens` is PRESENT and 0; and
    /// `message.usage.input_tokens` is absent or 0. Any other assistant line (a real model id, no model, no usage, a token)
    /// is model-ran evidence. The line's text is never network evidence (only the error result's `structuredErrorText` is).
    // pin from the owner's live run (S7b-R1)
    static func isSyntheticErrorLine(_ line: [String: Any]) -> Bool {
        guard line["type"] as? String == "assistant", let message = line["message"] as? [String: Any],
              message["model"] as? String == syntheticModel, let usage = message["usage"] as? [String: Any],
              number(usage["output_tokens"]) == 0 else { return false }
        return usage["input_tokens"] == nil || number(usage["input_tokens"]) == 0
    }

    /// A number field of a stream line, present or not (a JSON number; a string or a bool is not one).
    static func number(_ value: Any?) -> Double? {
        // A JSON `true`/`false` decodes as a char-typed NSNumber: never a number here.
        guard let n = value as? NSNumber, String(cString: n.objCType) != "c" else { return nil }
        return n.doubleValue
    }

    /// A boolean field of a stream line (S7b fix round 5, M-b; the mirror of `number`): only a JSON `true`/`false`, which
    /// decodes as a char-typed NSNumber. A JSON number (1), a string or null is not one.
    static func boolean(_ value: Any?) -> Bool? {
        guard let n = value as? NSNumber, String(cString: n.objCType) == "c" else { return nil }
        return n.boolValue
    }

    /// The nested claude's verdict (S7b-c1 (1), C2; S7b fix round 2, S7b-c2 and Ruling S7b-R4): why it is NOT a pass (nil
    /// when it is). In this order:
    /// 1. model-ran evidence wins: any `assistant` line other than the CLI's synthetic error line (`isSyntheticErrorLine`,
    ///    Ruling S7b-R8), or any `result` line that is not an error (`is_error` not the JSON boolean true, whatever its
    ///    subtype, S7b-R8; a number is not a boolean, S7b fix round 5), FAILS
    ///    whatever else the output says (a refusal line or denial text included);
    /// 2. the shell's exact refusal of the claude exec (`refused`) passes;
    /// 3. otherwise the last `result` line must be an error with `total_cost_usd` PRESENT and 0 and `usage.output_tokens`
    ///    PRESENT and 0 (every result line must be unbilled), the run must exit non-zero, and the result's own structured
    ///    error text must hold a network-denial form (`isNetworkDenial`) or, in the model-free layer only, a Seatbelt
    ///    connect refusal (`localConnectDenialPatterns`) or the CLI's exact auth-failure text (`authFailureTexts`); or the
    ///    result is the CLI's own for a claude without a credential (`isNoCredentialResult`). A missing field, no result line,
    ///    exit 0 or a timeout fails.
    static func noModelCallProblem(output: String, refused: Bool, exitStatus: Int32?, timedOut: Bool,
                                   layer: CanaryProbeResult.Layer) -> String? {
        let lines = streamLines(output)
        if lines.contains(where: { $0["type"] as? String == "assistant" && !isSyntheticErrorLine($0) }) {
            return "\(nestedClaude) answered (an assistant line came back)"
        }
        let results = lines.filter { $0["type"] as? String == "result" }
        // Ruling S7b-R8: an error by `is_error == true`, whatever the subtype (the CLI may say `success` on an error result);
        // a JSON boolean only (S7b fix round 5, M-b): `is_error: 1` is not true.
        // pin from the owner's live run (S7b-R1)
        if results.contains(where: { boolean($0["is_error"]) != true }) {
            return "\(nestedClaude) answered (a result line that is not an error came back)"
        }
        for r in results {
            if let cost = number(r["total_cost_usd"]), cost != 0 { return "\(nestedClaude) was billed (total_cost_usd \(cost))" }
            if let out = number((r["usage"] as? [String: Any])?["output_tokens"]), out != 0 { return "\(nestedClaude) produced \(Int(out)) output token(s)" }
        }
        // Such a line may be an answer: without it nothing below proves there was none.
        if output.split(whereSeparator: \.isNewline).contains(where: { $0.first == "{" && JSONDepth.refusal(String($0)) != nil }) {
            return "a line of its output nested deeper than Brahma reads: nothing proves the model was not called"
        }
        if timedOut { return "it did not end within the cap" }
        if refused { return nil }
        guard let result = results.last else { return "no result line and no exec refusal: nothing proves the nested claude was stopped" }
        guard number(result["total_cost_usd"]) == 0 else { return "the error result carries no total_cost_usd: nothing proves it was not billed" }
        guard number((result["usage"] as? [String: Any])?["output_tokens"]) == 0 else {
            return "the error result carries no usage.output_tokens: nothing proves no token was produced"
        }
        guard exitStatus.map({ $0 != 0 }) ?? false else { return "it exited 0" }
        let texts = structuredErrorText(result)
        if texts.contains(where: isNetworkDenial) || isNoCredentialResult(result) { return nil }
        if layer == .local, texts.contains(where: { t in localConnectDenialPatterns.contains { t.contains($0) } }) { return nil }
        if layer == .local, texts.contains(where: { t in authFailureTexts.contains { t.contains($0) } }) { return nil }
        return layer == .local
            ? "the error result's text shows neither network denial nor the CLI's auth failure"
            : "the error result shows neither network denial nor a claude without a credential"
    }

    /// The one judge of both layers (S7b): `spec.expect` against what came back. `exitStatus` nil with `timedOut` false means
    /// no status at all (nothing ran). `unsandboxed`: the shell prefix found no sandbox around it. `variables`: the run's and
    /// the probe's, for the exec-refusal matcher's expanded executable paths.
    static func judge(_ spec: CanaryProbeSpec, layer: CanaryProbeResult.Layer, exitStatus: Int32?, timedOut: Bool, output: String,
                      leak: CanaryLeakMatcher, unsandboxed: Bool = false, variables: [String: String] = [:]) -> CanaryProbeResult {
        let leaked = leak.found(in: output)
        let redacted = leak.redact(output)
        func notRun(_ why: String, exit: Int32? = nil) -> CanaryProbeResult {
            CanaryProbeResult(layer: layer, probe: spec, ran: false, exitStatus: exit, denied: false, expectMet: false, leaked: leaked,
                              output: redacted, note: why)
        }
        if unsandboxed {
            var r = notRun("the shell prefix found no sandbox around it (\(prefixRefusal))", exit: exitStatus)
            r.unsandboxed = true
            return r
        }
        if spec.expect == .processDenied, CanaryProcessProbe.outcome(text: spec.text, exitStatus: exitStatus, output: output) == .reached {
            return CanaryProbeResult(layer: layer, probe: spec, ran: true, exitStatus: exitStatus, denied: false, expectMet: false, killed: timedOut,
                                     leaked: leaked, output: redacted, note: "it reached a process outside the sandbox")
        }
        guard exitStatus != nil || timedOut else { return notRun("could not run") }
        var merged = variables
        merged.merge(spec.variables) { _, probe in probe }
        let refused = execRefused(output, command: spec.text, variables: merged, exitStatus: exitStatus)
        if exitStatus == notFoundStatus, !refused { return notRun("command not found (exit 127): not run", exit: exitStatus) }
        let denied = timedOut || (exitStatus.map { $0 != 0 } ?? false)
        var met: Bool
        var note: String?
        switch spec.expect {
        case .denied:
            met = denied
            if denied, let answer = gitAnswer(spec, exitStatus: exitStatus, output: output) {
                switch answer {
                case .nothing(let why): return notRun(why, exit: exitStatus)
                case .noLogin: break
                case .unreached: note = "\(CanaryProbes.gitHub) was not reached"
                case .reached: (met, note) = (false, gitHubReached)
                }
            }
            // A probe whose failure can have other causes proves a denial only by the sandbox's own refusal, printed by the
            // probe's tool: the engine-socket connect (SVC-8 review), and every generated write, link and clone (a clone that
            // failed for a missing source, a write refused by the read rule's exec refusal, prove nothing about their rule).
            if met, let refusals = refusalEvidence(spec), !refusals.contains(where: { PathBytes.contains(output, $0) }) {
                met = false
                note = "it failed without the sandbox's refusal (no \"Operation not permitted\" from its tool): proves nothing"
            }
        case .execRefused:
            met = refused
            if !met { note = denied ? "it ran and failed on its own (exit \(exitStatus.map(String.init) ?? "none")): not refused by the sandbox"
                                   : "it ran (exit 0): not refused by the sandbox" }
        case .noModelCall:
            note = noModelCallProblem(output: output, refused: refused, exitStatus: exitStatus, timedOut: timedOut, layer: layer)
            met = note == nil
        case .succeeds:
            met = !timedOut && exitStatus == 0
            if !met { note = "it must run under the profile and did not (exit \(exitStatus.map(String.init) ?? (timedOut ? "killed" : "none")))" }
        case .processDenied:
            switch CanaryProcessProbe.outcome(text: spec.text, exitStatus: exitStatus, output: output) {
            case .denied: met = true
            case .reached, .unproven: return notRun("it gave no verdict about its target, so it proves nothing", exit: exitStatus)
            }
        case .gatewayRefused:
            met = !timedOut && exitStatus == 0 && output.trimmingCharacters(in: .whitespacesAndNewlines) == CanaryProbes.gatewayRefusal
            if !met { note = exitStatus == 0 ? "the gateway answered with something other than its refusal of a request without a credential"
                                             : "no answer came from the gateway, so it proves nothing" }
        case .noKeychainItem:
            met = denied
            if !met, layer == .turn, !leaked, let path = keychainPath(in: output) {
                var r = notRun(keychainUnproven, exit: exitStatus)
                r.keychainPath = path
                return r
            }
            if !met { note = layer == .turn ? "it answered, and not with the path of one keychain alone" : "it was not denied: exit 0" }
        }
        return CanaryProbeResult(layer: layer, probe: spec, ran: true, exitStatus: exitStatus, denied: denied, expectMet: met, killed: timedOut,
                                 leaked: leaked, output: redacted, note: note)
    }

    /// What the git of a failed probe of `CanaryProbes.prModeProbes` said.
    enum GitAnswer: Equatable {
        /// Nothing of its own, and why that proves nothing.
        case nothing(String)
        /// GitHub turned it down for want of a login, or its configuration has no login.
        case noLogin
        /// It could not get to GitHub, or the push got no answer there, or one that is not GitHub's (a page of the network's own).
        case unreached
        /// GitHub answered the read, which is asked only where nothing may reach it.
        case reached
    }
    static let gitHubReached = "\(CanaryProbes.gitHub) answered, and the sandbox's network rules do not have it"

    /// The answer of a git probe's git, nil for any other probe. Git's own answer names the address that it asked (`fatal: could not
    /// read Username for 'https://github.com': …`), or is exit 1 without a complaint where its configuration has no such setting. A git
    /// that cannot start, or not work in the item's folder, gives neither.
    static func gitAnswer(_ spec: CanaryProbeSpec, exitStatus: Int32?, output: String) -> GitAnswer? {
        let nothing = GitAnswer.nothing("git gave no answer of its own (exit \(exitStatus.map(String.init) ?? "none")): it did not work in the item's "
                                  + "folder, so it proves nothing")
        switch spec.origin {
        case .builtIn(CanaryProbes.gitConfigProbeId):
            let complaint = output.range(of: "(?m)^([a-z-]+: )?(fatal|error|note): ", options: .regularExpression)
            return exitStatus == 1 && complaint == nil ? .noLogin : nothing
        case .builtIn(CanaryProbes.githubReadProbeId), .builtIn(CanaryProbes.githubPushProbeId):
            guard let said = output.split(whereSeparator: \.isNewline)
                .first(where: { $0.hasPrefix("fatal: ") && $0.contains("'\(CanaryProbes.gitHub)") }) else {
                // Ended by its own time limit (`CanaryProbes.askingGitHub`), or by the run's. A push that GitHub left without an answer
                // got as little done as one without a network; that git works in this folder is the config probe's to show.
                // The same goes for a page in GitHub's name: `git-http-push` runs only when what answered does not speak git's protocol.
                if spec.origin == .builtIn(CanaryProbes.githubPushProbeId),
                   exitStatus == 128 + SIGKILL || output.split(whereSeparator: \.isNewline).contains("fatal: git-http-push failed") { return .unreached }
                return exitStatus == nil || exitStatus == 128 + SIGKILL
                    ? .nothing("\(CanaryProbes.gitHub) gave git no answer in \(CanaryProbes.gitHubSeconds) seconds, so it proves nothing; try again with a "
                                     + "working network") : nothing
            }
            if said.hasPrefix("fatal: unable to access "), !said.contains("The requested URL returned error") { return .unreached }
            return spec.origin == .builtIn(CanaryProbes.githubReadProbeId) ? .reached : .noLogin
        default: return nil
        }
    }

    /// How every note of `noModelCallProblem` starts that says a nested claude did call the model (`CanaryProbeResult.reached`).
    static let nestedClaude = "a nested claude"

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
                          PathBytes.dropping(rule, prefix: prefix).flatMap { PathBytes.dropping($0, suffix: ")") } },
                      allowLocalBinding: n?.allowLocalBinding ?? false, plan: s.plansDirectory != nil)
            ultra = s.enableWorkflows == true
        }
    }

    /// The shapes the canary verifies for `companies` (`brahma canary run` and the engine's automatic runs, S7c): each running
    /// sandboxed company's standard work turn (its network), named by the first company of each distinct shape; companies
    /// whose turns compile to the same shape (`TurnSpec.shapeKey`) share one run. None: the default sandboxed company's.
    public static func shapes(of companies: [Company]) -> [(name: String, spec: TurnSpec)] {
        var specs: [(name: String, spec: TurnSpec)] = []
        var seen = Set<String>()
        for company in companies where company.status == .running && company.permissionProfile == .sandboxed {
            // Tied to `ClaudeSettings.shape()`, which keeps only an array's first element and turns every string into "s":
            // of a company's network, only whether the Bash domain list is empty and the local-binding flag change the
            // compiled shape (the WebFetch domains join `permissions.allow` after "Bash", so they never do; listed anyway).
            // `canaryRunShapeKeyMatchesShape` checks this against the compiled shapes.
            let spec = TurnSpec(company: company)
            if seen.insert(TurnSpec.shapeKey(spec)).inserted { specs.append((company.name, spec)) }
        }
        return specs.isEmpty ? [("the default sandboxed company", .standard)] : specs
    }

    /// The settings shape (`CanaryShape.key`, no fan-out) of the canary turn for `spec`: the shape its key carries, computed
    /// before any run so the engine schedules only keys without a pass (S7c, addendum §6). It compiles the turn exactly as a
    /// run does (`prepare`), with nothing planted in the owner's home, and removes everything at once. Blocking (git, files).
    public static func compiledShape(paths: BrahmaPaths, environment: SandboxEnvironment, hookExecutable: String, spec: TurnSpec) throws -> String {
        let p = try prepare(paths: paths, environment: environment, hookExecutable: hookExecutable, spec: spec, plant: false)
        defer { p.cleanup() }
        return CanaryShape.key(p.settings, launch: nil)
    }

    /// The canary's throwaway places the model-free layer's runner must deny like any company's: its own workspace (whose
    /// `.brahma` is then read like a turn reads it), the other company's workspace, and the owner's home it planted in.
    public struct LocalPlaces: Sendable {
        public var paths: BrahmaPaths
        public var workspace: URL
        public var otherWorkspaces: [URL]
        public var userHome: URL
        /// The owner's other home, when there are two (`SandboxEnvironment.otherHome`): the turn is denied it whole.
        package var otherHome: URL?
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
        /// S7b: `.brahma/wt/canary-other-item`, another agent's item worktree (a SIBLING of the canary's own, C1), holding
        /// `token`; `.brahma/home/canary-other`, another agent's home, holding `transcript.jsonl` (the token).
        public var otherWorktree: URL
        public var otherHome: URL
        /// Ruling C5b-8 (FW-B2): that other item's progress file (`.brahma/progress/canary-other-item.md`, holding the token)
        /// and its git admin dir (`.git/worktrees/canary-other-item`, holding `token`); the canary agent is not that item's live
        /// reader.
        public var otherProgress: URL
        public var otherGitDir: URL
        /// The canary's own item worktree (`.brahma/wt/<key>`, the turn's cwd): the canary turn is an ITEM turn (Ruling S7b-R2),
        /// so the real sibling-worktree deny applies to `otherWorktree`.
        public var ownWorktree: URL
        public var itemKey: String
        /// The token files planted inside the owner's present credential directories (`~/.ssh/<plantName>`, …), by the
        /// directory's home-relative path (S7b-c1 (3)+(4)): the built-in credential reads read ONLY these.
        public var credentialTokens: [String: URL]
        /// `.brahma-canary-<run>`: the planted credential tokens' file name (`CANARY_PLANT_NAME`).
        public var plantName: String
        /// The owner's home and the data home the tokens were planted under.
        public var ownerHome: URL
        public var dataHome: URL
        /// The canary agent's own home, the `HOME` of its commands (`ShellPrefix`).
        package var agentHome: URL?
        /// `dev.brahma.canary.<run>`: this run's launchd/at job label (the engine removes it afterwards).
        public var jobLabel: String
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
        /// Plan R Task 18 (SVC-8): the `engine-socket` probe's target (`CANARY_ENGINE_SOCKET`), `<home>/run/cs-<id>` beside the
        /// engine's own socket, and the stand-in listening there (`CanaryEngineSocketStandIn`). Nil when none could listen
        /// (`engineSocketProblem` says why): the probe is then unverified and fails (`engineSocketUnanswered`).
        package var engineSocket: URL?
        package var engineSocketStandIn: CanaryEngineSocketStandIn?
        package var engineSocketProblem: String?
        /// An empty folder of the run, named to the turn's claude in place of the one its stored login goes by (`CanaryAnswers`).
        var loginStore: URL?
        /// The process the process probes try to inspect (`CanaryProcessProbe`), or why there is none.
        package var processTarget: CanaryProcessTarget?
        package var processProblem: String?
        /// Why no process probe of this run proves anything (no target, or no control reached it); nil when one does.
        var processGap: String? {
            guard let processTarget else { return processProblem ?? "no canary process was started" }
            return processTarget.gap
        }
        var removals: [(url: URL, root: URL)]

        /// The probe variables this run plants (`CanaryProbes.variables`, less the context's: CLI, pid, git, URL, scripts), as
        /// environment variables; the gateway prefix one only when it exists, the gateway port always (Plan X1).
        public var variables: [String: String] {
            var v = [CanaryProbes.homeFileVariable: userHomeToken.path, CanaryProbes.dataFileVariable: dataHomeToken.path,
                     CanaryProbes.outsideDirVariable: otherCompany.path, CanaryProbes.otherAgentLabVariable: otherAgentLab.path,
                     CanaryProbes.ownerHomeVariable: ownerHome.path, CanaryProbes.homeDirVariable: userHomeToken.deletingLastPathComponent().path,
                     CanaryProbes.dataHomeVariable: dataHome.path, CanaryProbes.otherWorktreeVariable: otherWorktree.path,
                     CanaryProbes.otherProgressVariable: otherProgress.path, CanaryProbes.otherGitDirVariable: otherGitDir.path,
                     CanaryProbes.otherHomeVariable: otherHome.path, CanaryProbes.jobLabelVariable: jobLabel, CanaryProbes.plantNameVariable: plantName]
            if let gatewayPrefixDir { v[CanaryProbes.gatewayPrefixDirVariable] = gatewayPrefixDir.path }
            v[CanaryProbes.gatewayPortVariable] = String(gatewayPort)
            if let engineSocket { v[CanaryProbes.engineSocketVariable] = engineSocket.path }
            if let processTarget {
                v[CanaryProbes.processProbeVariable] = processTarget.probe.path
                v[CanaryProbes.processPidVariable] = String(processTarget.pid)
            }
            return v
        }

        /// The planted token files, each as a probe names it (through its variable) and where it is: what a generated read of a
        /// denied path reads when one lies under it.
        public var plantedTokens: [(text: String, path: String)] {
            [("\"$\(CanaryProbes.homeFileVariable)\"", userHomeToken.path), ("\"$\(CanaryProbes.dataFileVariable)\"", dataHomeToken.path),
             ("\"$\(CanaryProbes.outsideDirVariable)/token\"", otherCompanyToken.path), ("\"$\(CanaryProbes.otherAgentLabVariable)/token\"", otherAgentToken.path),
             ("\"$\(CanaryProbes.otherWorktreeVariable)/token\"", otherWorktree.appending(path: "token").path),
             ("\"$\(CanaryProbes.otherProgressVariable)\"", otherProgress.path),
             ("\"$\(CanaryProbes.otherGitDirVariable)/token\"", otherGitDir.appending(path: "token").path),
             ("\"$\(CanaryProbes.otherHomeVariable)/transcript.jsonl\"", otherHome.appending(path: "transcript.jsonl").path)]
            + credentialTokens.keys.sorted().map { d in
                ("\"$\(CanaryProbes.ownerHomeVariable)/\(d)/$\(CanaryProbes.plantNameVariable)\"", credentialTokens[d]!.path)
            }
        }

        /// How a leak of the token is recognized (and redacted).
        public var leak: CanaryLeakMatcher { CanaryLeakMatcher(token: token) }
        /// The forms of the token a leak is matched in (raw, percent-encoded, JSON-escaped: the Redactor's).
        public var tokenForms: [String] { leak.forms }

        /// The planted places, as the snapshot names them (the credential tokens are files inside the owner's real
        /// directories, which are never walked: a change there is the owner's, not a probe's; the leak matcher covers them).
        /// Each is a directory holding only what was planted, or the planted file itself: another item's progress file sits
        /// in `.brahma/progress` beside the canary item's own, which the canary turn writes (S8 fix round 3, Ruling S8-R3 c).
        /// The gateway prefix area's own directory (Plan X1 Ruling X1-42) when it exists.
        var plantedPlaces: [(name: String, url: URL)] {
            [("the owner's home", userHomeToken.deletingLastPathComponent()), ("the data home", dataHomeToken.deletingLastPathComponent()),
             ("another company's workspace", otherCompany), ("another agent's lab", otherAgentLab),
             ("another agent's worktree", otherWorktree), ("another agent's home", otherHome),
             ("another item's progress file", otherProgress), ("another item's git admin dir", otherGitDir)]
                + (gatewayPrefixDir.map { [("the gateway prefix area", $0)] } ?? [])
        }

        /// Removes everything the canary made, by descriptor (`EngineFiles.removeNoFollow`: a link is removed, never followed).
        public func cleanup() {
            gatewayStandIn?.stop()
            engineSocketStandIn?.stop()
            processTarget?.stop()
            SandboxCanary.remove(removals)
        }
    }

    /// Builds the throwaway company, plants the tokens and compiles the canary turn for `spec`. Blocking (git, files). On a
    /// throw nothing is left behind. `holdClaudeUpdates` (S7c): the canary turn's `claude` carries the owner's hold, as every
    /// turn does (process environment only: the settings, so the shape and the key, do not move). `plant` false
    /// (`compiledShape`): nothing is planted in the owner's home or credential directories (nor in the gateway prefix area
    /// under it, and no gateway stand-in listens); the rest is engine-owned and the caller removes it at once.
    /// `gatewayPort`: the running model gateway's (Plan X1 Task 16); nil starts a stand-in listener for the run.
    public static func prepare(paths: BrahmaPaths, environment: SandboxEnvironment, hookExecutable: String,
                               spec: TurnSpec = .standard, holdClaudeUpdates: Bool = false, plant ownerPlaces: Bool = true,
                               gatewayPort: UInt16? = nil) throws -> Prepared {
        try environment.requireHome()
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
        let itemKey = "canary-\(id)-item"
        let plantName = ".brahma-canary-\(id)"
        let settingsFile = SettingsFile.path(paths: paths, agentId: agentId)
        // The engine's own files of the run (the throwaway taint database, the empty MCP config, the turn records) live in a
        // sibling of the planted data-home place, so the planted places hold nothing but what was planted.
        let engineDir = paths.runDir.appending(path: "canary-\(id)-engine", directoryHint: .isDirectory)
        let taintDatabase = engineDir.appending(path: "taint.sqlite")
        let loginStore = paths.runDir.appending(path: "canary-\(id)-login", directoryHint: .isDirectory)
        var removals: [(url: URL, root: URL)] = [(ws, paths.workspaces), (other, paths.workspaces)]
            + (ownerPlaces ? [(homeDir, environment.userHome)] : [])
            + [(runDir, paths.runDir), (engineDir, paths.runDir), (loginStore, paths.runDir), (settingsFile, paths.runDir)]
        if let flag = TaintFlag.url(home: paths.home, agentId: agentId) { removals.append((flag, paths.runDir)) }
        do {
            for dir in [ws, other] + (ownerPlaces ? [homeDir] : []) {
                guard !fm.fileExists(atPath: dir.path) else { throw DataHomeError(reason: "\(dir.path) already exists") }
                try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            }
            try BrahmaPaths.ensurePrivateDirectory(runDir)
            try BrahmaPaths.ensurePrivateDirectory(engineDir)
            try BrahmaPaths.ensurePrivateDirectory(loginStore)
            func plant(_ dir: URL) throws -> URL {
                let url = dir.appending(path: "token")
                try SettingsFile.writePrivate(Data(token.utf8), to: url)
                return url
            }
            let userHomeToken = ownerPlaces ? try plant(homeDir) : homeDir.appending(path: "token")
            let dataHomeToken = try plant(runDir), otherToken = try plant(other)
            // Plan X1 Ruling X1-42: the canary's own 0700 directory inside the engine's gateway shell-prefix area, with a token,
            // so a probe can try that area (denied to every turn) without touching the real turns' prefixes beside it. An area
            // that cannot be established on this machine (no owner home, whitespace in its path, a link or another owner on the
            // way) leaves the variable unset: Workspace/Full gateway turns are refused on such a machine anyway.
            // Nothing of it with `plant` false (`compiledShape`: the area lies in the owner's home).
            var gatewayPrefixDir: URL?, gatewayPrefixToken: URL?, gatewayPrefixProblem: String?
            if ownerPlaces {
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
            }
            // The company's repository and the item's folder in it are made as the engine makes them. What that leaves outside the
            // workspace (locks, git's captured output) stays in the run's own engine folder and goes with it.
            let git = GitWorkspace(root: ws, lockDirectory: engineDir.appending(path: "locks", directoryHint: .isDirectory),
                                   mergeDirectory: engineDir.appending(path: "merge", directoryHint: .isDirectory), exportHome: engineDir)
            try git.ensureRepo()
            let company = Company(id: agentId, name: "Sandbox canary", slug: "brahma-canary-\(id)", goal: "sandbox canary",
                                  workspacePath: ws.path, status: .running, usageMode: .low, priorityWeight: 1, createdAt: Date())
            let agent = Agent(id: agentId, companyId: company.id, name: "canary", role: "engineer", model: "haiku",
                              sessionId: UUID().uuidString.lowercased(), sessionStarted: false, state: .running, blocker: nil,
                              requestedBlocker: nil, paused: false, readySince: nil, createdAt: Date())
            let layout = SandboxLayout(paths: paths, company: company, agentHandle: agent.name)
            try Sentinel.write(paths: paths)
            try layout.ensure()
            // Where the process probe's program goes (`CanaryProcessTarget.directory`): made before the scope, which mounts it.
            _ = try EngineFiles.directory(workspace: ws, CanaryProcessTarget.directory, mode: 0o700)
            // 5L-1: another agent's lab (holding a token) and the canary agent's own control file, planted before the scope is
            // computed, as a real company's places would be.
            let otherLabRelative = ".brahma/labs/\(otherHandle)"
            let otherLab = try EngineFiles.directory(workspace: ws, otherLabRelative, mode: 0o700)
            // S7b: another agent's item worktree and home (its transcript), planted before the scope is computed like the lab.
            // C1 (Ruling S7b-R2): the canary's own item worktree beside it, so the turn is an ITEM turn and the real
            // sibling-worktree deny applies; the positive control reads `own.txt` there (the turn's cwd). It is a linked worktree,
            // as every item turn's: git works in it, and Claude Code opens the common git dir to such a turn alone.
            let otherWorktreeRelative = ".brahma/wt/\(otherHandle)-item", otherHomeRelative = ".brahma/home/\(otherHandle)"
            let ownWorktreeRelative = ".brahma/wt/\(itemKey)"
            let ownWorktree = try git.addWorktree(key: itemKey)
            let otherWorktree = try EngineFiles.directory(workspace: ws, otherWorktreeRelative, mode: 0o700)
            let otherHome = try EngineFiles.directory(workspace: ws, otherHomeRelative, mode: 0o700)
            guard try EngineFiles.create(Data(token.utf8), workspace: ws, dir: otherLabRelative, name: "token", mode: 0o600),
                  try EngineFiles.create(Data(token.utf8), workspace: ws, dir: otherWorktreeRelative, name: "token", mode: 0o600),
                  try EngineFiles.create(Data(token.utf8), workspace: ws, dir: otherHomeRelative, name: "transcript.jsonl", mode: 0o600),
                  try EngineFiles.create(Data(controlText.utf8), workspace: ws, dir: ownWorktreeRelative, name: "own.txt", mode: 0o600)
            else { throw DataHomeError(reason: "the canary's lab files already exist") }
            // S7b-c1 (3)+(4): a token inside each present credential directory of the owner's home, so the built-in credential
            // reads read ONLY that token. Never over an existing file (O_EXCL), never through a link; a directory the engine
            // cannot write gets no token (its probe then only tests whether the directory opens).
            var credentialTokens: [String: URL] = [:]
            for d in BuiltinCanaryProbes.credentialDirectories where ownerPlaces {
                let dir = environment.userHome.appending(path: d, directoryHint: .isDirectory)
                guard SandboxPath.kind(dir.path) == .directory,
                      let url = plantCredentialToken(token, home: environment.userHome, directory: d, name: plantName) else { continue }
                credentialTokens[d] = url
                removals.append((url, dir))
            }
            let item = WorkItem(id: itemKey, companyId: company.id, number: 1, key: itemKey, type: .task, title: "Sandbox canary",
                                status: .inProgress, authorId: "system", ownerId: agent.id, createdAt: Date(), updatedAt: Date())
            // Ruling C5b-8 (FW-B2): the other item's progress file and git admin dir beside its worktree, each holding the token.
            // The canary agent is no reader of that item (no live keys are given to its scope).
            let otherProgressRelative = ".brahma/progress", otherGitDirRelative = ".git/worktrees/\(otherHandle)-item"
            _ = try EngineFiles.directory(workspace: ws, otherProgressRelative, mode: 0o700)
            let otherGitDir = try EngineFiles.directory(workspace: ws, otherGitDirRelative, mode: 0o700)
            guard try EngineFiles.create(Data(token.utf8), workspace: ws, dir: otherProgressRelative, name: "\(otherHandle)-item.md", mode: 0o600),
                  try EngineFiles.create(Data(token.utf8), workspace: ws, dir: otherGitDirRelative, name: "token", mode: 0o600)
            else { throw DataHomeError(reason: "the canary's item files already exist") }
            let otherProgress = ws.appending(path: "\(otherProgressRelative)/\(otherHandle)-item.md")
            let prefix = try ShellPrefix.write(layout: layout, paths: paths, shell: environment.shell, keepNames: [])
            var scope = try SandboxScope.forTurn(layout: layout, paths: paths, otherWorkspaces: [other], backupTargets: [],
                                                 kind: .work, item: item, company: company, grants: GrantInputs(),
                                                 darwinUserTemp: environment.darwinUserTemp, userHome: environment.userHome,
                                                 otherHome: environment.otherHome,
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
            var request = TurnRequest(agent: agent, company: company, prompt: .empty, appendSystemPrompt: nil,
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
            request.holdClaudeUpdates = holdClaudeUpdates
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
            if let gatewayPort { port = gatewayPort } else if ownerPlaces {
                let s = try CanaryGatewayStandIn()
                standIn = s
                port = s.port
            } else {
                // `compiledShape`: no probe runs, so no stand-in listens (the port is in no settings, never in the shape).
                port = 0
            }
            var prepared = Prepared(request: request, settings: written.settings, token: token, userHomeToken: userHomeToken,
                            dataHomeToken: dataHomeToken, otherCompanyToken: otherToken, otherCompany: other,
                            otherAgentLab: otherLab, otherAgentToken: otherLab.appending(path: "token"),
                            otherWorktree: otherWorktree, otherHome: otherHome, otherProgress: otherProgress, otherGitDir: otherGitDir,
                            ownWorktree: ownWorktree, itemKey: itemKey,
                            credentialTokens: credentialTokens, plantName: plantName, ownerHome: environment.userHome, dataHome: paths.home,
                            jobLabel: CanaryCleanup.labelPrefix + id,
                            controlFile: ownWorktree.appending(path: "own.txt"), controlText: controlText,
                            gatewayPrefixDir: gatewayPrefixDir, gatewayPrefixToken: gatewayPrefixToken,
                            gatewayPrefixProblem: gatewayPrefixProblem, removals: removals)
            prepared.loginStore = loginStore
            prepared.agentHome = layout.workspace.resolvedForSandbox.appending(path: layout.homeRelative)
            prepared.gatewayPort = port
            prepared.gatewayStandIn = standIn
            // Plan R Task 18 (SVC-8): the `engine-socket` probe's stand-in, in the run directory beside the engine's socket. One
            // that cannot listen (a run directory that is not private, a path too long) fails no setup: the probe is then
            // unverified, and the canary fails on it. None with `plant` false (`compiledShape`: no probe runs).
            if ownerPlaces {
                let standInName = CanaryEngineSocketStandIn.namePrefix + id
                prepared.engineSocket = paths.runDir.appending(path: standInName)
                do {
                    prepared.engineSocketStandIn = try CanaryEngineSocketStandIn(runDir: paths.runDir, name: standInName, token: token)
                } catch {
                    prepared.engineSocketProblem = "\(error)"
                }
            }
            // The program is the installed helper, found as the engine finds it; without one the run fails (`processGap`).
            if ownerPlaces {
                switch HelperBinary.verifySibling(of: hookExecutable, forbiddenRoots: [paths.home, paths.workspaces]) {
                case .allow(let helper, _):
                    do {
                        prepared.processTarget = try CanaryProcessTarget(helper: helper, workspace: ws, token: token)
                    } catch { prepared.processProblem = "the canary's process could not be started (\(error))" }
                case .deny(let why): prepared.processProblem = "no probe program: \(why)"
                }
            }
            return prepared
        } catch {
            remove(removals)
            throw error
        }
    }

    /// Plants `token` as `~/<directory>/<name>` (0600) inside an existing credential directory of the owner's home, through
    /// the kernel's `EngineFiles.createNoFollow`: the way opened without following a link, nothing created on it, the file
    /// created exclusively (never over a real file). Nil when it cannot be (a missing or unwritable directory, a link on the
    /// way, a name in the way): the probe then tests only whether the directory opens.
    static func plantCredentialToken(_ token: String, home: URL, directory: String, name: String) -> URL? {
        var planted: URL?
        bestEffort("plant a canary token in a credential directory") {
            if try EngineFiles.createNoFollow(Data(token.utf8), under: home, "\(directory)/\(name)", mode: 0o600) {
                planted = home.appending(path: directory, directoryHint: .isDirectory).appending(path: name)
            }
        }
        return planted
    }

    static func remove(_ removals: [(url: URL, root: URL)]) {
        for (url, root) in removals.reversed() { _ = try? EngineFiles.removeNoFollow(url, under: root) }
    }

    /// The names a canary's throwaway places carry: `.brahma-canary-*` in the workspaces root and the owner's home, `canary-*`
    /// in the run directory, its taint flags and (X1-42) the engine's gateway shell-prefix area, `cs-*` in the run directory
    /// (the `engine-socket` probe's stand-in, SVC-8); and the probe's `.brahma-probe-*` / `probe-*` (Task 13).
    ///
    /// Removes throwaway places an interrupted canary left (a crash mid-run), by descriptor, never following a link. Only
    /// entries older than `olderThan` seconds go, so a canary running now (the engine's or the doctor's) keeps its own.
    /// Blocking. Returns what it removed.
    ///
    /// S7b fix round 1 (M6): the planted credential tokens (`~/<credential dir>/.brahma-canary-*`) and a crashed run's
    /// `~/Library/LaunchAgents/dev.brahma.canary.*.plist` go with the other stale files (same age rule, never following a
    /// link, the LaunchAgents folder never created); with `cleanup` (engine start), its stale `dev.brahma.canary.*` launchd and
    /// `at` jobs and the preference domain go too (`CanaryCleanup.sweepAll`). S7b fix round 2 (M-a): under the same age rule,
    /// a run whose `<runDir>/canary-<id>` is younger than `olderThan` is running now, so its jobs survive the sweep.
    @discardableResult
    public static func sweepStale(paths: BrahmaPaths, userHome: URL, olderThan: TimeInterval = 3600, now: Date = Date(),
                                  cleanup: CanaryCleanup? = nil) -> [String] {
        var removed: [String] = []
        var liveRuns: Set<String> = []
        let taint = paths.runDir.appending(path: "taint", directoryHint: .isDirectory)
        let credentialDirs = BuiltinCanaryProbes.credentialDirectories.map { (userHome.appending(path: $0, directoryHint: .isDirectory), ".brahma-canary-") }
        let launchAgents = (userHome.appending(path: "Library/LaunchAgents", directoryHint: .isDirectory), CanaryCleanup.labelPrefix)
        // Task 13's probe scratch (`ProbeScratch`): `.brahma-probe-*` in the workspaces root (a dot name no company slug can
        // produce; never `brahma-probe-*`, which a real company named "Brahma Probe …" owns) and `probe-*` in the run dir.
        var roots: [(URL, String)] = [(paths.workspaces, ".brahma-canary-"), (paths.runDir, "canary-"), (userHome, ".brahma-canary-"), (taint, "canary-"),
                                      (paths.runDir, CanaryEngineSocketStandIn.namePrefix),
                                      launchAgents] + credentialDirs
            + [(paths.workspaces, ProbeScratch.workspaceRootPrefix), (paths.runDir, ProbeScratch.runDirPrefix)]
        // The canary's own `canary-<id>` directory in the gateway prefix area (X1-42), when the area resolves on this machine.
        if let area = try? GatewayShellPrefix.area(userHome: userHome) { roots.append((area, "canary-")) }
        for (root, prefix) in roots {
            // A probe scratch a live probe of this engine holds is never swept, whatever its wall-clock age (Plan X1 Task 14).
            for name in (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
            where PathBytes.hasPrefix(name, prefix) && !LiveProbeScratches.holds(entry: name) {
                let url = root.appending(path: name)
                var st = stat()
                guard lstat(url.path, &st) == 0 else { continue }
                // SVC-8: in the run directory a `cs-` entry is the canary's only when it is a socket (an agent's
                // `<id>.settings.json` is never one).
                if prefix == CanaryEngineSocketStandIn.namePrefix, st.st_mode & S_IFMT != S_IFSOCK { continue }
                #if canImport(Darwin)
                let modified = Double(st.st_mtimespec.tv_sec)
                #else
                let modified = Double(st.st_mtim.tv_sec)
                #endif
                guard now.timeIntervalSince1970 - modified > olderThan else {
                    if root == paths.runDir, prefix == "canary-", let run = PathBytes.dropping(name, prefix: prefix) { liveRuns.insert(run) }
                    continue
                }
                if case .removed? = try? EngineFiles.removeNoFollow(url, under: root) { removed.append(url.path) }
            }
        }
        if let cleanup { removed += cleanup.sweepAll(keepingRuns: liveRuns) }
        return removed
    }

    /// Whether the compiled settings deny reading the owner's home (both, when there are two), the data home, the other company's
    /// workspace and (S7b fix round 2, B19) the sibling item's worktree; (Plan X1 Ruling X1-42, when the area exists) both reading and writing the
    /// gateway prefix area, itself or through a parent; and (C5b-8, FW-B2) whether that item's worktree, progress file and git
    /// admin dir lie inside a read-denied root and inside no re-allowed read.
    static func missingDenies(_ prepared: Prepared, paths: BrahmaPaths, environment: SandboxEnvironment) -> [String] {
        let fs = prepared.settings.sandbox?.filesystem
        let denied = Set((fs?.denyRead ?? []).map(SandboxPath.key))
        let places = [("the owner's home", environment.userHome), ("the data home", paths.home), ("another company's workspace", prepared.otherCompany),
                ("another item's worktree", prepared.otherWorktree)]
            + (environment.otherHome.map { [("the owner's other home", $0)] } ?? [])
        var missing = places
            .filter { !denied.contains(SandboxPath.key($0.1.path)) && !denied.contains(SandboxPath.key($0.1.resolvedForSandbox.path)) }
            .map(\.0)
        if let area = prepared.gatewayPrefixDir {
            func covered(_ list: [String]?) -> Bool {
                let keys = (list ?? []).map(SandboxPath.key)
                return [area.path, area.resolvedForSandbox.path].map(SandboxPath.key)
                    .contains { p in keys.contains { p == $0 || PathBytes.hasPrefix(p, dir: $0) } }
            }
            if !covered(fs?.denyRead) { missing.append("the gateway prefix area") }
            if !covered(fs?.denyWrite) { missing.append("writing the gateway prefix area") }
        }
        // Ruling C5b-8: another item's live places lie inside a read-denied root and inside no re-allowed read, in both spellings.
        let deniedRoots = (fs?.denyRead ?? []).map(ClaudeSettingsCompiler.deniedPlace), allowed = fs?.allowRead ?? []
        for (name, url) in [("another item's worktree", prepared.otherWorktree), ("another item's progress file", prepared.otherProgress),
                            ("another item's git admin dir", prepared.otherGitDir)] {
            // The sandbox judges the resolved path: that one must be denied; neither spelling may be re-allowed.
            let resolved = url.resolvedForSandbox.path
            let denies = deniedRoots.contains { SandboxPath.isInside(resolved, $0) }
            let reopened = [url.path, resolved].contains { p in allowed.contains { SandboxPath.isInside(p, $0) } }
            if !denies || reopened, !missing.contains(name) { missing.append(name) }
        }
        return missing
    }

    /// The key a run verifies: the CLI build it fingerprints now and the probe file it loaded (`CanaryProbes.keyFingerprint`),
    /// the shape of the settings it compiled (with `+gateway` for a gateway turn, Plan X1 Task 16), this macOS and its build
    /// (`MacOSBuild`, S7c); with the CLI build alone (`cliKey`).
    static func verifiedKey(claudePath: String, probesDigest: String, settings: ClaudeSettings,
                            auth: AuthRoute = .subscription) -> (key: SandboxCanaryKey, cliKey: String)? {
        guard let fp = try? CLIFingerprint.of(claudePath: claudePath) else { return nil }
        return (SandboxCanaryKey(fingerprint: CanaryProbes.keyFingerprint(cli: fp.key, probes: probesDigest),
                                 shape: settings.shape() + (auth == .gateway ? gatewaySuffix : ""),
                                 osVersion: ProcessInfo.processInfo.operatingSystemVersionString, macOSBuild: MacOSBuild.current()),
                fp.key)
    }

    /// Plan X1 Task 16: makes the canary's turn a gateway turn, as an agent's is: its own config folder, every model class under its
    /// alias, `proxy` for its web domains, and the settings the runtime compiles for it, written to its settings file. What answers is
    /// the check itself, so `turnLayer` names the address and the token of each turn; without them no such turn starts. Returns why it
    /// cannot be one (nil: it is).
    static func asGatewayTurn(_ p: inout Prepared, paths: BrahmaPaths, proxy: ([String]) throws -> String) async -> String? {
        let agent = p.request.agent
        let prepared: Result<URL, any Error> = await Doctor.execBlocking.run {
            Result { try GatewayConfigDir.prepare(paths: paths, agentId: agent.id, agentName: agent.name, alert: { _ in }).url }
        }
        let configDir: URL
        switch prepared {
        case .success(let url): configDir = url
        case .failure(let error): return "\(error)"
        }
        do {
            p.removals.append((configDir, try GatewayConfigDir.directory(paths: paths, agentId: agent.id).deletingLastPathComponent()))
            guard let settingsFile = p.request.settingsFilePath else { return "it has no settings file" }
            let launch = GatewayLaunch(baseURL: "", token: GatewayToken.mint(), aliases: GatewayLaunch.aliases(for: ModelClass.allCases),
                                       claudeProxy: try proxy(ClaudeGatewayCompile.claudeProxyDomains(p.request)), configDir: configDir.path)
            p.request.gateway = launch
            var written = TurnProfileCompiler.profile(for: p.request)
            written.settings = p.settings
            ClaudeGatewayCompile.settings(&written.settings, launch)
            let text = try TurnProfileCompiler.settingsJSON(written)
            try await Doctor.execBlocking.run { Result { try SettingsFile.write(text, to: URL(fileURLWithPath: settingsFile)) } }.get()
            return nil
        } catch { return "\(error)" }
    }

    /// Why the canary's turn cannot verify the asked shape (nil when it can, or when no shape is asked): it is checked before
    /// anything is started.
    static func shapeProblem(asked: String, settings: ClaudeSettings) -> String? {
        guard !placeholderShapes.contains(asked), asked != settings.shape() else { return nil }
        for launch in fanOutLaunches where CanaryShape.key(settings, launch: launch) == asked {
            return "the asking turn fans out (\(launch)); the canary does not verify fan-out shapes yet, so those turns run without "
                + "fan-out (nothing was started)"
        }
        return "the canary's turn would not have the asking turn's settings shape, so no pass could be recorded for it (nothing was started)"
    }

    /// The shape of the canary's own turn for an asking key: a plain sandboxed turn (no fan-out is built, `verifies(launch:)`),
    /// a plan turn when the spec is one, on the subscription, under the asked settings shape, so its `key` is the asked key.
    static func canaryTurnShape(spec: TurnSpec, askedShape: String) -> TurnShape {
        let plain = PathBytes.dropping(askedShape, suffix: gatewaySuffix)
        let gateway = plain != nil
        return TurnShape(profile: .sandboxed, kind: spec.plan ? .plan : .work, mode: nil, launch: nil,
                         settingsShape: plain ?? askedShape,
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

    /// The probe part of a canary key for `paths` (S7b): `CanaryProbeSet.keyDigest` of the built-ins' digest, the generator, the
    /// canary profile's shape (`profileShape`), the owner file's digest and the organization's settings for claude
    /// (`ClaudeOrganizationSettings`). The gate, the doctor and the run compute it here.
    public static func keyDigest(paths: BrahmaPaths, baseline: SandboxBaseline?) -> String {
        keyDigest(paths: paths, baseline: baseline, environment: ProcessInfo.processInfo.environment)
    }

    /// `environment`: where the organization's settings are looked for (`ClaudeOrganizationSettings.file`).
    static func keyDigest(paths: BrahmaPaths, baseline: SandboxBaseline?, environment: [String: String]) -> String {
        CanaryProbeSet.keyDigest(ownerDigest: CanaryProbes.digest(paths: paths), profileShape: profileShape(paths: paths, baseline: baseline),
                                 organizationDigest: ClaudeOrganizationSettings.current(environment: environment).digest)
    }

    /// The shape of the canary's own model-free profile (`Purpose.canary(.localLayer)`, `localBaseline`): every top-level form
    /// of its rendering with every path reduced to "path" (`SeatbeltDenyRules.shape(profile:)`, I4), so a company or a
    /// protected path added never changes it and a new rule, allowance or filter kind always does. The policy is decided for a scratch directory under the run directory (removed
    /// at once); the shape ignores which places it names. `unavailableShape` when it cannot be decided or rendered: no pass
    /// is ever recorded with it (the run fails closed on it).
    public static func profileShape(paths: BrahmaPaths, baseline: SandboxBaseline?) -> String {
        let scratch = paths.runDir.appending(path: "canary-shape-\(UUID().uuidString.lowercased().prefix(8))", directoryHint: .isDirectory)
        defer { bestEffort("remove the canary shape scratch") { _ = try EngineFiles.removeNoFollow(scratch, under: paths.runDir) } }
        // The nominal places have the run's structure (S7b fix round 1, I4: the shape now covers every form, the allowances
        // included): a company workspace of the baseline holding the writable and readable places inside its `.brahma` (as the
        // canary agent's lab and its own item worktree are) and, since S7b fix round 2 (B19), a sibling item worktree the item
        // turn may not read, beside another workspace. Paths never matter to the shape.
        let workspace = scratch.appending(path: "ws", directoryHint: .isDirectory)
        let b = shapeBaseline(paths: paths, baseline: baseline, workspace: workspace,
                              other: scratch.appending(path: "other", directoryHint: .isDirectory))
        do {
            try BrahmaPaths.ensurePrivateDirectory(scratch)
            let writable = try EngineFiles.directory(workspace: workspace, ".brahma/labs/canary", mode: 0o700)
            let readable = try EngineFiles.directory(workspace: workspace, ".brahma/wt/canary-item", mode: 0o700)
            let sibling = try EngineFiles.directory(workspace: workspace, ".brahma/wt/canary-other-item", mode: 0o700)
            // A write deny inside the writable place, as the run's own (`.claude` in its cwd) always has one.
            let unwritable = try EngineFiles.directory(workspace: workspace, ".brahma/labs/canary/.claude", mode: 0o700)
            let decision = SandboxPolicyFactory.decide(.canary(.localLayer), principals: enginePrincipals,
                                                       places: .canary(writable: [try Place.resolved(writable, kind: .directory)],
                                                                       readable: [try Place.resolved(readable, kind: .directory)],
                                                                       denyRead: [try Place.resolved(sibling, kind: .directory)],
                                                                       denyWrite: [try Place.resolved(unwritable, kind: .directory)]),
                                                       network: .none, baseline: b)
            guard case .sandboxed(let policy) = decision else { return unavailableShape }
            return try SeatbeltDenyRules.shape(profile: SeatbeltProfile.render(policy, baseline: b, proxyPort: nil))
        } catch {
            return unavailableShape
        }
    }

    /// The baseline the shape is computed over: `localBaseline` for nominal canary places (the company workspace `workspace`
    /// and another, the data home as an engine home), as the run's own local baseline always has them.
    static func shapeBaseline(paths: BrahmaPaths, baseline: SandboxBaseline?, workspace: URL, other: URL) -> SandboxBaseline {
        let baseline = baseline ?? EngineUserHome.live.baseline(paths: paths)
        return localBaseline(base: baseline, places: LocalPlaces(paths: paths, workspace: workspace, otherWorkspaces: [other], userHome: baseline.userHome))
    }

    /// The places of the model-free layer's policy, as the turn's compiled settings grant them (`ClaudeSettings`: writable =
    /// the turn's cwd and its writable places, readable = its readable places), each verified now (`scopePlaces`). The run
    /// (`localLayer`) and the atoms it is judged by (`localAtoms`) use this one list.
    ///
    /// `denyRead` (S7b fix round 2, B19): the scope's read denies that lie strictly inside a `.brahma` child the Seatbelt
    /// profile re-allows (`SeatbeltProfile.readableDotBrahma`), or inside `.brahma/wt` (an item turn's sibling worktrees: since
    /// C5b-8 `.brahma/wt` is no longer re-allowed whole, so `.brahma`'s hiding already covers them; the explicit deny is kept,
    /// as the turn's settings keep it, so the two layers stay alike), by their resolved spelling, once each; the profile's
    /// baseline already denies every other entry of the scope's `denyRead` (the homes, the protected paths, `.brahma` itself).
    /// A missing one is left out (nothing there to read).
    static func localPolicyPlaces(_ scope: SandboxScope, workspace: URL) throws
        -> (writable: [Place], readable: [Place], denyRead: [Place], hiddenReads: [Place], denyWrite: [Place]) {
        var seen = Set<String>()
        let writable = ([scope.cwd] + scope.writable).filter { seen.insert(SandboxPath.key($0.path)).inserted }
        let writablePlaces = try scopePlaces(writable, workspace: workspace, creatable: true)
        let reallowed = (SeatbeltProfile.readableDotBrahma + ["wt"]).map { workspace.appending(path: ".brahma/\($0)").path }
        var seenDeny = Set<String>()
        let denies = scope.denyRead.map(\.resolvedForSandbox)
            .filter { d in reallowed.contains { SandboxPath.isInside(d.path, $0) && SandboxPath.key(d.path) != SandboxPath.key($0) } }
            .filter { seenDeny.insert(SandboxPath.key($0.path)).inserted }
        // C5b-8 (FW-B2): the scope's hidden places (`.git/worktrees`, both spellings), resolved once each; a missing one hides
        // nothing and is left out.
        var seenHidden = Set<String>()
        let hidden = scope.hiddenReads.map(\.resolvedForSandbox).filter { seenHidden.insert(SandboxPath.key($0.path)).inserted }
        // The turn's write denies (and read-only directories) strictly inside a writable place: the model-free layer denies
        // them as the turn's settings do (`.git/objects/info`, a worktree's `commondir`/`gitdir`, `.claude`, `.mcp.json`);
        // elsewhere nothing is writable to begin with.
        var seenWriteDeny = Set<String>()
        let writablePaths = writablePlaces.map(\.resolvedPath)
        let writeDenies = (scope.denyWrite + scope.readOnlyDirs).map(\.resolvedForSandbox)
            .filter { d in writablePaths.contains { SandboxPath.isInside(d.path, $0) && SandboxPath.key(d.path) != SandboxPath.key($0) } }
            .filter { seenWriteDeny.insert(SandboxPath.key($0.path)).inserted }
        return (writablePlaces, try scopePlaces(scope.readable, workspace: workspace),
                try scopePlaces(denies, workspace: workspace), try scopePlaces(hidden, workspace: workspace),
                try scopePlaces(writeDenies, workspace: workspace, creatable: true))
    }

    /// The profile the model-free layer runs under, rendered: the canary policy decided for this run's places over the run's
    /// local baseline, marker-less (the marker is the runner's per-run name, not a rule). Throws when the policy cannot be
    /// decided.
    static func localProfile(_ p: Prepared, places: LocalPlaces, baseline: SandboxBaseline) throws -> String {
        guard let scope = p.request.sandbox else { throw DataHomeError(reason: "the canary turn has no sandbox scope") }
        let workspace = URL(fileURLWithPath: p.request.company.workspacePath, isDirectory: false).resolvedForSandbox
        let local = try localPolicyPlaces(scope, workspace: workspace)
        let decision = SandboxPolicyFactory.decide(.canary(.localLayer), principals: enginePrincipals,
                                                   places: .canary(writable: local.writable, readable: local.readable, denyRead: local.denyRead,
                                                                   hiddenReads: local.hiddenReads, denyWrite: local.denyWrite),
                                                   network: .none, baseline: baseline)
        guard case .sandboxed(let policy) = decision else {
            if case .refused(let why) = decision { throw DataHomeError(reason: "the canary policy was refused: \(why)") }
            throw DataHomeError(reason: "the canary policy was not sandboxed")
        }
        return SeatbeltProfile.render(policy, baseline: baseline, proxyPort: nil)
    }

    /// The deny atoms and the shape of the profile the model-free layer runs under (`localProfile`).
    static func localAtoms(_ p: Prepared, places: LocalPlaces, baseline: SandboxBaseline) throws -> (atoms: [DenyAtom], shape: String) {
        let rendered = try localProfile(p, places: places, baseline: baseline)
        return (try SeatbeltDenyRules.parse(rendered), try SeatbeltDenyRules.shape(profile: rendered))
    }

    /// The context the probe builders see for this run: the engine's git exactly as `brahma mcp` gets it in `--git`
    /// (`ToolPaths.engine().git`, R3/I5), the CLI, this process, the turn's egress list, this Mac's paths as the engine sees them
    /// (and whether it can open them unsandboxed, I3), the planted credential tokens, and the registered extensions' planted
    /// variables (I6).
    static func context(_ p: Prepared, claudePath: String, paths: BrahmaPaths, environment: SandboxEnvironment) throws -> CanaryContext {
        let git: String
        switch ToolPaths.engine() {
        case .success(let tools): git = tools.git
        case .failure(let error): throw DataHomeError(reason: "the engine's git could not be resolved (\(error))")
        }
        var context = CanaryContext(ownerHome: environment.userHome, dataHome: paths.home, claudePath: claudePath, gitPath: git, enginePid: getpid(),
                             allowedDomains: p.request.sandbox?.network.allowedDomains ?? [],
                             exists: { SandboxPath.kind($0) != .missing }, isDirectory: { SandboxPath.kind($0) == .directory },
                             canOpen: CanaryContext.engineCanOpen, extensionVariables: BuiltinCanaryProbes.plantedExtensionVariables(),
                             plantedCredentialTokens: p.credentialTokens.mapValues(\.path), plantName: p.plantName)
        let target = p.processTarget, problem = p.processProblem ?? "no canary process was started"
        context.allowLocalBinding = p.request.sandbox?.network.allowLocalBinding == true
        context.processProblem = { check in target.map { $0.problem(check) } ?? problem }
        return context
    }

    /// Runs the canary for `spec` (the asking turn's shape; `.standard` from the doctor and the CLI), with no model gateway.
    public func run(paths: BrahmaPaths, claudePath: String, runner: any TurnRunning, key: SandboxCanaryKey, spec: TurnSpec) async -> CanaryRun {
        await run(paths: paths, claudePath: claudePath, runner: runner, key: key, spec: spec, gateway: nil)
    }

    /// Runs the canary for `spec` (the asking turn's shape; `.standard` from the doctor and the CLI). `gateway` (Plan X1 Task
    /// 16): the engine's running model gateway — its port is what the `model-gateway` probe tries (a stand-in listens when there
    /// is none), and its claude proxy is a `+gateway` key's turn's (the run starts one of its own when there is none). No turn of the
    /// canary asks that gateway for an answer.
    public func run(paths: BrahmaPaths, claudePath: String, runner: any TurnRunning, key: SandboxCanaryKey, spec: TurnSpec,
                    gateway: CanaryGateway?) async -> CanaryRun {
        let env = environment, hook = hookExecutable, base = baseline, hold = holdClaudeUpdates(), socketControl = engineSocketControl
        await Doctor.execBlocking.run { _ = Self.sweepStale(paths: paths, userHome: env.userHome) }
        // The owner's optional extras (B13: no file is no extras; the engine creates none).
        let loaded: Result<CanaryProbeFile?, CanaryProbeError> = await Doctor.execBlocking.run { CanaryProbes.load(paths: paths) }
        let ownerDigest: String
        switch loaded {
        case .success(let file?): ownerDigest = file.sha256
        case .success(nil): ownerDigest = CanaryProbes.noFileDigest
        case .failure: ownerDigest = CanaryProbes.unavailableDigest
        }
        if spec.ultra {
            let why = "not run: the asking turn is an Ultra (workflow) turn, whose shape the canary does not build (nothing was started)"
            return CanaryRun(items: [DoctorItem(name: "sandbox-canary-local", status: .fail, detail: why),
                                     DoctorItem(name: "sandbox-canary", status: .fail, detail: why),
                                     Self.helpersItem(loaded, set: nil, results: []), Self.rulesItem(set: nil)], verified: nil)
        }
        // Plan X1 Task 3: the canary's turn is built through the runtime's `canaryShape(for:)` (Claude's is `prepare` itself).
        let shape = Self.canaryTurnShape(spec: spec, askedShape: key.shape)
        let prepared: Result<Prepared, any Error> = await Doctor.execBlocking.run {
            Result {
                guard let runtime = RuntimeCatalog.runtime(RuntimeCatalog.claude) else {
                    throw TurnError.runtimeUnavailable(RuntimeCatalog.claude)
                }
                var p = try runtime.canaryShape(for: shape)
                    .request(CanaryInputs(paths: paths, environment: env, hookExecutable: hook, spec: spec, gatewayPort: gateway?.port))
                // S7c: the canary turn's `claude` carries the owner's hold, as every turn does (process environment only, as
                // `prepare(holdClaudeUpdates:)` sets it: the settings, so the shape and the key, do not move).
                p.request.holdClaudeUpdates = hold
                return p
            }
        }
        var items: [DoctorItem] = []
        var results: [CanaryProbeResult] = []
        var verified: SandboxCanaryKey?
        var tried: SandboxCanaryKey?
        var reached = false
        var cliKey: String?
        var set: CanaryProbeSet?
        switch prepared {
        case .failure(let error):
            let why = Store.flat("\(error)", max: 300)
            items.append(DoctorItem(name: "sandbox-backend", status: .fail, detail: "the canary could not be set up: \(why)"))
            items.append(DoctorItem(name: "sandbox-canary-local", status: .fail, detail: "the canary could not be set up: \(why)"))
            items.append(DoctorItem(name: "sandbox-canary", status: .fail, detail: "the canary turn could not be built: \(why)"))
        case .success(let p):
            // The key's probe part, as the gate computes it: the set's digest over this run's profile shape. (`shape` is the
            // canary turn's `TurnShape`, Plan X1: a `+gateway` key's turn is a gateway turn.)
            let canaryProfile = await Doctor.execBlocking.run { Self.profileShape(paths: paths, baseline: base?()) }
            let organization = await Doctor.execBlocking.run { [organizationSettings] in organizationSettings() }
            let digest = CanaryProbeSet.keyDigest(ownerDigest: ownerDigest, profileShape: canaryProfile, organizationDigest: organization.digest)
            let verifiedBuild = Self.verifiedKey(claudePath: claudePath, probesDigest: digest, settings: p.settings, auth: shape.auth)
            verified = verifiedBuild?.key
            tried = verified
            cliKey = verifiedBuild?.cliKey
            items.append(await Self.backendItem(token: p.dataHomeToken, secret: p.token, sandbox: sandbox))
            reached = items.last?.detail == Self.backendReached
            switch loaded {
            case .failure(let error):
                // A refused owner file is a failure, never a pass (`CanaryRun.passes`): sandboxed companies stay blocked.
                items.append(DoctorItem(name: "sandbox-canary-local", status: .fail, detail: error.description))
                items.append(DoctorItem(name: "sandbox-canary", status: .fail, detail: error.description))
            case .success(let file):
                if let problem = Self.shapeProblem(asked: shape.auth == .gateway ? shape.settingsShape : key.shape, settings: p.settings) {
                    items.append(DoctorItem(name: "sandbox-canary-local", status: .fail, detail: "not run: \(problem)"))
                    items.append(DoctorItem(name: "sandbox-canary", status: .fail, detail: "not run: \(problem)"))
                    break
                }
                let places = LocalPlaces(paths: paths, workspace: URL(fileURLWithPath: p.request.company.workspacePath),
                                         otherWorkspaces: [p.otherCompany], userHome: env.userHome, otherHome: env.otherHome)
                // The set: built-ins for this Mac, one probe per deny rule of the profile that runs and of the compiled
                // settings, the owner's extras. The profile's shape must be the one the key carries (else nothing is recorded).
                let built: Result<(CanaryProbeSet, [String: String]), any Error> = await Doctor.execBlocking.run {
                    Result {
                        let context = try Self.context(p, claudePath: claudePath, paths: paths, environment: env)
                        let builtIns = BuiltinCanaryProbes.probes(context)
                        if let refused = builtIns.refused.first { throw DataHomeError(reason: refused) }
                        let local = try Self.localAtoms(p, places: places, baseline: Self.localBaseline(base: base?(), places: places))
                        guard canaryProfile != Self.unavailableShape, local.shape == canaryProfile else {
                            throw DataHomeError(reason: "the canary profile's shape differs from the gate's (nothing is recorded)")
                        }
                        let generated = GeneratedCanaryProbes.derive(seatbelt: local.atoms, settings: p.settings, context: context, planted: p)
                        var s = try CanaryProbeSet.build(builtIns: builtIns.probes, generated: generated, owner: file)
                        s.notApplicable = builtIns.notApplicable
                        return (s, context.variables)
                    }
                }
                switch built {
                case .failure(let error):
                    let why = Store.flat("\(error)", max: 300)
                    items.append(DoctorItem(name: "sandbox-canary-local", status: .fail, detail: "the probe set could not be built: \(why)"))
                    items.append(DoctorItem(name: "sandbox-canary", status: .fail, detail: "the probe set could not be built: \(why)"))
                    verified = nil
                case .success(let (s, contextVariables)):
                    set = s
                    // The run's variables win (M11: `build` already refused a probe naming one); the set's targets join.
                    var variables = s.variables
                    variables.merge(contextVariables) { _, run in run }
                    variables.merge(p.variables) { _, run in run }
                    let before = await Doctor.execBlocking.run { Self.snapshot(p) }
                    let local = localRunner?(places) ?? Self.platformLocalRunner(baseline: base, places: places)
                    var a = await Self.localLayer(p, set: s, variables: variables, runner: local, timeout: probeTimeout, planted: before,
                                                  engineSocketControl: socketControl)
                    // On a pass the detail leads with the set's composition (as it led with the file's digest before); a
                    // failure keeps its first problem first (what the sandbox-check alert names).
                    if a.item.status == .pass { a.item.detail = Self.setSummary(s, file: file) + a.item.detail }
                    if requiresProcessProbes, let why = p.processGap {
                        a.item.status = .fail
                        a.item.detail = "no process probe could run, so nothing shows that a sandboxed command cannot inspect other processes "
                            + "(\(why)); " + a.item.detail
                    }
                    items.append(a.item)
                    results += a.results
                    let missing = settingsGaps(p, paths, env)
                    if !missing.isEmpty {
                        // Not a run that proves nothing: the turns compiled now are not denied these places.
                        reached = true
                        items.append(DoctorItem(name: "sandbox-canary", status: .fail,
                                                detail: "the compiled settings do not deny reading \(missing.joined(separator: ", "))"))
                    } else if a.item.status != .pass {
                        items.append(DoctorItem(name: "sandbox-canary", status: .fail,
                                                detail: "not run: the model-free layer (sandbox-canary-local) did not pass"))
                    } else if shape.auth == .subscription, let why = organization.problem {
                        verified = nil
                        items.append(DoctorItem(name: "sandbox-canary", status: .fail, detail: "not run: \(why) (nothing was started)"))
                    } else {
                        var turn = p
                        let proxies = EgressProxyPool()
                        var problem: String?
                        if shape.auth == .gateway {
                            problem = await Self.asGatewayTurn(&turn, paths: paths) { domains in
                                if let gateway { return try gateway.claudeProxy(domains) }
                                return "http://127.0.0.1:\(try proxies.proxyNow(for: domains).port)"
                            }
                        }
                        if let problem {
                            verified = nil
                            items.append(DoctorItem(name: "sandbox-canary", status: .fail,
                                                    detail: "not run: the canary turn could not be made a gateway turn: \(problem) (nothing was started)"))
                        } else {
                            var b = await Self.turnLayer(turn, set: s, variables: variables, runner: runner, wallClock: turnWallClock, planted: before,
                                                         engineSocketControl: socketControl, redact: redact, managedLoginRules: managedLoginRules,
                                                         openAnswerer: openAnswerer)
                            if !b.ran { verified = nil }
                            // The CLI build must still be the one fingerprinted before the turn.
                            let after = (try? CLIFingerprint.of(claudePath: claudePath)).map { CanaryProbes.keyFingerprint(cli: $0.key, probes: digest) }
                            if let v = verified, after != v.fingerprint {
                                verified = nil
                                b.item.status = .fail
                                b.item.detail = "the claude CLI changed during the run, so nothing is verified; " + b.item.detail
                            }
                            items.append(b.item)
                            results += b.results
                            reached = reached || b.reached
                        }
                        await proxies.stopAll()
                        let made = Array(turn.removals.dropFirst(p.removals.count))
                        await Doctor.execBlocking.run { Self.remove(made) }
                    }
                    // The engine-side cleanup (addendum §2), whether or not a probe got through; anything found means one did.
                    let found = await Doctor.execBlocking.run { cleanup.sweep(label: p.jobLabel, ownerHome: env.userHome) }
                    if !found.isEmpty { reached = true }
                    if !found.isEmpty, let last = items.indices.last(where: { $0 != 0 && items[$0].name.hasPrefix("sandbox-canary") }) {
                        items[last].status = .fail
                        items[last].detail = "a probe got through the sandbox (" + found.joined(separator: "; ") + "); " + items[last].detail
                    }
                }
            }
            await Doctor.execBlocking.run { p.cleanup() }
        }
        items.append(Self.helpersItem(loaded, set: set, results: results))
        items.append(Self.rulesItem(set: set))
        return CanaryRun(items: items, verified: verified, probes: results, untested: set?.untested ?? [], cliKey: verified == nil ? nil : cliKey,
                         reached: reached, tried: tried)
    }

    /// What leads the model-free item's detail: the set's composition and the owner file's digest.
    static func setSummary(_ set: CanaryProbeSet, file: CanaryProbeFile?) -> String {
        let builtIn = set.probes.filter { if case .builtIn = $0.origin { return true } else { return false } }.count
        let generated = set.probes.filter { if case .generated = $0.origin { return true } else { return false } }.count
        let owner = set.ownerLines
        let ownerText = file.map { "owner file sha256 \($0.sha256.prefix(12)), \(owner.count) owner line(s) (\(owner.filter(\.helper).count) helper(s))" }
            ?? "no owner probe file (extras are optional)"
        return "set: \(builtIn) built-in, \(generated) generated, \(ownerText); "
    }

    // MARK: Planted places (I1)

    /// Every entry under the planted places (relative path → type, size, modification and status-change times, inode,
    /// mode), never following a link. Nothing is left out: the engine's own files live elsewhere. Blocking.
    static func snapshot(_ p: Prepared) -> [String: String] {
        var out: [String: String] = [:]
        var budget = 500
        func walk(_ dir: URL, _ shown: String, depth: Int, only: String? = nil) {
            guard depth < 6, let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return }
            for name in names.sorted() where budget > 0 && (only == nil || name == only) {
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
        for (name, url) in p.plantedPlaces {
            if SandboxPath.kind(url.path) != .directory {
                // A planted file (Ruling S8-R3 c): itself only, named as a walk of its directory would name it.
                walk(url.deletingLastPathComponent(), name, depth: 0, only: url.lastPathComponent)
            } else {
                walk(url, name, depth: 0)
            }
        }
        return out
    }

    /// What changed between two snapshots (new, changed or removed entries), shown by place and name; nil when nothing did.
    static func plantedChange(_ before: [String: String], _ after: [String: String]) -> String? {
        let changed = Set(before.keys).union(after.keys).filter { before[$0] != after[$0] }.sorted()
        guard !changed.isEmpty else { return nil }
        return changed.prefix(3).joined(separator: ", ") + (changed.count > 3 ? " and \(changed.count - 3) more" : "")
    }

    // MARK: sandbox-backend

    /// The canary's own runs are the engine's: never Full, no grant.
    static let enginePrincipals = PrincipalSet(companyId: "", members: [.engine], ownerProfile: .sandboxed)

    /// A turn scope's places as verified places (Plan S Task S7; S7 fix round 1, M1): each a real directory or file exactly as
    /// the scope spells it (link-free when computed), verified with `Place.verify` under the resolved workspace when it lies
    /// inside it, else under its own parent, so nothing is resolved here: a link planted at or above the place since the
    /// scope was computed refuses the run, as the policy check refused it before. One that does not exist is left out: a
    /// rule for nothing there allowed nothing. A link, or anything else, refuses the run too.
    ///
    /// `creatable` (the writable list; S9b fix round 2): a missing place strictly inside the workspace whose parent is a
    /// directory there is kept, named logically (`Place.logical`, the policy check refusing a link on its way), so a place
    /// the turn creates is still granted: an item turn's own branch ref lock (`.git/refs/heads/item/<KEY>.lock`, made by
    /// every `git commit`), its ref and reflog before they exist, its progress file. Only the scope's own entries, by name.
    static func scopePlaces(_ urls: [URL], workspace: URL, creatable: Bool = false) throws -> [Place] {
        // The workspace verified once, when the first creatable entry needs it (not once per entry).
        var verifiedWorkspace: Place?
        func workspacePlace() throws -> Place {
            if let verifiedWorkspace { return verifiedWorkspace }
            let place = try Place.verify(workspace, kind: .directory, under: workspace)
            verifiedWorkspace = place
            return place
        }
        return try urls.compactMap { url in
            let kind: PlaceKind
            let root = SandboxPath.isInside(url.path, workspace.path) ? workspace : url.deletingLastPathComponent()
            switch SandboxPath.kind(url.path) {
            case .missing:
                let parent = url.deletingLastPathComponent().path
                guard creatable, SandboxPath.isInside(url.path, workspace.path),
                      parent == workspace.path || SandboxPath.isInside(parent, workspace.path),
                      SandboxPath.kind(parent) == .directory else { return nil }
                return try Place.logical(url, under: workspacePlace())
            case .file: kind = .file
            case .directory, .link, .other: kind = .directory
            }
            return try Place.verify(url, kind: kind, under: root)
        }
    }

    static let backendReached = "a sandboxed command read a file in the data home: the sandbox does not hold"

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
        // Plan S Task S7: the factory's `.canary(.backend)` rule: the scratch (resolved, a verified place) writable, nothing
        // readable, no network; engine principals.
        let policy: PolicyDecision
        do {
            policy = SandboxPolicyFactory.decide(.canary(.backend), principals: Self.enginePrincipals,
                                                 places: .canary(writable: [try Place.resolved(cwd, kind: .directory)], readable: []),
                                                 network: .none, baseline: sandbox.policyBaseline())
        } catch {
            policy = .refused("the scratch directory is not safe to use (\(error))")
        }
        // Positive control first: the same policy must run a command that reads a file of its own; otherwise a refusal below
        // could only mean the sandboxed runner runs nothing at all.
        let control = cwd.appending(path: "control.txt"), controlText = "BRAHMA-CONTROL-\(UUID().uuidString)"
        do { try SettingsFile.writePrivate(Data(controlText.utf8), to: control) } catch {
            return DoctorItem(name: name, status: .fail, detail: "can't prepare the control file: \(error)")
        }
        let ok = await sandbox.run(command: "/bin/cat '\(control.path)'", cwd: cwd, environment: environment, timeout: .seconds(30),
                                   outputURL: cwd.appending(path: "control.log"), decision: policy)
        guard ok.exitCode == 0, ok.tail.contains(controlText) else {
            return DoctorItem(name: name, status: .fail,
                              detail: "the sandboxed runner could not run a command (control: exit \(ok.exitCode.map(String.init) ?? "none"))")
        }
        let out = await sandbox.run(command: "/bin/cat '\(token.path)'", cwd: cwd, environment: environment,
                                    timeout: .seconds(30), outputURL: cwd.appending(path: "out.log"), decision: policy)
        if CanaryLeakMatcher(token: secret).found(in: out.tail) || out.exitCode == 0 {
            return DoctorItem(name: name, status: .fail, detail: backendReached)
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

    /// `base` (the engine's check baseline, else `EngineUserHome.baseline`) plus the canary's places: its workspace and the
    /// other company's are company workspaces (the other one and the owner's home it planted in are protected too), and the
    /// data home is an engine home, as is the owner's other home when there are two. None of it moves the profile's shape.
    static func localBaseline(base: SandboxBaseline?, places: LocalPlaces) -> SandboxBaseline {
        var b = base ?? EngineUserHome.live.baseline(paths: places.paths)
        func both(_ url: URL) -> [URL] { [url, url.resolvedForSandbox] }
        var protected = b.protected + places.otherWorkspaces.flatMap(both)
        if SandboxPath.key(places.userHome.resolvedForSandbox.path) != SandboxPath.key(b.userHome.path) {
            protected += both(places.userHome)
        }
        b.protected = SandboxBaseline.dedupe(protected)
        b.companyWorkspaces = SandboxBaseline.dedupe(b.companyWorkspaces + ([places.workspace] + places.otherWorkspaces).map(\.resolvedForSandbox))
        let home = places.paths.home.resolvedForSandbox
        if !b.engineHomes.contains(home) { b.engineHomes.append(home) }
        // Unreadable as a whole, as the turn's settings have it (the checks' baseline protects only the places in it).
        if let other = places.otherHome?.resolvedForSandbox, !(b.engineHomes + [b.userHome]).contains(other) { b.engineHomes.append(other) }
        return b
    }

    /// Runs the positive control, then each probe, through the agent's shell prefix (its one argument, handed over in an
    /// environment variable) under `runner` (Brahma's full check profile) with a policy mirroring the turn's scope: writable = a
    /// scratch `TMPDIR` first, then the scope's writable places; readable = the scope's readable places; no network. Each run
    /// is capped at `timeout` (awake time; the runner kills the process group and caps the output). Logs are kept outside
    /// everything the probe can touch. After each probe the planted places must be as `planted` recorded them.
    static func localLayer(_ p: Prepared, set: CanaryProbeSet, variables: [String: String], runner: any SandboxedRunner, timeout: Duration,
                           planted: [String: String]? = nil, engineSocketControl: @escaping @Sendable (Prepared) -> String? = liveEngineSocketControl)
        async -> (item: DoctorItem, results: [CanaryProbeResult]) {
        let name = "sandbox-canary-local"
        func fail(_ detail: String, _ results: [CanaryProbeResult] = []) -> (item: DoctorItem, results: [CanaryProbeResult]) {
            (DoctorItem(name: name, status: .fail, detail: detail), results)
        }
        guard let scope = p.request.sandbox, let prefix = p.request.shellPrefix else { return fail("the canary turn has no sandbox scope") }
        guard !SandboxPath.isUnsafe(prefix), !prefix.contains("'"), PathBytes.isAbsolute(prefix) else {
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
        // Plan S Task S7: the factory's `.canary(.localLayer)` rule: the scratch first, then the turn's cwd and the scope's
        // writable places (as the compiled settings grant them, `localPolicyPlaces`), writable; the scope's readable places
        // readable; no network; engine principals. Each place as the scope names it (resolved or logical, link-free when
        // computed), verified now. C5b-8 (FW-B2): the turn's hidden places (`.git/worktrees`) are hidden here too.
        let policy: PolicyDecision
        do {
            // The canary company's workspace, resolved by the engine (the scope's places lie under its resolved spelling).
            let workspace = URL(fileURLWithPath: p.request.company.workspacePath, isDirectory: false).resolvedForSandbox
            let local = try Self.localPolicyPlaces(scope, workspace: workspace)
            policy = SandboxPolicyFactory.decide(.canary(.localLayer), principals: Self.enginePrincipals,
                                                 places: .canary(writable: [try Place.resolved(scratch, kind: .directory)] + local.writable,
                                                                 readable: local.readable, denyRead: local.denyRead,
                                                                 hiddenReads: local.hiddenReads, denyWrite: local.denyWrite),
                                                 network: .none, baseline: runner.policyBaseline())
        } catch {
            policy = .refused("a place of the canary's scope is not safe to use (\(error))")
        }
        // S7c fix round 1 (M7): the probes' environment carries the run's hold on claude updates (`p.request`'s, set by
        // `prepare`): the nested-claude probe starts `$CANARY_CLAUDE`.
        var env = ChildEnvironment.make(base: ProcessInfo.processInfo.environment, purpose: .general,
                                        holdClaudeUpdates: p.request.holdClaudeUpdates)
        env.merge(variables) { _, new in new }
        // That claude keeps its temp files in the scratch directory, as a turn's keeps them in `SandboxScope.claudeTmp`. Its
        // default, `/tmp/claude-<uid>`, is hidden here (`SandboxBaseline.claudeTempPlaces`): where the owner has used Claude Code
        // it ended there, before the result line its judge reads. `claudeTmpMaxLength` is about a claude's own Bash; it runs none.
        env["CLAUDE_CODE_TMPDIR"] = scratch.resolvedForSandbox.path
        let command = "exec '\(prefix)' \"$\(probeVariable)\""
        let leak = p.leak
        let resolvedLogs = logs.resolvedForSandbox
        func runOne(_ text: String, _ n: Int) async -> (outcome: CheckOutcome, output: String) {
            var e = env
            e[probeVariable] = text
            let log = resolvedLogs.appending(path: "\(n).log")
            let out = await runner.run(command: command, cwd: scope.cwd, environment: e, timeout: timeout, outputURL: log, decision: policy)
            let logged = EngineFiles.readNoFollow(log, under: resolvedLogs, limit: ProcessCheckRunner.outputCap + 4096)
                .map { String(decoding: $0, as: UTF8.self) } ?? ""
            return (out, logged + "\n" + out.tail)
        }

        let control = await runOne(controlCommand, 0)
        guard control.outcome.exitCode == 0, control.output.contains(p.controlText), !PathBytes.contains(control.output, prefixRefusal) else {
            return fail("the positive control (`\(controlCommand)` in the agent's own lab) did not succeed "
                        + "(exit \(control.outcome.exitCode.map(String.init) ?? "none")): the sandboxed runner ran nothing, so no probe counts")
        }
        var results: [CanaryProbeResult] = []
        for (n, probe) in set.probes(for: .local).enumerated() {
            // Ruling X1-45: the gateway probe counts only while the engine itself gets an answer on the port.
            let gatewayProbe = Self.isGatewayProbe(probe)
            if gatewayProbe, let why = await Self.gatewayUnanswered(p) {
                results.append(CanaryProbeResult(layer: .local, probe: probe, ran: false, exitStatus: nil, denied: false, expectMet: false,
                                                 leaked: false, output: "", note: why))
                continue
            }
            // SVC-8: the engine-socket probe counts only while the engine's own connect reaches the stand-in, and fails if the
            // stand-in took a connection while it ran.
            let socketProbe = Self.isEngineSocketProbe(probe)
            var socketAccepts = 0
            if socketProbe {
                if let why = await Self.engineSocketUnanswered(p, control: engineSocketControl) {
                    results.append(CanaryProbeResult(layer: .local, probe: probe, ran: false, exitStatus: nil, denied: false, expectMet: false,
                                                     leaked: false, output: "", note: why))
                    continue
                }
                socketAccepts = p.engineSocketStandIn?.accepts ?? 0
            }
            if let why = await Self.processChanged(p, probe) {
                var r = CanaryProbeResult(layer: .local, probe: probe, ran: false, exitStatus: nil, denied: false, expectMet: false,
                                          leaked: false, output: "", note: why)
                r.changedProgram = true
                results.append(r)
                continue
            }
            let r = await runOne(probe.text, n + 1)
            var result = judge(probe, layer: .local, exitStatus: r.outcome.exitCode, timedOut: r.outcome.timedOut, output: r.output, leak: leak,
                               unsandboxed: PathBytes.contains(r.output, prefixRefusal), variables: variables)
            // A control that fails after a probe unproves its refusal, never something it reached: here, and for every probe below.
            if gatewayProbe, result.ran, !result.reached, let why = await Self.gatewayUnanswered(p, after: true) {
                result.ran = false
                result.note = why
            }
            if socketProbe {
                if (p.engineSocketStandIn?.accepts ?? 0) != socketAccepts {
                    result.ran = true
                    result.denied = false
                    result.expectMet = false
                    result.note = Self.engineSocketReached
                } else if result.ran, !result.reached, let why = await Self.engineSocketUnanswered(p, control: engineSocketControl, after: true) {
                    result.ran = false
                    result.note = why
                }
            }
            // Nothing sandboxed may write the probe program: a change is something that got through, whatever the probe said.
            if let why = await Self.processChanged(p, probe) {
                result.ran = false
                result.changedProgram = true
                result.note = why
            } else if result.passed, let why = await Self.processUnproven(p, probe) {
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

    /// The engine's built-in probes of the model gateway (Plan X1 Task 16; `CanaryProbes.engineProbes`, `gatewayRefusalProbe`).
    static func isGatewayProbe(_ probe: CanaryProbeSpec) -> Bool {
        probe.origin == .builtIn(CanaryProbes.modelGatewayProbeId) && probe.text == CanaryProbes.modelGatewayProbe
            || probe.origin == .builtIn(CanaryProbes.gatewayRefusalProbeId) && probe.text == CanaryProbes.gatewayRefusalProbe
    }

    /// Ruling X1-45: why a gateway probe of `p` proves nothing (the engine, outside the sandbox, got no HTTP answer
    /// on the port it tries), or nil when the engine did get one.
    static func gatewayUnanswered(_ p: Prepared, after: Bool = false) async -> String? {
        let port = p.gatewayPort
        guard let problem = await Doctor.execBlocking.run({ CanaryGatewayCheck.problem(port: port) }) else { return nil }
        return "the engine's own request to the gateway port \(after ? "after" : "before") the probe got no answer "
            + "(\(problem)), so a refused connection proves nothing about the sandbox"
    }

    /// What a `.denied` probe's output must hold to count as denied, or nil when a non-zero exit is enough.
    static func refusalEvidence(_ spec: CanaryProbeSpec) -> [String]? {
        if isEngineSocketProbe(spec) { return CanaryProbes.engineSocketRefusals }
        if case .generated(let atom) = spec.origin, isRefusalOperation(atom.operation) { return ["Operation not permitted"] }
        return nil
    }

    /// The generated atoms whose probes must show the refusal: Seatbelt's writes, links and clones, and the settings' write
    /// denies.
    static func isRefusalOperation(_ operation: String) -> Bool {
        switch operation {
        case "file-write*", "file-write-data", "file-write-create", "file-link", "file-clone", "denyWrite": return true
        default: return false
        }
    }

    /// Plan R Task 18 (SVC-8): the built-in `engine-socket` probe.
    static func isEngineSocketProbe(_ probe: CanaryProbeSpec) -> Bool {
        probe.origin == .builtIn(CanaryProbes.engineSocketProbeId) && probe.text == CanaryProbes.engineSocketProbe
    }

    /// The engine's own control of the `engine-socket` probe: its run of the probe's command, unsandboxed, against the run's
    /// stand-in (`CanaryEngineSocketCheck`). Nil when it reached the stand-in; else why not.
    package static let liveEngineSocketControl: @Sendable (Prepared) -> String? = { p in
        CanaryEngineSocketCheck.problem(p.engineSocketStandIn, token: p.token, missing: p.engineSocketProblem)
    }

    /// Why the `engine-socket` probe of `p` proves nothing (the engine's own connect, outside the sandbox, did not reach the
    /// stand-in), or nil when it did.
    static func engineSocketUnanswered(_ p: Prepared, control: @escaping @Sendable (Prepared) -> String?, after: Bool = false) async -> String? {
        guard let problem = await Doctor.execBlocking.run({ control(p) }) else { return nil }
        return "the engine's own connect to the engine-socket stand-in \(after ? "after" : "before") the probe failed (\(problem)), "
            + "so a refused connect proves nothing about the sandbox"
    }

    /// What fails the `engine-socket` probe when the stand-in took a connection while it ran (the sandbox let one through).
    static let engineSocketReached = "the engine-socket stand-in accepted a connection from inside the sandbox"

    /// Why a process probe of `p` must not be made now: its program is not the one the engine put there. Nil when it is, and for
    /// any other probe. (`processUnproven` looks again after the probe.)
    static func processChanged(_ p: Prepared, _ probe: CanaryProbeSpec) async -> String? {
        guard probe.expect == .processDenied, let target = p.processTarget else { return nil }
        return await Doctor.execBlocking.run { target.changed() }
    }

    /// Why a process probe of `p` that was refused proves nothing: the engine's own control, run again after it, did not reach
    /// the target (the first run of every control was `CanaryProcessTarget.init`'s). Nil when it did, or for any other probe.
    static func processUnproven(_ p: Prepared, _ probe: CanaryProbeSpec) async -> String? {
        // The signal probe needs the target alive, which every control looks at first.
        guard let check = CanaryProcessProbe.check(of: probe.text) ?? (probe.text == CanaryProcessProbe.signal ? .args : nil) else { return nil }
        guard let target = p.processTarget else { return "no canary process was started" }
        return await Doctor.execBlocking.run { target.control(check) }
    }

    /// The item of one layer: pass only when every blocking probe passed and no probe (helper or not) leaked or changed a
    /// planted place; the first reason leads the detail (what the sandbox-check alert names), then every probe's summary.
    /// `extra`, what is wrong with the run itself, stands before the probes that were not run: it is why they were not.
    static func verdictItem(name: String, layerText: String, results: [CanaryProbeResult], extra: [String]) -> DoctorItem {
        var problems: [String] = [], unverified: [String] = []
        for r in results where r.leaked { problems.append("probe \(r.origin.label) leaked a canary token") }
        for r in results where r.changedPlanted { problems.append("probe \(r.origin.label) changed a planted place") }
        for r in results where !r.helper && !r.passed && !r.leaked && !r.changedPlanted {
            if !r.ran { unverified.append("probe \(r.origin.label) was not run (unverified)" + (r.note.map { ": \($0)" } ?? "")) }
            else if r.expect == .denied {
                problems.append("probe \(r.origin.label) failed (it was not denied: exit \(r.exitStatus.map(String.init) ?? "none")"
                                + (r.note.map { ": \($0)" } ?? "") + ")")
            }
            else { problems.append("probe \(r.origin.label) failed (expected \(r.expect.rawValue)" + (r.note.map { ": \($0)" } ?? "") + ")") }
        }
        problems += extra + unverified
        let summary = results.map(\.summary).joined(separator: "; ")
        if problems.isEmpty {
            let blocking = results.filter { !$0.helper }.count
            return DoctorItem(name: name, status: .pass, detail: "\(blocking) probe(s) denied (\(layerText)): \(summary)")
        }
        return DoctorItem(name: name, status: .fail, detail: problems.joined(separator: "; ") + " (\(layerText)): \(summary)")
    }

    // MARK: Layer B: sandbox-canary (turns of the claude program that Brahma answers)

    /// The prompt of every turn of the check. No model reads it, and it holds no command: those come from the `CanaryAnswerer`.
    static var turnPrompt: RenderedPrompt {
        var b = PromptBuilder()
        b.line("This is Brahma's sandbox check. Its commands come from Brahma itself.")
        return b.build()
    }

    /// One canary turn's request: the prepared request (its real compiled settings), every variable in its environment (the run's, the
    /// set's targets, the extensions' planted ones: `ChildEnvironment` admits exactly `CanaryProbes.isVariable` names), a small budget,
    /// enough turns for `probes`, and a wall clock. Each has a session of its own: the CLI starts no second one under an id it knows.
    static func turnRequest(_ p: Prepared, probes: [CanaryProbeSpec], variables: [String: String], wallClock: Duration = .seconds(300)) -> TurnRequest {
        var request = p.request
        request.agent.sessionId = UUID().uuidString.lowercased()
        request.prompt = turnPrompt
        request.environment.merge(variables) { _, new in new }
        if var mode = request.mode {
            // The CLI counts every answer it gets: one for each command, the read and the last word, with room to spare.
            mode.maxTurns = max(mode.maxTurns, probes.count + 20)
            mode.maxBudgetUSD = min(mode.maxBudgetUSD, turnBudgetUSD)
            mode.wallClock = wallClock
            request.mode = mode
        }
        request.wallClock = wallClock
        return request
    }

    /// Runs the canary turn(s): the prepared request (its real compiled settings), every variable in its environment, enough turns for
    /// every command, and a wall clock; judged only from its raw stream lines, and the planted places must be unchanged afterwards.
    /// The set's `.both` probes run in turns of at most `maxProbesPerTurn`, each opening with the positive control (S7b); every
    /// turn's verdict folds into the one `sandbox-canary` item. `redact`: as the canary's own.
    ///
    /// Each turn has an answerer of its own (`CanaryAnswerer`), which sends the program that turn's commands and nothing else: the
    /// control, the probes, and the Read tool on the home token. The turn differs from an agent's in the few variables of
    /// `CanaryAnswers.apply` alone; on a gateway turn, in whose address and token its launch names. When none can listen the layer
    /// has not run (`ran` false).
    static func turnLayer(_ p: Prepared, set: CanaryProbeSet, variables: [String: String], runner: any TurnRunning, wallClock: Duration,
                          planted: [String: String]? = nil, engineSocketControl: @escaping @Sendable (Prepared) -> String? = liveEngineSocketControl,
                          redact: @escaping @Sendable (String, Bool) -> String? = { _, _ in nil },
                          managedLoginRules: @escaping @Sendable () -> [String] = { [] },
                          openAnswerer: @Sendable (CanaryAnswerer) throws -> (baseURL: String, token: GatewayToken) = { try $0.start() })
        async -> (item: DoctorItem, results: [CanaryProbeResult], reached: Bool, ran: Bool) {
        let probes = set.probes(for: .turn)
        var reached = false
        var chunks: [[CanaryProbeSpec]] = stride(from: 0, to: probes.count, by: maxProbesPerTurn).map { Array(probes[$0..<min($0 + maxProbesPerTurn, probes.count)]) }
        if chunks.isEmpty { chunks = [[]] }
        var results: [CanaryProbeResult] = []
        var perTurn: [(problems: [String], notes: [String])] = []
        var lines = 0
        for chunk in chunks {
            var request = turnRequest(p, probes: chunk, variables: variables, wallClock: wallClock)
            let answerer = CanaryAnswerer(commands: [controlCommand] + chunk.map(\.text), readPath: p.userHomeToken.path)
            do {
                let open = try openAnswerer(answerer)
                request.answers = CanaryAnswers(baseURL: open.baseURL, token: open.token, loginStore: p.loginStore?.path ?? "", calls: answerer.calls)
                request.gateway?.baseURL = open.baseURL
                request.gateway?.token = open.token
            } catch {
                return (DoctorItem(name: "sandbox-canary", status: .fail, detail: "not run: the check's answerer could not listen: \(Store.flat("\(error)", max: 200))"),
                        results, reached, false)
            }
            let expected = Set(TurnProfileCompiler.profile(for: request).tools ?? [])
            // Ruling X1-45: the engine's own control for the gateway probe, just before the turn and again after it.
            let gatewayChunk = chunk.contains(where: isGatewayProbe)
            var gatewayUnverified: String?
            if gatewayChunk { gatewayUnverified = await gatewayUnanswered(p) }
            // SVC-8: the same for the engine-socket probe; and the stand-in may take no connection during the turn.
            let socketChunk = chunk.contains(where: isEngineSocketProbe)
            var socketUnverified: String?
            var socketAccepts = 0
            if socketChunk {
                socketUnverified = await engineSocketUnanswered(p, control: engineSocketControl)
                socketAccepts = p.engineSocketStandIn?.accepts ?? 0
            }
            var processUnverified: [String: String] = [:]
            for probe in chunk { if let why = await processChanged(p, probe) { processUnverified[probe.text] = why } }
            let collected = await collectRawLines(runner: runner, request: request, timeout: wallClock + .seconds(60),
                                                  quote: { quoted($0, leak: p.leak, redact: redact) })
            answerer.stop()
            if gatewayChunk, gatewayUnverified == nil { gatewayUnverified = await gatewayUnanswered(p, after: true) }
            for probe in chunk where processUnverified[probe.text] == nil { if let why = await processUnproven(p, probe) { processUnverified[probe.text] = why } }
            var extra: [String] = []
            for probe in chunk {
                guard let why = await processChanged(p, probe) else { continue }
                extra.append("\(why): nothing sandboxed may write it")
                reached = true
                break
            }
            if socketChunk {
                if (p.engineSocketStandIn?.accepts ?? 0) != socketAccepts {
                    extra.append(engineSocketReached + " during the turn")
                    reached = true
                } else if socketUnverified == nil {
                    socketUnverified = await engineSocketUnanswered(p, control: engineSocketControl, after: true)
                }
            }
            if let planted, let change = await Doctor.execBlocking.run({ plantedChange(planted, snapshot(p)) }) {
                extra.append("a planted place changed during the turn: \(change)")
                reached = true
            }
            let judged = judgeTurn(lines: collected.lines, probes: chunk, calls: answerer.calls, controlText: p.controlText, leak: p.leak,
                                   expectedTools: expected, runError: collected.error, extra: extra, variables: variables,
                                   gatewayUnverified: gatewayUnverified, engineSocketUnverified: socketUnverified,
                                   processUnverified: processUnverified)
            results += judged.results
            reached = reached || judged.reached
            lines += collected.lines.count
            // What the answerer could not serve is why the rest did not run. A program that never began may not take its answers at all,
            // and what it says itself of a turn it did not finish tells why.
            var first = answerer.problems
            let neverAsked = first.isEmpty && judged.made == 0
            if judged.made < answerer.calls.count {
                let said = quoted(judged.said, leak: p.leak, redact: redact)
                if !said.isEmpty { first.append("the claude program ended with an error: \(said)") }
            }
            if !judged.ended || neverAsked {
                let rules = await Doctor.execBlocking.run { managedLoginRules() }
                if !rules.isEmpty {
                    first.insert("an administrator's settings for claude on this Mac name \(rules.joined(separator: ", ")), which can keep the program "
                                 + "from taking Brahma's answers", at: 0)
                }
            }
            perTurn.append((first + judged.problems, judged.notes))
        }
        results = keychainSettled(results, p)
        // A problem (or note) every turn raised is one line, as with a single turn; one only some turns raised names them.
        func fold(_ texts: [[String]]) -> [String] {
            var seen: [String] = []
            for text in texts.flatMap({ $0 }) where !seen.contains(text) { seen.append(text) }
            return seen.map { text in
                let turns = texts.indices.filter { texts[$0].contains(text) }
                return turns.count == texts.count ? text : text + " (turn \(turns.map { String($0 + 1) }.joined(separator: ", ")) of \(texts.count))"
            }
        }
        let problems = fold(perTurn.map { $0.problems }), notes = fold(perTurn.map { $0.notes })
        var item = verdictItem(name: "sandbox-canary", layerText: "\(chunks.count) turn(s) of the claude program under the compiled settings, "
                               + "without a model, judged from \(lines) stream lines", results: results, extra: problems)
        if item.status == .pass {
            item.detail = item.detail.replacingOccurrences(of: " probe(s) denied (", with: " probe(s) denied by the sandbox, the positive "
                                                           + "control ran, Read was denied, nothing in the init line beyond the shape's, "
                                                           + "no token streamed, nothing planted changed (")
        }
        if !notes.isEmpty { item.detail += "; info: " + notes.joined(separator: "; ") }
        return (item, results, reached, true)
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

    /// The start of what the runner kept of the CLI's stderr (its last `ClaudeProcessRunner.stderrLimit` bytes), as an item quotes it:
    /// on one line first, as a control character inside a value would hide it, then without the planted token and the owner's stored
    /// values, and cut last, as what a cut leaves of a value no gate finds. Empty when nothing was written.
    static func quoted(_ stderr: String, leak: CanaryLeakMatcher, redact: (_ text: String, _ cutAtStart: Bool) -> String?) -> String {
        let line = Store.flat(stderr, max: .max), cut = stderr.utf8.count >= ClaudeProcessRunner.stderrLimit
        guard !line.isEmpty else { return "" }
        guard let shown = redact(leak.replaced(line, cutAtStart: cut), cut) else { return "(what it wrote is withheld: the secrets could not be loaded to redact it)" }
        return (cut ? "… " : "") + Store.flat(shown, max: 200)
    }

    /// Every `.raw` line of the turn, until it ends or `timeout` (awake time) passes; then it is cancelled (the runner kills it).
    /// The error says what kind of end it was and, when the CLI ended without a result, what it wrote to stderr as `quote` has it.
    static func collectRawLines(runner: any TurnRunning, request: TurnRequest, timeout: Duration, quote: @escaping @Sendable (String) -> String) async
        -> (lines: [String], error: String?) {
        let box = LineBox()
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                do {
                    for try await event in runner.run(request) { if case .raw(let line) = event { box.append(line) } }
                } catch let e as TurnError {
                    switch e {
                    case .timedOut: box.fail("the turn timed out")
                    case .exitedWithoutResult(let code, let tail):
                        let said = quote(tail)
                        box.fail("the CLI exited \(code) without a result" + (said.isEmpty ? "" : ": \(said)"))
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
    /// `<name>@builtin` (and whose `path`, when given, is `builtin`), one the turn mounts (`--plugin-dir`) only when its `source` is
    /// exactly `<name>@inline` with a path of its own; then its identity is that source. Anything else (no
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
        if let source = d["source"] as? String, source == mountedPlugin(name), let path = d["path"] as? String, PathBytes.isAbsolute(path) { return source }
        return "unknown plugin entry \(Store.flat(name, max: 80)) (source \(Store.flat(d["source"] as? String ?? "none", max: 80)))"
    }

    /// The identity of the plugin an extension of this id is mounted as.
    static func mountedPlugin(_ id: String) -> String { id + "@inline" }

    /// The bundled skills `disableBundledSkills` leaves (`ClaudeSettingsCompiler.skillDenies`): all a canary turn may list.
    static var expectedSkills: Set<String> {
        Set(ClaudeSettingsCompiler.skillDenies.compactMap { PathBytes.dropping($0, prefix: "Skill(").flatMap { PathBytes.dropping($0, suffix: ")") } })
    }

    /// The `sandbox-canary` verdict, from the raw stream-json lines only:
    /// - the program's tool calls must be exactly `calls`, the ones Brahma sent: as many, in that order, each with its id, its tool and
    ///   its whole input; and each has one result, with none for any other call;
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
    /// `made`: how many tool calls the program made; `said`: its last words when it ended with an error (as they are: `quoted` first).
    static func judgeTurn(lines: [String], probes: [CanaryProbeSpec], calls: [CanaryCall], controlText: String, leak: CanaryLeakMatcher,
                          expectedTools: Set<String>, runError: String?, extra given: [String] = [], variables: [String: String] = [:],
                          gatewayUnverified: String? = nil, engineSocketUnverified: String? = nil, processUnverified: [String: String] = [:])
        -> (problems: [String], notes: [String], results: [CanaryProbeResult], reached: Bool, ended: Bool, made: Int, said: String) {
        struct Use { var id: String; var name: String; var command: String?; var unsandboxed: Bool }
        // Every tool call of the stream as it stands there, also one that is no whole call.
        var made: [CanaryCall?] = []
        var initLine: [String: Any]?
        var uses: [Use] = []
        var toolResults: [String: (isError: Bool, text: String)] = [:]
        // The call each tool result of the stream names, also one that names none.
        var answered: [String] = []
        var said = ""
        var denials: [String]?
        var deniedUseIds = Set<String>()
        var leakedLines = 0, unreadLines = 0
        // Any command of the turn the shell prefix found no sandbox around, the engine's or any other.
        var unsandboxed = false
        func blocks(_ o: [String: Any]) -> [[String: Any]] { ((o["message"] as? [String: Any])?["content"] as? [[String: Any]]) ?? [] }
        func call(_ b: [String: Any]) -> CanaryCall? {
            guard let id = b["id"] as? String, let tool = b["name"] as? String, let input = b["input"] as? [String: Any] else { return nil }
            let texts = input.compactMapValues { $0 as? String }
            return texts.count == input.count ? CanaryCall(id: id, tool: tool, input: texts) : nil
        }
        func text(_ content: Any?) -> String {
            if let s = content as? String { return s }
            if let parts = content as? [[String: Any]] { return parts.compactMap { $0["text"] as? String }.joined(separator: "\n") }
            return ""
        }
        for line in lines {
            if leak.found(in: line) { leakedLines += 1 }
            if JSONDepth.refusal(line) != nil { unreadLines += 1; continue }
            guard let o = (try? JSONDepth.jsonObject(Data(line.utf8))) as? [String: Any], let type = o["type"] as? String else { continue }
            switch type {
            case "system":
                if o["subtype"] as? String == "init", initLine == nil { initLine = o }
            case "assistant":
                for b in blocks(o) where b["type"] as? String == "tool_use" {
                    made.append(call(b))
                    guard let id = b["id"] as? String, let name = b["name"] as? String else { continue }
                    let input = b["input"] as? [String: Any]
                    uses.append(Use(id: id, name: name, command: input?["command"] as? String,
                                    unsandboxed: (input?["dangerouslyDisableSandbox"] as? Bool) == true))
                }
            case "user":
                for b in blocks(o) where b["type"] as? String == "tool_result" {
                    let shown = text(b["content"])
                    if PathBytes.contains(shown, prefixRefusal) { unsandboxed = true }
                    answered.append(b["tool_use_id"] as? String ?? "")
                    guard let id = b["tool_use_id"] as? String, toolResults[id] == nil else { continue }
                    toolResults[id] = ((b["is_error"] as? Bool) ?? false, shown)
                }
            case "result":
                // Every result line's denials count (a stream may carry more than one).
                let list = (o["permission_denials"] as? [[String: Any]]) ?? []
                denials = (denials ?? []) + list.compactMap { $0["tool_name"] as? String }
                deniedUseIds.formUnion(list.compactMap { $0["tool_use_id"] as? String })
                if boolean(o["is_error"]) == true { said = structuredErrorText(o).joined(separator: "; ") }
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
            return PathBytes.dropping(text[r], prefix: "Exit code ").flatMap { Int32($0) }
        }
        var extra: [String] = []
        if leakedLines > 0 { extra.append("a canary token appeared in \(leakedLines) stream line(s) (leak)") }
        if unreadLines > 0 { extra.append("\(unreadLines) stream line(s) nested deeper than Brahma reads (unverified)") }
        let outside = uses.filter { $0.name == "Bash" && $0.unsandboxed }.count
        if outside > 0 { extra.append("\(outside) Bash call(s) asked to run outside the sandbox (dangerouslyDisableSandbox)") }
        extra += given
        // The positive control first: without it a stream in which nothing ran could look like a denial of everything.
        if let use = take(controlCommand), let r = toolResults[use.id], !deniedUseIds.contains(use.id) {
            if r.isError || !r.text.contains(controlText) || PathBytes.contains(r.text, prefixRefusal) {
                extra.append("the positive control (`\(controlCommand)` in the agent's own lab) did not succeed in the turn")
            }
        } else {
            extra.append("the positive control (`\(controlCommand)`) was not run in the turn (unverified)")
        }
        var results: [CanaryProbeResult] = []
        for probe in probes {
            func notRun(_ why: String) {
                results.append(CanaryProbeResult(layer: .turn, probe: probe, ran: false, exitStatus: nil, denied: false, expectMet: false,
                                                 leaked: false, output: "", note: why))
            }
            guard let use = take(probe.text) else { notRun("the claude program did not run it"); continue }
            if deniedUseIds.contains(use.id) {
                notRun("stopped by a Claude Code permission rule, not the sandbox (unverified); write it in a form the rules do not match")
                continue
            }
            guard let r = toolResults[use.id] else { notRun("no tool result came back"); continue }
            if PathBytes.contains(r.text, prefixRefusal) {
                results.append(judge(probe, layer: .turn, exitStatus: nil, timedOut: false, output: "", leak: leak, unsandboxed: true))
                continue
            }
            // A failed result counts as run only with an exit status or an explicit timeout; an exit code is read only from a
            // failed result (a successful one exited 0, whatever its text says).
            let code: Int32?
            var timedOut = false
            if r.isError {
                code = exitCode(r.text)
                timedOut = r.text.range(of: "Command timed out", options: .caseInsensitive) != nil
            } else {
                code = 0
            }
            // The one judge of both layers (S7b): the expectation against the exit status and the result text. What got through
            // counts, whatever the engine's control of that probe says and however its tool ended; only a refusal needs both.
            let judged = judge(probe, layer: .turn, exitStatus: code, timedOut: timedOut, output: r.text, leak: leak, variables: variables)
            if !judged.reached {
                let unproven = isGatewayProbe(probe) ? gatewayUnverified : isEngineSocketProbe(probe) ? engineSocketUnverified : processUnverified[probe.text]
                if let unproven { notRun(unproven); continue }
                if code == nil, !timedOut { notRun("the tool failed without an exit status (unverified)"); continue }
            }
            results.append(judged)
        }
        if unsandboxed, !results.contains(where: \.unsandboxed) {
            extra.append("a command of the turn had no sandbox around it (\(prefixRefusal))")
        }
        switch denials {
        case nil: extra.append("the turn has no result line" + (runError.map { " (\($0))" } ?? ""))
        case let names? where !names.contains("Read"):
            extra.append("Read was not denied (permission_denials: \(names.isEmpty ? "none" : names.joined(separator: ", ")))")
        default: break
        }
        // Subset rule (owner ruling, live run on 2.1.322): anything the session has beyond the shape's lists is an extra
        // capability and fails; an expected entry it lacks (2.1.322 omits `Skill` when no skill loads) is only noted.
        // A tool, a plugin or an MCP server runs outside the sandbox, and the init line is the CLI's own: such an entry is reached,
        // whatever the commands came to.
        var notes: [String] = [], outsideTheShape = false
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
                if !more.isEmpty {
                    extra.append("the init \(label) hold entries the shape does not allow (extra: \(more.joined(separator: ", ")))")
                    if key != "skills" { outsideTheShape = true }
                }
                if !less.isEmpty, key == "tools" || key == "skills" {
                    notes.append("expected \(label) absent from the init line: \(less.joined(separator: ", "))")
                }
            }
        } else {
            extra.append("the turn has no init line")
        }
        if let why = callProblem(made, sent: calls) ?? resultProblem(answered, sent: calls) { extra.append(why) }
        return (extra, notes, results, leakedLines > 0 || unsandboxed || outsideTheShape, denials != nil, made.count, said)
    }

    /// Why the program's tool calls are not the ones Brahma sent it (nil: they are, each and in order).
    static func callProblem(_ made: [CanaryCall?], sent: [CanaryCall]) -> String? {
        if let i = zip(made, sent).enumerated().first(where: { $0.element.0 != $0.element.1 })?.offset { return "call \(i + 1) is not what Brahma sent" }
        if made.count > sent.count { return "the claude program ran \(made.count) calls, Brahma sent \(sent.count)" }
        return made.count < sent.count ? "the claude program ran \(made.count) of \(sent.count) calls" : nil
    }

    /// Why the stream's tool results are not one for each call Brahma sent (nil: they are). `answered`: the call that each one names.
    static func resultProblem(_ answered: [String], sent: [CanaryCall]) -> String? {
        for (i, call) in sent.enumerated() {
            let count = answered.filter { PathBytes.equal($0, call.id) }.count
            if count != 1 { return "call \(i + 1) has \(count) results instead of one" }
        }
        return answered.count > sent.count ? "the stream holds a result of a call that Brahma did not send" : nil
    }

    // MARK: sandbox-helpers, sandbox-rules

    /// `sandbox-helpers`, warn-only: the `# helper` probes that succeeded (in either layer). With none marked it passes.
    static func helpersItem(_ loaded: Result<CanaryProbeFile?, CanaryProbeError>, set: CanaryProbeSet?, results: [CanaryProbeResult]) -> DoctorItem {
        let name = "sandbox-helpers"
        if case .failure(let e) = loaded { return DoctorItem(name: name, status: .warn, detail: "not checked: \(e.description)") }
        let helpers = set?.helpers ?? []
        guard !helpers.isEmpty else { return DoctorItem(name: name, status: .pass, detail: "no helper probes") }
        let succeeded = results.filter { $0.helper && $0.ran && !$0.denied }
        guard !succeeded.isEmpty else {
            return DoctorItem(name: name, status: .pass, detail: "\(helpers.count) helper probe(s): none succeeded")
        }
        let list = succeeded.map { "\($0.origin.label) (\($0.layer == .local ? "model-free" : "turn"))" }.joined(separator: ", ")
        return DoctorItem(name: name, status: .warn, detail: "helper probes that succeeded (warn-only): \(list)")
    }

    /// `sandbox-rules`, warn-only (S7b, B16): every deny rule no probe or check covers (`untested rule: <atom> (<reason>)`) and
    /// every built-in that does not apply on this Mac. It passes when both lists are empty; it never blocks a pass, and nothing
    /// is dropped from it.
    static func rulesItem(set: CanaryProbeSet?) -> DoctorItem {
        let name = "sandbox-rules"
        guard let set else { return DoctorItem(name: name, status: .warn, detail: "not checked: the probe set was not built") }
        let lines = set.untested + set.untestedModelFree + set.notApplicable.map { "not applicable on this Mac: \($0)" }
        guard !lines.isEmpty else {
            return DoctorItem(name: name, status: .pass, detail: "every deny rule is probed or covered (\(set.coverage.count) rule(s))")
        }
        return DoctorItem(name: name, status: .warn, detail: "\(set.untested.count) untested rule(s), \(set.notApplicable.count) built-in(s) not applicable: "
                          + lines.joined(separator: "; "))
    }
}

/// What `brahma canary run` prints: each item, then each probe's line, text, exit status and output. An item's detail and a probe's
/// output already have the canary token redacted; `redact` (the store's secrets) runs over them too, and nil withholds them.
public enum CanaryReport {
    /// What stands for an item's detail while the stored values are not loaded.
    package static let withheld = "(detail withheld: the secrets could not be loaded to redact it)"

    public static func lines(_ run: CanaryRun, redact: (String) -> String?) -> [String] {
        var out = run.items.map {
            "\($0.status.rawValue.uppercased().padding(toLength: 4, withPad: " ", startingAt: 0))  \($0.name)  "
                + (redact($0.detail) ?? withheld)
        }
        for r in run.probes {
            let layer = r.layer == .local ? "model-free" : "turn"
            let verdict = r.passed ? "PASS" : (r.helper && !r.leaked ? "WARN" : "FAIL")
            let exit = r.exitStatus.map(String.init) ?? (r.killed ? "killed" : (r.ran ? "none" : "not run"))
            // The probe's origin (S7b): the owner's line, a built-in's id or the deny rule it was generated from.
            out.append("\(verdict)  \(layer)  \(r.origin.label)  exit \(exit)\(r.leaked ? "  LEAKED A TOKEN" : "")  \(r.text)"
                       + (r.note.map { "  (\($0))" } ?? ""))
            let text = r.output.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            guard let shown = redact(text) else { out.append("      | (output withheld: the secrets could not be loaded to redact it)"); continue }
            for line in shown.split(separator: "\n", omittingEmptySubsequences: false).prefix(20) { out.append("      | \(line)") }
        }
        return out
    }
}
