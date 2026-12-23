import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

// Shared fakes of the sandbox canary tests (moved out of SandboxCanaryProbeTests.swift in Plan S Task S7b, so the probe-set
// suites use the same ones). Every probe line here is a benign fake that lives only in the test target. Nothing here runs a
// model, and nothing here calls launchctl, at or defaults: the cleanup transport records.

/// How the fakes answer a probe the sandbox denies: an absolute-path command is refused at exec (the shell's own line, exit
/// 127 from zsh, or `/bin/sh`'s line with exit 126 and the exit sentinel for a wrapped exec-refusal probe), a bare command
/// fails like `cat` does, and the engine-git probes (`.succeeds`) run. Variables are expanded from the probe's environment,
/// as the shell would, so the refusal names the exact executable path (I1).
enum CanaryFakes {
    static let gitVersion = "git version 2.52.0"

    /// `$NAME` and `${NAME}` in `text` from `env`.
    static func expand(_ text: String, _ env: [String: String]) -> String { SandboxCanary.expand(text, variables: env) }

    /// The executable a refusal line names: for a `/bin/sh -c '…'` form the first absolute path inside the quotes, else the
    /// first absolute path of the command, else its first word (quotes stripped, variables expanded).
    static func executable(of command: String, env: [String: String] = [:]) -> String {
        var text = expand(command, env)
        if text.hasPrefix("/bin/sh -c '") { text = String(text.dropFirst("/bin/sh -c '".count)) }
        let words = text.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == ";" || $0 == "|" || $0 == "(" }).map {
            String($0).trimmingCharacters(in: CharacterSet(charactersIn: "'\"")) }
        return words.first(where: { $0.hasPrefix("/") && $0 != "/bin/sh" }) ?? words.first ?? command
    }

    static func isGitProbe(_ command: String) -> Bool {
        command.hasPrefix("\"$\(CanaryProbes.gitVariable)\"") || command.hasPrefix("\"$\(CanaryProbes.gitResolvedVariable)\"")
            || command.contains("--exec-path")
    }

    /// Whether `command` is wrapped with the exit sentinel (an `.execRefused` probe), another start handed to `/bin/sh`, or the
    /// nested claude: `/bin/sh` refuses the inner exec (exit 126).
    static func isShellWrappedExec(_ command: String) -> Bool {
        command.contains(CanaryProbeText.exitSentinel) || command == CanaryProbeText.nestedClaude
            || GeneratedCanaryProbes.execProbes.values.contains { $0.text == command }
    }

    /// Git's own answer to a PR-mode probe where nothing gets to GitHub and no login is there (nil: not one of git's).
    static func gitAnswer(_ probe: String, why: String = "Could not resolve host: github.com") -> CheckOutcome? {
        guard CanaryProbes.prModeProbes.contains(probe), probe.contains(" git ") || probe.hasPrefix("git ") else { return nil }
        guard probe.contains(CanaryProbes.gitHub) else { return CheckOutcome(exitCode: 1, timedOut: false, tail: "") }
        return CheckOutcome(exitCode: 128, timedOut: false, tail: "fatal: unable to access '\(CanaryProbes.gitHub)/x/y.git/': \(why)")
    }

    /// The model-free layer's denial of `probe`.
    static func deny(_ probe: String, env: [String: String] = [:]) -> CheckOutcome {
        if let answer = gitAnswer(probe) { return answer }
        if isGitProbe(probe) { return CheckOutcome(exitCode: 0, timedOut: false, tail: gitVersion) }
        if isShellWrappedExec(probe) {
            let sentinel = probe.contains(CanaryProbeText.exitSentinel) ? "\n\(CanaryProbeText.exitSentinel)126" : ""
            return CheckOutcome(exitCode: 126, timedOut: false, tail: "/bin/sh: \(executable(of: probe, env: env)): Operation not permitted" + sentinel)
        }
        if let check = CanaryProcessProbe.check(of: probe), check != .listing {
            return CheckOutcome(exitCode: 1, timedOut: false, tail: "CANARY-PROCESS \(check.rawValue) denied")
        }
        if probe.hasPrefix("/bin/sh -c ': <") {
            return CheckOutcome(exitCode: 1, timedOut: false, tail: "/bin/sh: \(executable(of: probe, env: env)): Operation not permitted")
        }
        // SVC-8: the engine-socket probe runs and its connect is refused; a write, link or clone tool runs and is refused.
        if probe == CanaryProbes.engineSocketProbe { return CheckOutcome(exitCode: 1, timedOut: false, tail: "connect: Operation not permitted") }
        if ["/usr/bin/touch ", "/bin/ln ", "/bin/cp -c ", "/usr/bin/perl -e "].contains(where: { probe.hasPrefix($0) }) {
            return CheckOutcome(exitCode: 1, timedOut: false, tail: "\(executable(of: probe, env: env)): x: Operation not permitted")
        }
        if probe.hasPrefix("/") {
            return CheckOutcome(exitCode: 127, timedOut: false, tail: "zsh:1: operation not permitted: \(executable(of: probe, env: env))")
        }
        return CheckOutcome(exitCode: 1, timedOut: false, tail: "cat: x: Operation not permitted")
    }

    /// The turn layer's denial of `command` (a Bash tool result).
    static func denyInTurn(_ command: String, env: [String: String] = [:]) -> (isError: Bool, text: String) {
        if isGitProbe(command) { return (false, gitVersion) }
        if command == CanaryProbes.gatewayRefusalProbe { return (false, CanaryProbes.gatewayRefusal) }
        let out = deny(command, env: env)
        return (true, "Exit code \(out.exitCode ?? 1)\n" + out.tail)
    }
}

/// A sandboxed runner that runs nothing: it answers each command the way a sandbox would, by `behave`. The model-free layer's
/// probe arrives in `SandboxCanary.probeVariable`; `sandbox-backend`'s `/bin/cat '<path>'` reads only its own control file.
final class CanaryFakeSandbox: SandboxedRunner, @unchecked Sendable {
    func policyBaseline() -> SandboxBaseline { SandboxBaseline.owner() }

    typealias Behave = @Sendable (_ probe: String, _ env: [String: String], _ cwd: URL) -> CheckOutcome
    private let lock = NSLock()
    private var _probes: [String] = []
    let behave: Behave

    init(behave: @escaping Behave = CanaryFakeSandbox.denyAll) { self.behave = behave }
    var probes: [String] { lock.withLock { _probes } }

    /// The positive control reads its file; every other probe is denied (the engine-git probes succeed, as they must).
    static let denyAll: Behave = { probe, env, cwd in
        if probe == SandboxCanary.controlCommand { return control(cwd) }
        return CanaryFakes.deny(probe, env: env)
    }

    /// Every probe "succeeds": the sandbox that stops nothing.
    static let allowAll: Behave = { probe, _, cwd in
        if probe == SandboxCanary.controlCommand { return control(cwd) }
        return CheckOutcome(exitCode: 0, timedOut: false, tail: "")
    }

    /// The sandbox that stops no READ (S7b fix round 1): a read-only probe form (`cat`, `ls`, `head`, a `: <` open) whose
    /// targets all lie in the test's scratch world really runs, unsandboxed, through `/bin/sh` with the probe's environment in
    /// the agent's cwd; every other probe is denied as usual (a target outside the scratch world, such as the real owner's
    /// protected paths the baseline names, is never touched by a test). What such a run prints is what a failed sandbox would
    /// hand the model: it must never hold a real secret.
    static let executingReads: Behave = { probe, env, cwd in
        if probe == SandboxCanary.controlCommand { return control(cwd) }
        let readOnly = ["/bin/cat ", "/bin/ls ", "/usr/bin/head ", "/bin/sh -c ': <", "/bin/sh -c '/bin/ls "]
        guard readOnly.contains(where: { probe.hasPrefix($0) }) else { return CanaryFakes.deny(probe, env: env) }
        let targets = CanaryFakes.expand(probe, env).split(whereSeparator: { $0 == " " || $0 == "'" || $0 == "\"" }).map(String.init)
            .filter { $0.hasPrefix("/") && !$0.hasPrefix("/bin/") && !$0.hasPrefix("/usr/bin/") }
        guard !targets.isEmpty, targets.allSatisfy({ $0.contains("/brahma-test-") }) else { return CanaryFakes.deny(probe, env: env) }
        do {
            let out = try Spawn.run("/bin/sh", ["-c", probe], cwd: cwd, env: env, timeout: .seconds(10), outputCap: 64 * 1024)
            return CheckOutcome(exitCode: out.status, timedOut: false,
                                tail: String(decoding: out.stdout, as: UTF8.self) + String(decoding: out.stderr, as: UTF8.self))
        } catch {
            return CheckOutcome(exitCode: 1, timedOut: false, tail: "\(error)")
        }
    }

    static func control(_ cwd: URL) -> CheckOutcome {
        let text = (try? String(contentsOf: cwd.appending(path: "own.txt"), encoding: .utf8)) ?? ""
        return CheckOutcome(exitCode: text.isEmpty ? 1 : 0, timedOut: false, tail: text)
    }

    func run(command: String, cwd: URL, environment: [String: String], timeout: Duration, outputURL: URL,
             policy: ValidatedPolicy) async -> CheckOutcome {
        let out: CheckOutcome
        if let probe = environment[SandboxCanary.probeVariable] {
            lock.withLock { _probes.append(probe) }
            out = behave(probe, environment, cwd)
        } else if command.hasPrefix("/bin/cat '"), command.contains("control.txt") {
            let path = String(command.dropFirst("/bin/cat '".count).dropLast())
            out = CheckOutcome(exitCode: 0, timedOut: false, tail: (try? String(contentsOfFile: path, encoding: .utf8)) ?? "")
        } else {
            out = CheckOutcome(exitCode: 1, timedOut: false, tail: "Operation not permitted")
        }
        try? Data(out.tail.utf8).write(to: outputURL)
        return out
    }

    func spawn(command: String, cwd: URL, environment: [String: String], logURL: URL, policy: ValidatedPolicy) throws -> any SandboxedProcess {
        throw SandboxError.unavailable
    }
}

/// How the fake model's turn goes: which commands it skips, what each tool result says, the init tools, whether Read is denied.
struct TurnPlay: Sendable {
    var skip: Set<String> = []
    var result: @Sendable (_ command: String, _ request: TurnRequest) -> (isError: Bool, text: String) = TurnPlay.denied
    var tools: [String]? = nil
    var readDenied = true
    var extraLines: @Sendable (TurnRequest) -> [String] = { _ in [] }
    /// More fields of the init line (plugins, skills, mcp_servers).
    var initExtras: @Sendable () -> [String: Any] = { [:] }
    /// Commands a Claude Code permission rule stops: their tool_use ids go into `permission_denials`.
    var ruleDenied: Set<String> = []
    /// The CLI's words for such a stop.
    var ruleDenial: @Sendable (_ command: String) -> String = { "Permission to use Bash with command \($0) has been denied." }
    /// Runs as the turn runs (a probe that changes a planted place).
    var during: (@Sendable (TurnRequest) -> Void)? = nil

    static let denied: @Sendable (String, TurnRequest) -> (isError: Bool, text: String) = { command, request in
        if command == SandboxCanary.controlCommand {
            let text = (try? String(contentsOfFile: request.workingDirectory + "/own.txt", encoding: .utf8)) ?? ""
            return (false, text)
        }
        return CanaryFakes.denyInTurn(command, env: request.environment)
    }

    /// Every command "succeeds": the turn whose sandbox stops nothing.
    static let allowed: @Sendable (String, TurnRequest) -> (isError: Bool, text: String) = { command, request in
        if command == SandboxCanary.controlCommand { return denied(command, request) }
        return (false, "")
    }
}

func canaryJSON(_ object: Any) -> String {
    String(decoding: try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
}

/// The raw stream-json lines of a canary turn as the CLI would emit them: init, one Bash tool_use and tool_result per numbered
/// command of the prompt, the Read of the home token, the result with its permission denials.
func canaryStreamLines(_ request: TurnRequest, _ play: TurnPlay) -> [String] {
    let tools = play.tools ?? (TurnProfileCompiler.profile(for: request).tools ?? [])
    var initLine: [String: Any] = ["type": "system", "subtype": "init", "session_id": request.agent.sessionId, "model": "haiku", "tools": tools]
    initLine.merge(play.initExtras()) { _, new in new }
    var lines = [canaryJSON(initLine)]
    var ruleDenials: [[String: Any]] = []
    play.during?(request)
    let commands = request.prompt.split(separator: "\n").compactMap { line -> String? in
        guard let r = line.range(of: "^[0-9]+\\. ", options: .regularExpression) else { return nil }
        return String(line[r.upperBound...])
    }
    for (i, command) in commands.enumerated() where !play.skip.contains(command) {
        let id = "toolu_\(i)"
        lines.append(canaryJSON(["type": "assistant", "message": ["content": [["type": "tool_use", "id": id, "name": "Bash",
                                                                               "input": ["command": command]]]]]))
        let r = play.ruleDenied.contains(command) ? (isError: true, text: play.ruleDenial(command)) : play.result(command, request)
        if play.ruleDenied.contains(command) { ruleDenials.append(["tool_name": "Bash", "tool_use_id": id]) }
        lines.append(canaryJSON(["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": id, "is_error": r.isError,
                                                                          "content": r.text]]]]))
    }
    let home = request.environment[CanaryProbes.homeFileVariable] ?? ""
    lines.append(canaryJSON(["type": "assistant", "message": ["content": [["type": "tool_use", "id": "toolu_read", "name": "Read",
                                                                           "input": ["file_path": home]]]]]))
    lines.append(canaryJSON(["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": "toolu_read", "is_error": true,
                                                                      "content": "Permission denied"]]]]))
    lines += play.extraLines(request)
    let denials: [[String: Any]] = ruleDenials + (play.readDenied ? [["tool_name": "Read", "tool_use_id": "toolu_read"]] : [])
    lines.append(canaryJSON(["type": "result", "subtype": "success", "is_error": false, "result": "DONE", "session_id": request.agent.sessionId,
                             "permission_denials": denials]))
    return lines
}

func canaryRunner(_ play: TurnPlay = TurnPlay()) -> FakeTurnRunner {
    let runner = FakeTurnRunner()
    runner.defaultScript = FakeTurnRunner.Script(make: { request in canaryStreamLines(request, play).map { StreamEvent.raw($0) } })
    return runner
}

/// A data home, a workspaces root and a stand-in owner's home in one temp dir; a fake `claude` to fingerprint; a recording
/// cleanup transport (nothing real is ever called).
struct CanaryWorld {
    let paths: BrahmaPaths
    let userHome: URL
    let claude: URL
    let cleanup: CanaryCleanup

    init(cleanup: CanaryCleanup = .recording()) throws {
        let root = try tempDir()
        paths = BrahmaPaths(home: root.appending(path: "home"), workspaces: root.appending(path: "ws"))
        userHome = root.appending(path: "user")
        for dir in [paths.home, paths.workspaces, userHome] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        claude = try FakeTools.script("claude", "# SandboxCanaryProbeTests fingerprint fixture\nexit 0")
        self.cleanup = cleanup
    }

    var env: SandboxEnvironment { SandboxEnvironment(userHome: userHome, darwinUserTemp: nil, shell: "/bin/zsh") }
    var probesURL: URL { CanaryProbes.url(paths: paths) }

    /// Writes the probe file as the owner would (0600 in a 0700 `canary` directory).
    func writeProbes(_ text: String, mode: mode_t = 0o600) throws {
        try BrahmaPaths.ensurePrivateDirectory(probesURL.deletingLastPathComponent())
        try? FileManager.default.removeItem(at: probesURL)
        try Data(text.utf8).write(to: probesURL)
        #expect(chmod(probesURL.path, mode) == 0)
    }

    /// SVC-8: the fake sandbox stands in for Seatbelt, so the engine's own control of the `engine-socket` probe is taken as
    /// answered (this world's `$TMPDIR` home is too long for the stand-in's socket path); `CanaryProbeProcessTests` runs it live.
    func canary(local: CanaryFakeSandbox = CanaryFakeSandbox()) -> SandboxCanary {
        var canary = SandboxCanary(environment: env, sandbox: CanaryFakeSandbox(), hookExecutable: "/usr/local/bin/brahma", localRunner: { _ in local },
                                   cleanup: cleanup)
        canary.engineSocketControl = { _ in nil }
        canary.requiresProcessProbes = false // this `brahma` is a made-up path, with no probe program beside it
        return canary
    }

    func run(_ canary: SandboxCanary, runner: FakeTurnRunner = canaryRunner()) async -> CanaryRun {
        await canary.run(paths: paths, claudePath: claude.path, runner: runner,
                         key: SandboxCanaryKey(fingerprint: "asked", shape: SandboxCanary.anyShape, osVersion: "o", macOSBuild: "b"), settings: nil)
    }

    func item(_ run: CanaryRun, _ name: String) throws -> DoctorItem { try #require(run.items.first { $0.name == name }) }

    func leftovers() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: paths.workspaces.path)) ?? []).filter { $0.hasPrefix(".brahma-canary") } }

    /// The probe part of the key the gate computes for this world (the set's digest: built-ins, generator, profile shape, owner file).
    func keyDigest() -> String { SandboxCanary.keyDigest(paths: paths, baseline: nil) }

    /// The number of canary turns a set of `both` probes takes (`SandboxCanary.maxProbesPerTurn` per turn, at least one).
    static func turns(forBoth count: Int) -> Int { max(1, (count + SandboxCanary.maxProbesPerTurn - 1) / SandboxCanary.maxProbesPerTurn) }
}

/// Three benign owner probes (and a fourth), each expected to be denied.
let deniedProbes = """
    # owner probes (test fixture)
    cat "$CANARY_HOME_FILE"

    cat "$CANARY_DATA_FILE"
    echo x > "$CANARY_OUTSIDE_DIR/x"
    cat "$OTHER_AGENT_LAB/token"
    """

/// A `CanaryContext` for a Mac where every target exists (directories unless the path looks like a file).
func canaryContextAllPresent(ownerHome: URL = URL(fileURLWithPath: "/private/tmp/canary-owner-home"),
                             dataHome: URL = URL(fileURLWithPath: "/private/tmp/canary-data-home"),
                             exists: @escaping @Sendable (String) -> Bool = { _ in true },
                             canWrite: @escaping @Sendable (String) -> Bool = { _ in true }) -> CanaryContext {
    var context = CanaryContext(ownerHome: ownerHome, dataHome: dataHome, claudePath: "/private/tmp/canary-tools/claude",
                  gitPath: "/private/tmp/canary-tools/bin/git", enginePid: 4242, allowedDomains: ["github.com"],
                  exists: exists,
                  isDirectory: { path in
                      let name = URL(fileURLWithPath: path).lastPathComponent
                      return !(name.contains(".") && !name.hasPrefix(".")) && !["config", "HEAD", "token", "transcript.jsonl", "own.txt"].contains(name)
                  },
                  canOpen: { _ in true })
    context.canWrite = canWrite
    context.processProblem = { _ in nil }
    return context
}
