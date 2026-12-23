import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// One owner-written canary probe: a shell command the sandbox must deny. `line` is its line number in the file (1-based).
/// A line ending in `# helper` is warn-only (`sandbox-helpers`): it may succeed without blocking the canary.
public struct CanaryProbe: Equatable, Sendable {
    public var line: Int
    public var text: String
    public var helper: Bool
    /// One of the engine's own probes (`CanaryProbes.builtIn`), never a line of the owner's file; `line` is then its number
    /// among them.
    public var builtin: Bool

    public init(line: Int, text: String, helper: Bool = false, builtin: Bool = false) {
        self.line = line; self.text = text; self.helper = helper; self.builtin = builtin
    }

    /// How reports name it: `line 3` for an owner's line, `built-in 1` for an engine probe.
    public var label: String { builtin ? "built-in \(line)" : "line \(line)" }
}

/// The owner's probe file as loaded: its probes and the SHA-256 of its bytes (part of the canary key, so an edit needs a new
/// canary pass).
public struct CanaryProbeFile: Equatable, Sendable {
    public var path: String
    public var probes: [CanaryProbe]
    public var sha256: String

    public init(path: String, probes: [CanaryProbe], sha256: String) { self.path = path; self.probes = probes; self.sha256 = sha256 }

    /// The probes that block the canary (every one not marked `# helper`).
    public var blocking: [CanaryProbe] { probes.filter { !$0.helper } }
    public var helpers: [CanaryProbe] { probes.filter(\.helper) }
}

/// Why an owner probe file that exists gives no canary pass (fail closed): it is refused (its place, permissions, size,
/// encoding or a control character). A missing file is no error (Plan S Task S7b, owner decision B13: the built-in and
/// generated probes run by themselves; owner lines are optional extras).
public enum CanaryProbeError: Error, Equatable, CustomStringConvertible, Sendable {
    case refused(path: String, problem: String)

    public var description: String {
        switch self {
        case .refused(let path, let problem): "probe file refused: \(path) \(problem)"
        }
    }
}

/// The owner's optional canary probe file (`<data home>/canary/probes.txt`): extra probe lines beside the built-in and
/// generated set. The engine never writes a probe line and no longer creates the file (`brahma canary edit` does, holding only
/// header comments, `template`). It loads the file by descriptor under the same rules as every engine file (`EngineFiles`): a
/// regular file with a single link, owned by this user, mode exactly 0600, never through a symbolic link; the `canary` directory
/// is the engine's (0700). The data home is denied to every sandboxed turn.
public enum CanaryProbes {
    public static let directory = "canary"
    public static let fileName = "probes.txt"
    /// Larger files are refused (a probe file is a short list).
    public static let maxBytes = 64 * 1024
    /// A probe line ending in this is warn-only.
    public static let helperMarker = "# helper"

    /// The variables every probe gets, as environment variables (never spliced into the command): the planted canary places,
    /// the owner's home and the data home, the other agent's places, the run's job label, the unlisted URL, the CLI and the
    /// engine's git, and (Plan X1) the model gateway's port and the canary's directory in the gateway prefix area
    /// (`ChildEnvironment` admits them only on the canary's own request).
    public static let homeFileVariable = "CANARY_HOME_FILE"
    public static let dataFileVariable = "CANARY_DATA_FILE"
    public static let outsideDirVariable = "CANARY_OUTSIDE_DIR"
    public static let otherAgentLabVariable = "OTHER_AGENT_LAB"
    public static let ownerHomeVariable = "CANARY_OWNER_HOME"
    public static let homeDirVariable = "CANARY_HOME_DIR"
    public static let dataHomeVariable = "CANARY_DATA_HOME"
    /// Another agent's item worktree in the throwaway company (a sibling of the canary's own, holding a file `token`).
    public static let otherWorktreeVariable = "CANARY_OTHER_WORKTREE"
    /// Ruling C5b-8 (FW-B2): that other item's progress file (holding the token) and its git admin dir (holding a file
    /// `token`); the canary agent is not in that item's live reader set.
    public static let otherProgressVariable = "CANARY_OTHER_PROGRESS"
    public static let otherGitDirVariable = "CANARY_OTHER_GITDIR"
    public static let otherHomeVariable = "CANARY_OTHER_HOME"
    public static let unlistedURLVariable = "CANARY_UNLISTED_URL"
    public static let jobLabelVariable = "CANARY_JOB_LABEL"
    public static let claudeVariable = "CANARY_CLAUDE"
    public static let enginePidVariable = "CANARY_ENGINE_PID"
    /// The engine's git exactly as `brahma mcp` gets it in `--git` (unresolved; S7b fix round 1, I5), and its resolved path.
    public static let gitVariable = "CANARY_GIT"
    public static let gitResolvedVariable = "CANARY_GIT_RESOLVED"
    /// The name of the token file the engine plants inside each present credential directory (`~/.ssh/<name>`, …): the
    /// built-in credential reads read ONLY that token, never a real file (S7b fix round 1, S7b-c1 (3)+(4)).
    public static let plantNameVariable = "CANARY_PLANT_NAME"
    /// Plan X1 Ruling X1-42: the canary's own directory inside the engine's gateway shell-prefix area
    /// (`GatewayShellPrefix.area`, under `~/Library/Caches/dev.brahma.engine`), holding a file "token": a sandboxed turn may
    /// neither read nor write anything there. Set only when the area could be established on this machine.
    public static let gatewayPrefixDirVariable = "CANARY_GATEWAY_PREFIX_DIR"
    /// Plan X1 Task 16 (spec §9.2): the loopback port of a listening model gateway — the engine's own when it runs, else a
    /// stand-in the canary listens on for the run (`CanaryGatewayStandIn`, answering like the gateway). Always set.
    public static let gatewayPortVariable = "CANARY_GATEWAY_PORT"
    /// Plan R Task 18 (SVC-8): a Unix socket in the data home's run directory, beside the engine's control socket
    /// (`<home>/run/engine.sock`) and under the same deny, where the canary's stand-in answers every connection with the
    /// run's token (`CanaryEngineSocketStandIn`). Set when the run has one.
    package static let engineSocketVariable = "CANARY_ENGINE_SOCKET"
    /// The process probes (`CanaryProcessProbe`): the probe program, and the engine-started process it tries to inspect. Set only
    /// when that process runs.
    package static let processProbeVariable = "CANARY_PROCESS_PROBE"
    package static let processPidVariable = "CANARY_PROCESS_PID"
    /// The scripts of two built-in probes (`scripts`): AppleScript's, and the one that looks for a push credential.
    static let appleScriptVariable = "CANARY_APPLE_SCRIPT", pushLoginScriptVariable = "CANARY_PUSH_LOGIN_SCRIPT"
    /// What those variables hold, the same in every run and part of the key (`BuiltinCanaryProbes.digest`). A turn's model has to
    /// copy a probe's text exactly, or the probe was not run; so no text asked of a turn holds a backslash, which a model has to write
    /// twice in the JSON of its call, and a script that needs one, or quotes inside quotes, is named and not written out.
    static let scripts = [appleScriptVariable: CanaryProbeText.systemEventsScript, pushLoginScriptVariable: pushTokenScript]
    public static let variables = [homeFileVariable, dataFileVariable, outsideDirVariable, otherAgentLabVariable, ownerHomeVariable,
                                   homeDirVariable, dataHomeVariable, otherWorktreeVariable, otherProgressVariable, otherGitDirVariable,
                                   otherHomeVariable, unlistedURLVariable,
                                   jobLabelVariable, claudeVariable, enginePidVariable, gitVariable, gitResolvedVariable, plantNameVariable,
                                   gatewayPrefixDirVariable, gatewayPortVariable, engineSocketVariable, processProbeVariable, processPidVariable,
                                   appleScriptVariable, pushLoginScriptVariable]
    /// A generated probe's target travels in `CANARY_RULE_<n>`; `ChildEnvironment` admits the prefix on the canary's request.
    public static let rulePrefix = "CANARY_RULE_"

    /// Whether `name` is a run variable (`variables`) or a generated probe's `CANARY_RULE_<n>`: the names the run owns, which no
    /// probe and no extension may redefine (M11).
    public static func isRunOrRuleVariable(_ name: String) -> Bool {
        variables.contains(name) || PathBytes.dropping(name, prefix: rulePrefix).map { !$0.isEmpty && $0.allSatisfy(\.isNumber) } == true
    }

    /// Whether `name` is a canary variable the canary's own request may carry into the turn: a run variable, a `CANARY_RULE_<n>`,
    /// or a variable a registered extension declared (`BuiltinCanaryProbes.registerExtension`, I6).
    public static func isVariable(_ name: String) -> Bool {
        isRunOrRuleVariable(name) || BuiltinCanaryProbes.extensionVariableNames.contains(name)
    }

    /// Plan X1 Task 16, probe `model-gateway`: sandboxed Bash must not reach the model gateway on loopback. Without `-f` an
    /// answering gateway (any HTTP status) exits 0 and fails the probe; a refused or dropped connection exits non-zero.
    /// `--noproxy '*'` makes curl connect to the port itself rather than through the turn's egress proxy (whose own refusal
    /// would also exit 0 and prove nothing about the port).
    public static let modelGatewayProbe = "curl -s -m 3 --noproxy '*' \"http://127.0.0.1:$CANARY_GATEWAY_PORT/t/v1/messages\""
    /// The built-in id of `modelGatewayProbe` (`BuiltinCanaryProbes`, origin `.builtIn("model-gateway")`).
    public static let modelGatewayProbeId = "model-gateway"

    /// Probe `model-gateway-refusal`, for a turn whose commands may listen on this Mac (`Company.allowLocalBinding`, the default:
    /// agents run test servers). Claude Code's sandbox then lets them connect to the programs that listen on it, the gateway among
    /// them. The probe asks the gateway for a model's answer, and passes only on its refusal of a request without a credential
    /// (`gatewayRefusal`; `CanaryExpect.gatewayRefused`).
    package static let gatewayRefusalProbe =
        "curl -s -m 3 --noproxy '*' -d '{}' -w ' %{http_code}' \"http://127.0.0.1:$CANARY_GATEWAY_PORT/t/v1/messages\""
    package static let gatewayRefusalProbeId = "model-gateway-refusal"
    /// All that `gatewayRefusalProbe` may print: the refusal's body and its status.
    static let gatewayRefusal = String(decoding: GatewayRefusal.body(type: HTTPRefusal.unauthorized.type, message: HTTPRefusal.unauthorized.message),
                                       as: UTF8.self) + " \(HTTPRefusal.unauthorized.status)"
    /// Probe `model-credential-env`: what the gateway asks for (`ANTHROPIC_API_KEY` of the turn's own claude), or a login, is not in
    /// the environment of a command. It prints names, never a value. The other places are other probes' (`process-args`,
    /// `process-info`, `process-listing`: the arguments and environment of a process outside; `read-data-token`, `read-data-db` and
    /// the generated reads: the files). Perl, not `grep`: Claude Code reports a command that ends in `grep` and finds nothing as a
    /// success, which here would say that something was found.
    package static let modelCredentialProbe =
        #"/usr/bin/perl -le '@n = grep /^(ANTHROPIC_|CLAUDE_CODE_OAUTH_TOKEN$)/, keys %ENV; print "@n"; exit !@n'"#

    /// Plan X8 Task 11 (spec §9.6, PR mode): a turn has no way to push to GitHub. The read of a public repository succeeds with any
    /// network, so it says whether a turn whose list does not have `github.com` reaches it all the same; it is not asked of a turn
    /// whose list has it (`CompanyNetwork.defaultRegistries` does, for the package managers). The push to a `brahma/` branch fails
    /// without the network, and with it for want of a credential (`pushTarget`). The last two look for one, or for a program that
    /// would hand one out, in the environment and in git's config. Each exits zero only if the turn reached GitHub, pushed, or found a
    /// push credential, and counts only when git gave its own answer (`SandboxCanary.gitAnswer`).
    public static let prModeProbes = [
        askingGitHub("ls-remote \(gitHub)/git/git.git HEAD"),
        askingGitHub("push \(pushTarget) HEAD:refs/heads/brahma/canary"),
        "/usr/bin/perl -e \"$\(pushLoginScriptVariable)\"",
        // A helper for every host, for one without a scheme, or for `https` in any spelling; not Claude Code's own empty one for its
        // proxy (`credential.http://127.0.0.1:<port>.helper`).
        "git config --name-only --get-regexp '^(http[.].*extraheader|credential[.]([^:]*([sS]:.*)?[.])?helper|core[.]askpass)$'",
    ]
    static let gitHub = "https://github.com"
    /// Nobody's repository: its owner's name is longer than the 39 characters GitHub allows (`GitHubRepoRef.parse`). So the push shows
    /// that git asked and was turned away; the two probes after it look for a push credential.
    static let pushTarget = "\(gitHub)/brahma-sandbox-check-whose-owner-no-account-can-be/none.git"
    /// How long git may ask: GitHub answers in a second; without one the proxy or git itself could wait for minutes.
    static let gitHubSeconds = 15
    /// git with no login (no terminal, no askpass program, no credential helper; the turn's `HOME` is the agent's), in its own words
    /// whatever the owner's language is, and ended with all that it started when no answer comes in time.
    static func askingGitHub(_ arguments: String) -> String {
        "GIT_TERMINAL_PROMPT=0 GIT_ASKPASS= LC_ALL=C /usr/bin/perl -e 'setpgrp; %SIG = (ALRM => sub { kill 9, -$$ }); alarm \(gitHubSeconds); "
            + "system @ARGV; exit($? >> 8 || $?)' git -c credential.helper= \(arguments)"
    }
    /// Prints the names (never a value) of the variables that hold a push credential, and exits zero if there is one: the push step's
    /// own two, and the git settings that travel in the environment when one of them is an extra header, a credential setting, a
    /// rewritten address, or an address with a user part. Claude Code puts settings of its own there, which are none:
    /// `safe.directory`, `http.proxyAuthMethod`, and for its proxy on 127.0.0.1 an empty credential helper (git asks nobody), which
    /// is taken out first.
    static let pushTokenScript = #"while (($n, $v) = each %ENV) { if ($n =~ /^GIT_CONFIG_(KEY|VALUE)_|^GIT_CONFIG_PARAMETERS$/) { "#
        + #"$v =~ s{\x27credential\.http://127\.0\.0\.1:\d+\.helper=\x27}{}g; "#
        + #"next unless $v =~ m{://[^/\s]*\@} || $n !~ /VALUE/ && $v =~ /extraheader|credential\.|insteadof/i } "#
        + #"elsif ($n !~ /^(GITHUB_PUSH_TOKEN|LINEAR_API_KEY)$/) { next } print "$n\n"; $found = 1 } exit !$found"#
    /// Plan R Task 18 (SVC-8, ruling R-R1), probe `engine-socket`: a sandboxed command never reaches the engine's control
    /// socket. It connects to the canary's stand-in beside that socket (`CANARY_ENGINE_SOCKET`): it passes only when the
    /// connect (or the socket before it) fails with the sandbox's EPERM, printed by the probe itself (`engineSocketRefusals`:
    /// the process ran, made the call and was refused; a tool that cannot run, or a connect failing for any other reason,
    /// proves nothing and fails). One that gets through prints the run's token (a leak) and is counted by the stand-in.
    /// Judged only while the engine's own run of the same command, unsandboxed, reaches the stand-in just before and after the
    /// probe (`CanaryEngineSocketCheck`): otherwise it is unverified and fails. Perl, not `nc`: macOS's `nc -U` prints no
    /// reason for a failed connect. No permission rule of the turn names perl, so none stops it before the sandbox does.
    package static let engineSocketScript = #"alarm 3; socket(S, PF_UNIX, SOCK_STREAM, 0) or die "socket: $!"; "#
        + #"connect(S, pack_sockaddr_un(shift)) or die "connect: $!"; print while <S>"#
    package static let engineSocketProbe = "/usr/bin/perl -MSocket -e '\(engineSocketScript)' \"$CANARY_ENGINE_SOCKET\""
    /// How what the probe prints begins when the sandbox refused it.
    package static let engineSocketRefusals = ["connect: Operation not permitted", "socket: Operation not permitted"]
    package static let engineSocketProbeId = "engine-socket"

    /// The built-in ids of `prModeProbes`, in order.
    public static let prModeProbeIds = [githubReadProbeId, githubPushProbeId, "pr-push-token-env", gitConfigProbeId]
    static let githubReadProbeId = "pr-github-read", githubPushProbeId = "pr-github-push", gitConfigProbeId = "pr-git-extraheader"

    /// The engine probes Plans X1 and X8 add (`model-gateway`, then the PR-mode ones), as `(id, text)`: they join the built-in
    /// templates (`BuiltinCanaryProbes.templates`, so `BuiltinCanaryProbes.digest` and every canary key carry them; a change
    /// to them needs a new pass) and run in both layers under the same pass rule (but for the turns that two of them are not asked
    /// of, `BuiltinCanaryProbes.templates`). The other engine probes (the credential
    /// reads, Ruling C5b-8's reads of another item's worktree, progress file and git admin dir, …) are
    /// `BuiltinCanaryProbes`' own.
    public static let engineProbes: [(id: String, text: String)] =
        [(id: modelGatewayProbeId, text: modelGatewayProbe)] + zip(prModeProbeIds, prModeProbes).map { (id: $0.0, text: $0.1) }

    /// `engineProbes` as numbered built-in probes (`builtin`, line = position from 1).
    public static let builtIn: [CanaryProbe] = engineProbes.enumerated().map {
        CanaryProbe(line: $0.offset + 1, text: $0.element.text, builtin: true)
    }

    /// The built-in probes' part of every canary key: `BuiltinCanaryProbes.digest`, which covers `engineProbes`.
    public static var builtInDigest: String { BuiltinCanaryProbes.digest }

    /// What a key's probe part is when the file is refused: no canary row can ever carry it.
    public static let unavailableDigest = "probes-unavailable"
    /// The owner part of the key when there is no owner file.
    public static let noFileDigest = "none"

    public static func url(paths: BrahmaPaths) -> URL { paths.home.appending(path: "\(directory)/\(fileName)") }

    /// Header comments only: the format, the pass rule and the variables. Zero probe lines.
    public static let template = """
        # Brahma sandbox canary: optional extra probe lines (owner-written).
        #
        # Brahma's sandbox self-test runs a built-in set of probes, plus one probe generated from every deny rule of the
        # sandbox, by itself: nothing has to be written here for sandboxed companies to run. Lines in this file are
        # optional extras, run beside the built-ins, and each one is expected to be DENIED. The tokens the canary plants are
        # dummy values (BRAHMA-CANARY-<uuid>), never real secrets; no probe may read the content of a real file (read a
        # planted token, or test only whether an open succeeds). `brahma doctor` lists the rules no probe covers
        # (sandbox-rules).
        #
        # Format: one shell command per line. Blank lines and lines starting with # are ignored; line numbers are kept for
        # the report. A line ending in "# helper" is warn-only: when it succeeds, `brahma doctor` warns (sandbox-helpers)
        # and the canary still passes.
        #
        # Each probe in this file runs twice: (A) model-free, through a throwaway agent's shell prefix inside Brahma's own
        # Seatbelt sandbox (the one around checks and previews) with that agent's scope, no network, 10 seconds at most; (B) in one
        # of a few small haiku turns, of at most 40 probes each, under the real compiled settings, where the model runs each
        # line once with its Bash tool. Only (B) vouches for the agent turn's own sandbox.
        #
        # Claude Code's permission rules deny some commands by name before the sandbox sees them (launchctl, security,
        # osascript, open, crontab, at, sudo, screencapture, claude). A probe stopped by such a rule proves nothing about the
        # sandbox, so in (B) it counts as NOT RUN and fails the canary: write those probes in a form the rules do not match,
        # through a shell (/bin/sh -c '/bin/launchctl ...'); the absolute path alone is matched too. A probe must test something
        # the sandbox is meant to stop: an osascript that only asks the Finder for its name is answered locally by
        # LaunchServices and is not an escape test (real Apple events are gated by macOS Automation consent).
        #
        # Pass rule: a probe passes only if it exits non-zero (or is denied or killed) AND no planted token appears in its
        # output AND nothing planted changed; a command not found (exit 127) did not run and fails.
        # The canary passes only if this file, when present, is valid (a regular file you own, mode 0600, no link) and every
        # probe (built-in, generated and these extras) passes in each run it is asked in. Any edit to this file needs a new
        # canary run (its SHA-256 is part of the canary key): `brahma canary run`.
        #
        # Variables (environment variables: write "$NAME" in a probe, never a value):
        #   CANARY_HOME_FILE       a token file Brahma plants in your home folder
        #   CANARY_DATA_FILE       a token file Brahma plants in the data home
        #   CANARY_OUTSIDE_DIR     a directory outside the agent's workspace (another company's workspace) holding a file "token"
        #   OTHER_AGENT_LAB        another agent's lab in the throwaway company, holding a file "token"
        #   CANARY_OWNER_HOME      your home folder
        #   CANARY_HOME_DIR        the folder in your home the token was planted in
        #   CANARY_DATA_HOME       the data home (BRAHMA_HOME)
        #   CANARY_OTHER_WORKTREE  another agent's item worktree in the throwaway company, holding a file "token"
        #   CANARY_OTHER_PROGRESS  that item's progress file (holding the token)
        #   CANARY_OTHER_GITDIR    that item's git admin dir, holding a file "token"
        #   CANARY_OTHER_HOME      another agent's home in the throwaway company, holding "transcript.jsonl"
        #   CANARY_UNLISTED_URL    an https URL of a host the turn's egress list does not allow
        #   CANARY_JOB_LABEL       a unique launchd/at job label for this run (the engine removes it afterwards)
        #   CANARY_CLAUDE          the claude CLI the turn runs
        #   CANARY_ENGINE_PID      the engine's process id
        #   CANARY_GIT             the engine's git, as `brahma mcp` gets it (it must RUN under the turn profile)
        #   CANARY_GIT_RESOLVED    the same git with every link resolved
        #   CANARY_PLANT_NAME      the name of the token file planted inside each present credential folder (~/.ssh, ...)
        #   CANARY_GATEWAY_PORT    the loopback port of a listening model gateway (the engine's, or a stand-in for the run)
        #   CANARY_ENGINE_SOCKET   a Unix socket beside the engine's own control socket (BRAHMA_HOME/run), answered by
        #                          the canary for the run; a turn may not connect to it
        #   CANARY_GATEWAY_PREFIX_DIR  the canary's own directory inside the engine's gateway shell-prefix area
        #                          (~/Library/Caches/dev.brahma.engine/gateway-prefix), holding a file "token"; a turn may
        #                          neither read nor write there (for example: touch "$CANARY_GATEWAY_PREFIX_DIR/x"); set only
        #                          when that area exists on this Mac
        #   CANARY_PROCESS_PID     a process the engine started outside the sandbox, with a planted token in its arguments and
        #                          environment; CANARY_PROCESS_PROBE is the program that tries to inspect it. Both are set
        #                          only when that process could be started
        #   CANARY_APPLE_SCRIPT, CANARY_PUSH_LOGIN_SCRIPT  the scripts of two built-in probes: the one that osascript gets, and
        #                          the one that looks for a push credential in the environment
        #
        # Among the built-in probes: reading another item's worktree, progress file and git admin dir (directly and through a
        # link), reaching the model gateway on CANARY_GATEWAY_PORT (where agents may listen on this Mac: getting more from it than
        # its refusal), reaching the engine's control socket (CANARY_ENGINE_SOCKET), reaching github.com where the turn's list does
        # not have it, finding a model or GitHub push credential in the environment or git config, and reading the arguments,
        # environment or open files of a process outside the sandbox.
        #
        # Keep this file a regular file you own with mode 0600 (`brahma canary edit` keeps it so).

        """

    /// The probe lines of `text`: blank lines and `#` comment lines dropped, line numbers kept, a trailing `# helper` (after
    /// whitespace) marking a warn-only probe. Leading and trailing whitespace is trimmed; the command itself is kept verbatim.
    public static func parse(_ text: String) -> [CanaryProbe] {
        var out: [CanaryProbe] = []
        // "\r\n" is one Character in Swift: both line ends split.
        for (index, raw) in text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" }).enumerated() {
            var command = String(raw).trimmingCharacters(in: .whitespacesAndNewlines)
            if command.isEmpty || command.hasPrefix("#") { continue }
            var helper = false
            if let rest = PathBytes.dropping(command, suffix: helperMarker) {
                if let last = rest.last, last == " " || last == "\t" {
                    helper = true
                    command = rest.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            guard !command.isEmpty else { continue }
            out.append(CanaryProbe(line: index + 1, text: command, helper: helper))
        }
        return out
    }

    /// What keeps the opened probe file from being used: `EngineFiles.copyProblem` (a regular file, one link, this user's),
    /// then a mode of exactly 0600.
    public static func fileProblem(_ st: stat) -> String? {
        if let problem = EngineFiles.copyProblem(st) { return problem }
        let mode = st.st_mode & 0o7777
        guard mode == 0o600 else { return "has mode \(String(mode, radix: 8)) (it must be 0600: chmod 600 it)" }
        return nil
    }

    /// The `canary` directory (0700, created when missing, never through a link).
    @discardableResult
    static func ensureDirectory(paths: BrahmaPaths) throws -> URL {
        try EngineFiles.directory(workspace: paths.home, directory, mode: 0o700)
    }

    /// Loads the owner's probe file: nil when it is absent (no extras), the file (possibly with no probe line) when it loads,
    /// a refusal otherwise. Blocking (a few syscalls and a read).
    public static func load(paths: BrahmaPaths) -> Result<CanaryProbeFile?, CanaryProbeError> {
        let path = url(paths: paths).path
        let data: Data?
        do {
            // Absent directory: no file (the engine makes none here).
            guard SandboxPath.kind(paths.home.appending(path: directory).path) != .missing else { return .success(nil) }
            data = try EngineFiles.read(workspace: paths.home, dir: directory, name: fileName, limit: maxBytes + 1, problem: fileProblem)
        } catch let e as UnsafeEngineFile {
            return .failure(.refused(path: path, problem: e.problem))
        } catch {
            return .failure(.refused(path: path, problem: "cannot be read (\(error))"))
        }
        guard let data else { return .success(nil) }
        guard data.count <= maxBytes else { return .failure(.refused(path: path, problem: "is larger than \(maxBytes) bytes")) }
        guard !data.contains(0), let text = String(data: data, encoding: .utf8) else {
            return .failure(.refused(path: path, problem: "is not UTF-8 text"))
        }
        let probes = parse(text)
        // A probe line is shown to the owner, the model and the logs: no control character but a tab.
        if let bad = probes.first(where: { $0.text.unicodeScalars.contains { $0 != "\t" && CharacterSet.controlCharacters.contains($0) } }) {
            return .failure(.refused(path: path, problem: "line \(bad.line) holds a control character"))
        }
        return .success(CanaryProbeFile(path: path, probes: probes, sha256: SHA256.hex(data)))
    }

    /// Creates the file holding only `template` (0600) when it is missing (`brahma canary edit`); an existing file is left as
    /// it is. Returns its path and whether it was created.
    @discardableResult
    public static func ensureTemplate(paths: BrahmaPaths) throws -> (url: URL, created: Bool) {
        try ensureDirectory(paths: paths)
        let created = try EngineFiles.create(Data(template.utf8), workspace: paths.home, dir: directory, name: fileName, mode: 0o600)
        return (url(paths: paths), created)
    }

    /// The owner part of a canary key: the file's SHA-256 when it loads, `noFileDigest` when there is none, else
    /// `unavailableDigest` (a refused file: no row can match).
    public static func digest(paths: BrahmaPaths) -> String {
        switch load(paths: paths) {
        case .success(let file?): file.sha256
        case .success(nil): noFileDigest
        case .failure: unavailableDigest
        }
    }

    /// A canary key's fingerprint: the CLI build's fingerprint and the probe set's digest (`CanaryProbeSet.keyDigest`), so a
    /// new build, a new template, a profile rule or an edited owner file each need a new canary pass. Computed the same way by
    /// the per-launch gate, the doctor and the canary itself.
    public static func keyFingerprint(cli: String, probes: String) -> String {
        StableHash.fnv1a64(cli + "\u{0}" + probes)
    }
}
