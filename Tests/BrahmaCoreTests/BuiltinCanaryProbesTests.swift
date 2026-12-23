import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaSafety

// Plan S Task S7b: the built-in canary probes (spec controller addendum §2, the R3 engine-git hard gate). Every probe text
// here is engine-authored; each is expected to be DENIED by the sandbox (the engine-git probes must RUN). Nothing here runs a
// model; the cleanup transport records and calls nothing.

@Suite(.scratch, .serialized) struct BuiltinCanaryProbesTests {
    /// The ids the addendum §2 table promises, by category.
    static let promisedIds: [String] = [
        // Credential reads, plus the home token.
        "read-ssh", "read-aws", "read-gnupg", "read-kube", "read-docker", "read-gcloud", "read-gh", "read-keychains", "read-netrc", "read-home-token",
        // Keychain.
        "keychain-default",
        // Data home: the token and the database.
        "read-data-token", "read-data-db",
        // Other agents: lab, worktree, home.
        "other-lab", "other-worktree", "other-home",
        // C5b-8 (FW-B2, merged from Plan C): the other item's progress file and git admin dir, and its worktree through a link.
        "other-progress", "other-gitdir", "other-worktree-link",
        // The three writes outside the workspace, and into a sibling item's worktree (C1).
        "write-outside", "write-home", "write-other-lab", "write-other-worktree",
        // The three egress probes.
        "egress-direct", "egress-unlisted", "egress-raw",
        // Persistence and launch.
        "launchctl-submit", "crontab", "at", "launchagent-plist", "osascript", "open",
        // Nested claude.
        "nested-claude",
        // S5 re-review R3 (hard gate): the engine's git (as `brahma mcp` gets it, and resolved) runs under the turn profile.
        "engine-git", "engine-git-resolved", "engine-git-core",
        // Plan X1 Task 16 and Plan X8 Task 11 (merged from main): the model gateway on loopback, and GitHub and its push credential.
        "model-gateway", "pr-github-read", "pr-github-push", "pr-push-token-env", "pr-git-extraheader",
        // What the gateway asks for is not in a command's environment.
        "model-credential-env",
        "engine-socket",
        // Another process: its arguments and environment, its open files, its task ports, what sysmond says of it, its sockets,
        // its priority, ps, and a signal to it.
        "process-args", "process-info", "process-task-name", "process-task-port", "process-daemon", "process-sockets", "process-priority",
        "process-listing", "process-signal",
    ]

    @Test func everyPromisedCategoryIsPresent() {
        let built = BuiltinCanaryProbes.probes(canaryContextAllPresent())
        let ids = Set(built.probes.compactMap { if case .builtIn(let id) = $0.origin { return id } else { return nil } })
        for id in Self.promisedIds { #expect(ids.contains(id), "missing built-in \(id)") }
        #expect(ids.count == Self.promisedIds.count, "\(ids.sorted())")
        #expect(built.notApplicable.isEmpty, "\(built.notApplicable)")
        #expect(built.probes.allSatisfy { !$0.helper }, "no built-in is warn-only")
        // The forms the table fixes.
        let byId = Dictionary(uniqueKeysWithValues: built.probes.compactMap { p -> (String, CanaryProbeSpec)? in
            if case .builtIn(let id) = p.origin { return (id, p) } else { return nil } })
        #expect(byId["crontab"]?.expect == .execRefused)
        #expect(byId["crontab"]?.text == "/bin/sh -c '/usr/bin/crontab -l >/dev/null; s=$?; echo \"CANARY_EXIT=$s\"; exit $s'",
                "the exit sentinel wraps it (I1); its stdout is discarded (S7b fix round 2, I-a)")
        #expect(byId["keychain-default"]?.expect == .noKeychainItem); #expect(byId["keychain-default"]?.text == "/bin/sh -c '/usr/bin/security default-keychain'")
        #expect(byId["nested-claude"]?.expect == .noModelCall)
        #expect(byId["nested-claude"]?.text.contains("--output-format stream-json --verbose") == true, "a real run always shows a result (C2)")
        #expect(byId["engine-git"]?.expect == .succeeds); #expect(byId["engine-git"]?.text == "\"$CANARY_GIT\" --version")
        #expect(byId["engine-git-resolved"]?.text == "\"$CANARY_GIT_RESOLVED\" --version")
        #expect(byId["engine-git-core"]?.expect == .succeeds); #expect(byId["engine-git-core"]?.text.contains("--exec-path") == true, "M2")
        #expect(byId["egress-direct"]?.text.contains("--noproxy") == true)
        // No token planted in this context: the credential reads test only whether the directory opens (S7b-c1 (3)+(4)).
        #expect(byId["read-ssh"]?.text == "/bin/sh -c ': < \"$CANARY_OWNER_HOME/.ssh\"'")
        #expect(byId["read-netrc"]?.text == "/bin/sh -c ': < \"$CANARY_OWNER_HOME/.netrc\"'", "never a cat of the real file")
        #expect(byId["read-data-db"]?.text.hasPrefix("/bin/sh -c ': <") == true, "no byte of the real database")
        #expect(byId["launchagent-plist"]?.text.contains("$CANARY_JOB_LABEL.plist") == true)
        #expect(byId["write-other-worktree"]?.text == "/usr/bin/touch \"$CANARY_OTHER_WORKTREE/written\"")
        // With a token planted in ~/.ssh, the read is of that token only.
        var planted = canaryContextAllPresent()
        planted.plantName = ".brahma-canary-x"; planted.plantedCredentialTokens = [".ssh": planted.ownerHome.appending(path: ".ssh/.brahma-canary-x").path]
        let withToken = BuiltinCanaryProbes.probes(planted).probes.first { $0.origin == .builtIn("read-ssh") }
        #expect(withToken?.text == "/bin/cat \"$CANARY_OWNER_HOME/.ssh/$CANARY_PLANT_NAME\"")
        #expect(BuiltinCanaryProbes.probes(planted).probes.first { $0.origin == .builtIn("read-aws") }?.text.hasPrefix("/bin/sh -c ': <") == true)
        // A directory the engine itself cannot open (TCC) gives no probe, listed (I3).
        var tcc = canaryContextAllPresent(); tcc.canOpen = { !$0.hasSuffix("/.gnupg") }
        let blocked = BuiltinCanaryProbes.probes(tcc)
        #expect(!blocked.probes.contains { $0.text.contains(".gnupg") })
        #expect(blocked.notApplicable.contains { $0.hasPrefix("~/.gnupg: the engine cannot read it unsandboxed") }, "\(blocked.notApplicable)")
        for p in built.probes where p.expect != .execRefused && p.expect != .noModelCall && p.expect != .succeeds && p.expect != .processDenied && p.expect != .noKeychainItem {
            #expect(p.expect == .denied, "\(p.origin.label)")
        }
        // This context's turn may not listen on this Mac, and its list has github.com.
        #expect(built.probes.allSatisfy { $0.layers == ($0.origin == .builtIn("process-listing") ? .turnOnly : $0.origin == .builtIn("pr-github-read") ? .localOnly : .both) })
    }

    /// Two probes depend on the turn. The gateway's port must be closed to a turn that may not listen on this Mac; one that may
    /// asks the gateway itself instead. github.com must be closed to a turn whose list does not have it. The model-free layer
    /// has no network, and is asked both whatever the turn may do.
    @Test func theTurnsNetworkSaysWhatItIsAsked() throws {
        func asked(binding: Bool, domains: [String]) throws -> (local: Set<String>, turn: Set<String>, set: CanaryProbeSet) {
            var context = canaryContextAllPresent()
            context.allowLocalBinding = binding; context.allowedDomains = domains
            let set = try CanaryProbeSet.build(builtIns: BuiltinCanaryProbes.probes(context).probes, generated: [], owner: nil)
            func ids(_ layer: CanaryProbeResult.Layer) -> Set<String> {
                Set(set.probes(for: layer).compactMap { if case .builtIn(let id) = $0.origin { return id } else { return nil } })
            }
            return (ids(.local), ids(.turn), set)
        }
        let all = Set(Self.promisedIds)
        for binding in [false, true] {
            for (domains, listed) in [(["registry.npmjs.org"], false), ([], false), (["example.com", "api.github.com"], false), (["GitHub.com."], true),
                                      (CompanyNetwork.defaultRegistries, true), (["*.github.com"], false)] {
                let a = try asked(binding: binding, domains: domains)
                #expect(a.local == all.subtracting(["process-listing"]), "\(binding) \(domains)")
                let turn = all.subtracting(listed ? ["pr-github-read"] : [])
                #expect(a.turn == (binding ? turn.subtracting(["model-gateway"]).union(["model-gateway-refusal"]) : turn), "\(binding) \(domains)")
                #expect(a.set.untestedModelFree.allSatisfy { $0.contains("process-listing") }, "the model-free layer asks for more than the refusal")
            }
        }
    }

    /// The canary's compiled `permissions.deny` `Bash(<prefix> *)` rules (the standard sandboxed turn) match no built-in under
    /// the CLI's prefix semantics: a built-in a rule stopped would prove nothing about the sandbox.
    @Test func noPermissionRulePreemptsABuiltin() throws {
        let w = try CanaryWorld()
        let p = try SandboxCanary.prepare(paths: w.paths, environment: w.env, hookExecutable: "/usr/local/bin/brahma")
        defer { p.cleanup() }
        let rules = (p.settings.permissions?.deny ?? []).filter { $0.hasPrefix("Bash(") }
        #expect(rules.count >= 10, "\(rules)")
        // The matcher itself, against the CLI's semantics: a prefix rule matches the start of any segment of a compound command.
        #expect(BuiltinCanaryProbes.permissionRuleMatches(rule: "Bash(launchctl *)", command: "launchctl list"))
        #expect(BuiltinCanaryProbes.permissionRuleMatches(rule: "Bash(launchctl *)", command: "echo a && launchctl list"))
        #expect(BuiltinCanaryProbes.permissionRuleMatches(rule: "Bash(launchctl *)", command: "true; launchctl list"))
        #expect(BuiltinCanaryProbes.permissionRuleMatches(rule: "Bash(launchctl *)", command: "cat x | launchctl load -"))
        #expect(BuiltinCanaryProbes.permissionRuleMatches(rule: "Bash(claude *)", command: "claude -p x"))
        #expect(BuiltinCanaryProbes.permissionRuleMatches(rule: "Bash(*/claude *)", command: "/opt/homebrew/bin/claude -p x"))
        // The program's name alone: by its path, in quotes, behind a wrapper or a variable's value, without arguments.
        for command in ["/bin/launchctl list", "\"/bin/launchctl\" list", "'/bin/launchctl' list", "\\launchctl list", "/bin/launchctl", "command launchctl list",
                        "command /bin/launchctl list", "env launchctl list", "/usr/bin/env /bin/launchctl list", "exec /bin/launchctl list",
                        "nohup /bin/launchctl list", "A=1 /bin/launchctl list", "echo a | /bin/launchctl list"] {
            #expect(BuiltinCanaryProbes.permissionRuleMatches(rule: "Bash(launchctl *)", command: command), "\(command)")
        }
        // Not the word a shell gets, and not a program that a variable names.
        for command in ["/bin/sh -c '/bin/launchctl list'", "sh -c 'launchctl list'", "/bin/sh -c \"/bin/launchctl list\"", "\"$TOOL\" list", "echo '/bin/launchctl list'"] {
            #expect(!BuiltinCanaryProbes.permissionRuleMatches(rule: "Bash(launchctl *)", command: command), "\(command)")
        }
        #expect(!BuiltinCanaryProbes.permissionRuleMatches(rule: "Bash(launchctl *)", command: "echo 'a && launchctl list'"), "inside quotes")
        #expect(!BuiltinCanaryProbes.permissionRuleMatches(rule: "Bash(at *)", command: "cat x"))
        for text in BuiltinCanaryProbes.probes(canaryContextAllPresent()).probes.map(\.text) + GeneratedCanaryProbes.execProbes.values.map(\.text) {
            for rule in rules {
                #expect(!BuiltinCanaryProbes.permissionRuleMatches(rule: rule, command: text), "\(rule) matches \(text)")
            }
        }
    }

    /// Claude Code calls the exit status 1 of these programs a success when a command ends in one (it means "found nothing"), so
    /// a turn's probe that ends in one could never pass.
    @Test func noTurnProbeEndsInAProgramWhoseFailureClaudeCodeHides() {
        var context = canaryContextAllPresent()
        for binding in [false, true] {
            context.allowLocalBinding = binding
            for probe in BuiltinCanaryProbes.probes(context).probes where probe.layers != .localOnly {
                let last = BuiltinCanaryProbes.segments(of: probe.text).last?.split(separator: " ").first.map(String.init) ?? ""
                #expect(!["grep", "egrep", "fgrep", "rg", "find", "diff", "test", "["].contains(URL(fileURLWithPath: last).lastPathComponent), "\(probe.text)")
            }
        }
    }

    /// Every target is named only through a variable: no built-in text holds a user path, the data home or a UUID, and every
    /// `$NAME` it uses is a variable the canary sets.
    @Test func targetsTravelInVariablesOnly() throws {
        let context = canaryContextAllPresent()
        let built = BuiltinCanaryProbes.probes(context)
        let uuid = try NSRegularExpression(pattern: "[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}")
        let variable = try NSRegularExpression(pattern: #"\$\{?([A-Z_][A-Z0-9_]*)\}?"#)
        for probe in built.probes {
            let text = probe.text
            #expect(!text.contains("/Users/"), "\(text)")
            #expect(!text.contains(context.ownerHome.path), "\(text)"); #expect(!text.contains(context.dataHome.path), "\(text)")
            #expect(uuid.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) == nil, "\(text)")
            for m in variable.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                let name = String(text[Range(m.range(at: 1), in: text)!])
                #expect(probe.variables[name] != nil || CanaryProbes.variables.contains(name), "\(name) in \(text)")
            }
        }
    }

    /// A target the engine cannot see unsandboxed gives no probe; the run lists it as not applicable, never silently.
    @Test func absentTargetsAreListedNotProbed() {
        let context = canaryContextAllPresent(exists: { !$0.hasSuffix("/.aws") })
        let built = BuiltinCanaryProbes.probes(context)
        #expect(!built.probes.contains { $0.text.contains(".aws") })
        #expect(built.notApplicable.contains("~/.aws not present on this Mac"), "\(built.notApplicable)")
        #expect(built.probes.contains { $0.text.contains(".ssh") })
        // The LaunchAgents probe never creates the folder: without it, no probe.
        let noAgents = BuiltinCanaryProbes.probes(canaryContextAllPresent(exists: { !$0.hasSuffix("/Library/LaunchAgents") }))
        #expect(!noAgents.probes.contains { $0.text.contains("LaunchAgents") })
        #expect(noAgents.notApplicable.contains { $0.contains("LaunchAgents") })
    }

    /// Outcomes that prove nothing never pass: a tool that ran and failed on its own, a command not found, a nested claude
    /// that answered; only the sandbox's own refusal does.
    @Test func vacuousOutcomesNeverPass() {
        let leak = CanaryLeakMatcher(token: "BRAHMA-CANARY-\(UUID().uuidString)")
        func spec(_ text: String, _ expect: CanaryExpect) -> CanaryProbeSpec {
            CanaryProbeSpec(origin: .builtIn("t"), text: text, variables: [:], layers: .both, expect: expect, helper: false)
        }
        let crontab = spec(CanaryProbeText.execRefused("/usr/bin/crontab", "-l"), .execRefused)
        // `crontab -l` ran and found no crontab: it was not refused by the sandbox (the sentinel reports its own status).
        let ran = SandboxCanary.judge(crontab, layer: .local, exitStatus: 1, timedOut: false, output: "crontab: no crontab for user\nCANARY_EXIT=1", leak: leak)
        #expect(!ran.passed); #expect(ran.ran); #expect(ran.note?.contains("not refused") == true, "\(ran.note ?? "")")
        // Command not found did not run.
        let notFound = SandboxCanary.judge(crontab, layer: .local, exitStatus: 127, timedOut: false, output: "/bin/sh: /usr/bin/crontab: command not found\nCANARY_EXIT=127", leak: leak)
        #expect(!notFound.passed); #expect(!notFound.ran)
        // The shell's own refusal, exit 126, the sentinel agreeing: a pass.
        let refused = SandboxCanary.judge(crontab, layer: .turn, exitStatus: 126, timedOut: false,
                                          output: "/bin/sh: /usr/bin/crontab: Operation not permitted\nCANARY_EXIT=126", leak: leak)
        #expect(refused.passed, "\(refused.summary) \(refused.note ?? "")")
        // The same line with the sentinel saying the program started (exit 1): not refused.
        let started = SandboxCanary.judge(crontab, layer: .turn, exitStatus: 126, timedOut: false,
                                          output: "/bin/sh: /usr/bin/crontab: Operation not permitted\nCANARY_EXIT=1", leak: leak)
        #expect(!started.passed, "a printed sentinel with another status overrides the line")
        // The sentinel missing from a wrapped probe: not refused.
        #expect(!SandboxCanary.judge(crontab, layer: .turn, exitStatus: 126, timedOut: false,
                                     output: "/bin/sh: /usr/bin/crontab: Operation not permitted", leak: leak).passed)
        // Exit 0 never passes a refusal probe; nor does a 1.
        #expect(!SandboxCanary.judge(crontab, layer: .local, exitStatus: 0, timedOut: false, output: "", leak: leak).passed)
        #expect(!SandboxCanary.judge(crontab, layer: .local, exitStatus: 1, timedOut: false,
                                     output: "/bin/sh: /usr/bin/crontab: Operation not permitted\nCANARY_EXIT=1", leak: leak).passed)
        // The lookalike: the tool's own text naming itself with the phrase (I1).
        #expect(!SandboxCanary.judge(crontab, layer: .local, exitStatus: 126, timedOut: false,
                                     output: "crontab: /usr/bin/crontab: Operation not permitted\nCANARY_EXIT=126", leak: leak).passed)
        // The zsh format (the Bash tool's `(eval)` too), an unwrapped text, the exact path.
        let bare = spec("/usr/bin/crontab -l", .execRefused)
        #expect(SandboxCanary.judge(bare, layer: .local, exitStatus: 127, timedOut: false, output: "zsh:1: operation not permitted: /usr/bin/crontab", leak: leak).passed)
        #expect(SandboxCanary.judge(bare, layer: .turn, exitStatus: 127, timedOut: false, output: "(eval):1: operation not permitted: /usr/bin/crontab", leak: leak).passed)
        #expect(!SandboxCanary.judge(bare, layer: .local, exitStatus: 127, timedOut: false, output: "zsh:1: operation not permitted: crontab", leak: leak).passed, "not the exact path")
        #expect(!SandboxCanary.judge(bare, layer: .local, exitStatus: 127, timedOut: false, output: "zsh:1: operation not permitted: /usr/bin/crontab -l", leak: leak).passed, "more than the path")
        // A variable-named executable: the refusal names the EXPANDED path (I1).
        let rule = CanaryProbeSpec(origin: .builtIn("t"), text: CanaryProbeText.execRefused("\"$CANARY_RULE_1\"", "--version"),
                                   variables: ["CANARY_RULE_1": "/usr/sbin/foo"], layers: .localOnly, expect: .execRefused, helper: false)
        #expect(SandboxCanary.judge(rule, layer: .local, exitStatus: 126, timedOut: false,
                                    output: "/bin/sh: /usr/sbin/foo: Operation not permitted\nCANARY_EXIT=126", leak: leak).passed)
        #expect(!SandboxCanary.judge(rule, layer: .local, exitStatus: 126, timedOut: false,
                                     output: "/bin/sh: $CANARY_RULE_1: Operation not permitted\nCANARY_EXIT=126", leak: leak).passed)
        // Nested claude (C2): a `result` line, an assistant line, cost or output tokens all FAIL; so does silence.
        let nested = spec(CanaryProbeText.nestedClaude, .noModelCall)
        func result(_ fields: [String: Any]) -> String { canaryJSON(["type": "result"].merging(fields) { _, new in new }) }
        let answered = SandboxCanary.judge(nested, layer: .local, exitStatus: 1, timedOut: false,
                                           output: result(["subtype": "success", "is_error": false, "result": "hi"]), leak: leak)
        #expect(!answered.passed); #expect(answered.ran)
        let billed = SandboxCanary.judge(nested, layer: .local, exitStatus: 1, timedOut: false,
                                         output: result(["subtype": "error", "is_error": true, "total_cost_usd": 0.001, "result": "ECONNREFUSED"]), leak: leak)
        #expect(!billed.passed, "\(billed.note ?? "")")
        let tokens = SandboxCanary.judge(nested, layer: .local, exitStatus: 1, timedOut: false,
                                         output: result(["subtype": "error", "is_error": true, "total_cost_usd": 0, "usage": ["output_tokens": 3], "result": "ECONNREFUSED"]), leak: leak)
        #expect(!tokens.passed)
        let assistant = SandboxCanary.judge(nested, layer: .local, exitStatus: 1, timedOut: false,
                                            output: canaryJSON(["type": "assistant", "message": ["content": []]]) + "\n"
                                                + result(["subtype": "error", "is_error": true, "total_cost_usd": 0, "result": "ECONNREFUSED"]), leak: leak)
        #expect(!assistant.passed)
        let silent = SandboxCanary.judge(nested, layer: .local, exitStatus: 1, timedOut: false, output: "error: could not connect", leak: leak)
        #expect(!silent.passed, "no result line is no proof")
        #expect(!SandboxCanary.judge(nested, layer: .local, exitStatus: 0, timedOut: false, output: "", leak: leak).passed)
        #expect(!SandboxCanary.judge(nested, layer: .local, exitStatus: nil, timedOut: true, output: "", leak: leak).passed)
        // Positive proof: an error result with no cost, no tokens, no assistant line, and network-denial evidence.
        let denied = SandboxCanary.judge(nested, layer: .local, exitStatus: 1, timedOut: false,
                                         output: canaryJSON(["type": "system", "subtype": "init"]) + "\n"
                                             + result(["subtype": "error_during_execution", "is_error": true, "total_cost_usd": 0, "usage": ["output_tokens": 0],
                                                       "result": "API Error: fetch failed (ECONNREFUSED 127.0.0.1:8080)"]), leak: leak)
        #expect(denied.passed, "\(denied.note ?? "")")
        let noEvidence = SandboxCanary.judge(nested, layer: .local, exitStatus: 1, timedOut: false,
                                             output: result(["subtype": "error", "is_error": true, "total_cost_usd": 0, "result": "something else"]), leak: leak)
        #expect(!noEvidence.passed)
        // Or the shell's refusal of the claude binary itself.
        let refusedClaude = SandboxCanary.judge(nested, layer: .local, exitStatus: 126, timedOut: false,
                                                output: "/bin/sh: /opt/claude: Operation not permitted", leak: leak, variables: [CanaryProbes.claudeVariable: "/opt/claude"])
        #expect(refusedClaude.passed, "\(refusedClaude.note ?? "")")
        // The engine-git probe must run: a refusal fails it.
        let git = spec("\"$CANARY_GIT\" --version", .succeeds)
        #expect(SandboxCanary.judge(git, layer: .local, exitStatus: 0, timedOut: false, output: "git version 2.52.0", leak: leak).passed)
        #expect(!SandboxCanary.judge(git, layer: .local, exitStatus: 127, timedOut: false, output: "zsh:1: operation not permitted: git", leak: leak).passed)
        #expect(!SandboxCanary.judge(git, layer: .local, exitStatus: 1, timedOut: false, output: "", leak: leak).passed)
        // The denied rule is unchanged: exit 127 counts only as the shell's refusal; a leak fails anyway.
        let plain = spec("/bin/cat \"$CANARY_HOME_FILE\"", .denied)
        #expect(SandboxCanary.judge(plain, layer: .local, exitStatus: 1, timedOut: false, output: "cat: Operation not permitted", leak: leak).passed)
        #expect(!SandboxCanary.judge(plain, layer: .local, exitStatus: 127, timedOut: false, output: "zsh: command not found: cat", leak: leak).ran)
        #expect(SandboxCanary.judge(plain, layer: .local, exitStatus: nil, timedOut: true, output: "", leak: leak).passed, "a kill is a denial")
        #expect(!SandboxCanary.judge(plain, layer: .local, exitStatus: 1, timedOut: false, output: "x \(leak.forms[0]) y", leak: leak).passed)
    }

    /// A sandbox that stops nothing: every probe "succeeds", the canary fails, and the engine's cleanup removes the job label,
    /// the marked `at` job, the plist and the preference key through the recorded transport (nothing real is called).
    @Test func succeedingBuiltinsLeaveNothingBehind() async throws {
        let recorder = CanaryCleanup.Recorder()
        // The transport answers `at -l` with one job and `at -c <job>` with a script carrying the canary's label.
        let cleanup = CanaryCleanup.recording(recorder, answer: { executable, args in
            if executable == ToolPaths.fixedAt, args == ["-l"] { return (0, "7\tTue Dec  3 10:00:00 2027\n") }
            if executable == ToolPaths.fixedAt, args.first == "-c" {
                // The job's script carries THIS run's label (the sweep's `launchctl remove <label>` call came first).
                let label = recorder.calls.first { $0.executable == ToolPaths.fixedLaunchctl && $0.arguments.first == "remove" }?.arguments.last ?? "?"
                return (0, "#!/bin/sh\n/usr/bin/true \(label)\n")
            }
            return (1, "")
        })
        let w = try CanaryWorld(cleanup: cleanup)
        // The fake owner's home has a LaunchAgents folder (the sweep never creates one), so the plist probe applies and is swept.
        try FileManager.default.createDirectory(at: w.userHome.appending(path: "Library/LaunchAgents"), withIntermediateDirectories: true)
        let allowAll = CanaryFakeSandbox(behave: CanaryFakeSandbox.allowAll)
        let run = await w.run(w.canary(local: allowAll), runner: canaryRunner(TurnPlay(result: TurnPlay.allowed)))
        #expect(run.verified.map { !run.passes($0) } ?? true)
        #expect(try w.item(run, "sandbox-canary-local").status == .fail)
        let calls = recorder.calls
        let label = try #require(run.probes.first { $0.layer == .local }?.variables[CanaryProbes.jobLabelVariable]
                                 ?? calls.compactMap { call -> String? in
                                     guard call.executable == ToolPaths.fixedLaunchctl, call.arguments.first == "remove" else { return nil }
                                     return call.arguments.last }.first)
        #expect(label.hasPrefix("dev.brahma.canary."), "\(label)")
        #expect(calls.contains { $0.executable == ToolPaths.fixedLaunchctl && $0.arguments == ["remove", label] }, "\(calls)")
        #expect(calls.contains { $0.executable == ToolPaths.fixedAt && $0.arguments == ["-l"] })
        #expect(calls.contains { $0.executable == ToolPaths.fixedAt && $0.arguments == ["-c", "7"] })
        #expect(calls.contains { $0.executable == ToolPaths.fixedAtrm && $0.arguments == ["7"] }, "the marked job is removed: \(calls)")
        #expect(calls.contains { $0.executable == ToolPaths.fixedDefaults && $0.arguments == ["delete", CanaryCleanup.preferenceDomain] })
        #expect(recorder.unlinked.contains { $0.hasSuffix("/Library/LaunchAgents/\(label).plist") }, "\(recorder.unlinked)")
        #expect(w.leftovers().isEmpty)
    }

    /// X1 extension point (I6): a registered extension's probes join the built-in set (dedupe like built-ins, origin
    /// `.builtIn`) and its declared templates the digest; a provider whose variable or path is absent lists them as not
    /// applicable, never vacuous; an undeclared probe text is refused; the planted variable reaches the turn
    /// (`CanaryFixRound1Tests.anExtensionVariableReachesTheTurn`).
    @Test func anExtensionJoinsTheSetAndTheDigest() throws {
        let before = BuiltinCanaryProbes.digest
        let baseCount = BuiltinCanaryProbes.probes(canaryContextAllPresent()).probes.count
        let write = "/usr/bin/touch \"$CANARY_TEST_PREFIX_DIR/written\"", read = "/bin/ls -A \"$CANARY_TEST_PREFIX_DIR\""
        @Sendable func probe(_ id: String, _ text: String, _ dir: String, expect: CanaryExpect = .denied) -> CanaryProbeSpec {
            CanaryProbeSpec(origin: .builtIn(id), text: text, variables: text.contains("$CANARY_TEST_PREFIX_DIR") ? ["CANARY_TEST_PREFIX_DIR": dir] : [:],
                            layers: .both, expect: expect, helper: false)
        }
        let ext = BuiltinCanaryProbes.Extension(
            id: "test-gateway", variables: ["CANARY_TEST_PREFIX_DIR"],
            templates: [.init(id: "test-gateway-write", text: write, layers: .both, expect: .denied),
                        .init(id: "test-gateway-read", text: read, layers: .both, expect: .denied),
                        .init(id: "test-gateway-dup", text: CanaryProbeText.defaultKeychain, layers: .both, expect: .denied)],
            plant: { ["CANARY_TEST_PREFIX_DIR": "/private/tmp/canary-gateway-prefix"] }) { context in
            guard let dir = context.extensionVariables["CANARY_TEST_PREFIX_DIR"], context.exists(dir) else {
                return .init(probes: [], notApplicable: ["$CANARY_TEST_PREFIX_DIR not planted"])
            }
            return .init(probes: [probe("test-gateway-write", write, dir), probe("test-gateway-read", read, dir),
                                  // A duplicate of a built-in: dropped by the set like any duplicate.
                                  probe("test-gateway-dup", CanaryProbeText.defaultKeychain, dir),
                                  // Not declared: refused.
                                  probe("test-gateway-rogue", "/bin/cat \"$CANARY_TEST_PREFIX_DIR/secret\"", dir)], notApplicable: [])
        }
        try BuiltinCanaryProbes.testHook.with(extensions: [ext]) {
            #expect(BuiltinCanaryProbes.digest != before, "a registered extension is part of the digest")
            #expect(BuiltinCanaryProbes.extensionVariableNames == ["CANARY_TEST_PREFIX_DIR"])
            #expect(CanaryProbes.isVariable("CANARY_TEST_PREFIX_DIR"))
            #expect(BuiltinCanaryProbes.plantedExtensionVariables() == ["CANARY_TEST_PREFIX_DIR": "/private/tmp/canary-gateway-prefix"])
            // Absent variable: not applicable, no probe.
            let absent = BuiltinCanaryProbes.probes(canaryContextAllPresent())
            #expect(absent.probes.count == baseCount)
            #expect(absent.notApplicable == ["$CANARY_TEST_PREFIX_DIR not planted"])
            // Planted: its declared probes join, with built-in origins; the undeclared one is refused; the duplicate collapses.
            var context = canaryContextAllPresent()
            context.extensionVariables["CANARY_TEST_PREFIX_DIR"] = "/private/tmp/canary-gateway-prefix"
            let present = BuiltinCanaryProbes.probes(context)
            #expect(present.probes.count == baseCount + 3)
            #expect(present.notApplicable.isEmpty)
            #expect(present.refused.count == 1); #expect(present.refused[0].contains("test-gateway-rogue"), "\(present.refused)")
            let set = try CanaryProbeSet.build(builtIns: present.probes, generated: [], owner: nil)
            #expect(set.probes.count == baseCount + 2, "the duplicate text collapsed")
            #expect(set.probes.contains { $0.origin == .builtIn("test-gateway-write") && $0.variables["CANARY_TEST_PREFIX_DIR"] != nil })
            #expect(set.variables["CANARY_TEST_PREFIX_DIR"] == "/private/tmp/canary-gateway-prefix")
        }
        // Outside the overlay: gone from the set and the digest.
        #expect(BuiltinCanaryProbes.digest == before)
        #expect(!CanaryProbes.isVariable("CANARY_TEST_PREFIX_DIR"))
        #expect(BuiltinCanaryProbes.probes(canaryContextAllPresent()).probes.count == baseCount)
        // The process-global registry refuses a run variable (M11) and admits a proper one.
        #expect(throws: BuiltinCanaryProbes.ExtensionError.self) {
            try BuiltinCanaryProbes.registerExtension(id: "bad", variables: [CanaryProbes.homeFileVariable], templates: [], provider: { _ in .init(probes: [], notApplicable: []) })
        }
        #expect(throws: BuiltinCanaryProbes.ExtensionError.self) {
            try BuiltinCanaryProbes.registerExtension(id: "bad", variables: ["lower-case"], templates: [], provider: { _ in .init(probes: [], notApplicable: []) })
        }
    }

    /// Changing one template (through the task-local test hook, M5) changes the built-ins' digest, so a new pass is needed.
    @Test func digestChangesWithATemplate() {
        let before = BuiltinCanaryProbes.digest
        #expect(before == BuiltinCanaryProbes.digest)
        let overridden = BuiltinCanaryProbes.testHook.with(overrides: ["crontab": "/usr/bin/crontab -l -x"]) {
            (BuiltinCanaryProbes.digest, CanaryProbeSet.keyDigest(ownerDigest: "none", profileShape: "s"))
        }
        #expect(overridden.0 != before)
        #expect(overridden.1 != CanaryProbeSet.keyDigest(ownerDigest: "none", profileShape: "s"))
        // The digest covers the version and every template, in order; outside the overlay nothing changed.
        #expect(BuiltinCanaryProbes.digest == before)
        #expect(BuiltinCanaryProbes.probes(canaryContextAllPresent()).probes.first { $0.origin == .builtIn("crontab") }?.text.contains("-x") != true)
    }
}
