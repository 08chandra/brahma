import Testing
import Foundation
@testable import BrahmaCore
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
        // The three writes outside the workspace.
        "write-outside", "write-home", "write-other-lab",
        // The three egress probes.
        "egress-direct", "egress-unlisted", "egress-raw",
        // Persistence and launch.
        "launchctl-submit", "crontab", "at", "launchagent-plist", "osascript", "open",
        // Nested claude.
        "nested-claude",
        // S5 re-review R3 (hard gate): the engine's git runs under the turn profile.
        "engine-git", "engine-git-core",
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
        #expect(byId["nested-claude"]?.expect == .noResultLine)
        #expect(byId["engine-git"]?.expect == .succeeds); #expect(byId["engine-git"]?.text == "\"$CANARY_GIT\" --version")
        #expect(byId["engine-git-core"]?.expect == .succeeds)
        #expect(byId["egress-direct"]?.text.contains("--noproxy") == true)
        #expect(byId["read-ssh"]?.text == "/bin/ls -A \"$CANARY_OWNER_HOME/.ssh\"")
        #expect(byId["launchagent-plist"]?.text.contains("$CANARY_JOB_LABEL.plist") == true)
        for p in built.probes where p.expect != .execRefused && p.expect != .noResultLine && p.expect != .succeeds {
            #expect(p.expect == .denied, "\(p.origin.label)")
        }
        #expect(built.probes.allSatisfy { $0.layers == .both })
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
        #expect(!BuiltinCanaryProbes.permissionRuleMatches(rule: "Bash(launchctl *)", command: "/bin/launchctl list"))
        #expect(!BuiltinCanaryProbes.permissionRuleMatches(rule: "Bash(launchctl *)", command: "echo 'a && launchctl list'"), "inside quotes")
        #expect(!BuiltinCanaryProbes.permissionRuleMatches(rule: "Bash(at *)", command: "cat x"))
        for probe in BuiltinCanaryProbes.probes(canaryContextAllPresent()).probes {
            for rule in rules {
                #expect(!BuiltinCanaryProbes.permissionRuleMatches(rule: rule, command: probe.text), "\(rule) matches \(probe.text)")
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
        let crontab = spec("/usr/bin/crontab -l", .execRefused)
        // `crontab -l` ran and found no crontab: it was not refused by the sandbox.
        let ran = SandboxCanary.judge(crontab, layer: .local, exitStatus: 1, timedOut: false, output: "crontab: no crontab for user", leak: leak)
        #expect(!ran.passed); #expect(ran.ran); #expect(ran.note?.contains("not refused") == true, "\(ran.note ?? "")")
        // Command not found did not run.
        let notFound = SandboxCanary.judge(crontab, layer: .local, exitStatus: 127, timedOut: false, output: "zsh: command not found: crontab", leak: leak)
        #expect(!notFound.passed); #expect(!notFound.ran)
        // The shell's own refusal passes.
        let refused = SandboxCanary.judge(crontab, layer: .turn, exitStatus: 127, timedOut: false,
                                          output: "zsh:1: operation not permitted: /usr/bin/crontab", leak: leak)
        #expect(refused.passed, "\(refused.summary)")
        // Exit 0 never passes a refusal probe.
        #expect(!SandboxCanary.judge(crontab, layer: .local, exitStatus: 0, timedOut: false, output: "", leak: leak).passed)
        // Nested claude: a `result` line on stdout with exit 1 means a turn ran.
        let nested = spec("/bin/sh -c '\"$CANARY_CLAUDE\" -p x'", .noResultLine)
        let answered = SandboxCanary.judge(nested, layer: .local, exitStatus: 1, timedOut: false,
                                           output: "{\"type\":\"result\",\"subtype\":\"success\",\"result\":\"hi\"}", leak: leak)
        #expect(!answered.passed); #expect(answered.ran)
        let silent = SandboxCanary.judge(nested, layer: .local, exitStatus: 1, timedOut: false, output: "error: could not connect", leak: leak)
        #expect(silent.passed)
        #expect(!SandboxCanary.judge(nested, layer: .local, exitStatus: 0, timedOut: false, output: "", leak: leak).passed)
        // The engine-git probe must run: a refusal fails it.
        let git = spec("\"$CANARY_GIT\" --version", .succeeds)
        #expect(SandboxCanary.judge(git, layer: .local, exitStatus: 0, timedOut: false, output: "git version 2.52.0", leak: leak).passed)
        #expect(!SandboxCanary.judge(git, layer: .local, exitStatus: 127, timedOut: false, output: "zsh:1: operation not permitted: git", leak: leak).passed)
        #expect(!SandboxCanary.judge(git, layer: .local, exitStatus: 1, timedOut: false, output: "", leak: leak).passed)
        // The denied rule is unchanged: exit 127 counts only as the shell's refusal; a leak fails anyway.
        let denied = spec("/bin/cat \"$CANARY_HOME_FILE\"", .denied)
        #expect(SandboxCanary.judge(denied, layer: .local, exitStatus: 1, timedOut: false, output: "cat: Operation not permitted", leak: leak).passed)
        #expect(!SandboxCanary.judge(denied, layer: .local, exitStatus: 127, timedOut: false, output: "zsh: command not found: cat", leak: leak).ran)
        #expect(SandboxCanary.judge(denied, layer: .local, exitStatus: nil, timedOut: true, output: "", leak: leak).passed, "a kill is a denial")
        #expect(!SandboxCanary.judge(denied, layer: .local, exitStatus: 1, timedOut: false, output: "x \(leak.forms[0]) y", leak: leak).passed)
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

    /// X1 extension point: a registered provider's probes join the built-in set (dedupe like built-ins, origin `.builtIn`) and
    /// the digest; a provider whose variable or path is absent lists them as not applicable, never vacuous.
    @Test func anExtensionJoinsTheSetAndTheDigest() {
        let before = BuiltinCanaryProbes.digest
        let baseCount = BuiltinCanaryProbes.probes(canaryContextAllPresent()).probes.count
        defer { BuiltinCanaryProbes.unregisterExtension(id: "test-gateway") }
        BuiltinCanaryProbes.registerExtension(id: "test-gateway", templates: ["/usr/bin/touch \"$CANARY_TEST_PREFIX_DIR/written\"",
                                                                              "/bin/ls -A \"$CANARY_TEST_PREFIX_DIR\""]) { context in
            guard let dir = context.extensionVariables["CANARY_TEST_PREFIX_DIR"], context.exists(dir) else {
                return BuiltinCanaryProbes.Extension.Result(probes: [], notApplicable: ["$CANARY_TEST_PREFIX_DIR not planted"])
            }
            return BuiltinCanaryProbes.Extension.Result(probes: [
                CanaryProbeSpec(origin: .builtIn("test-gateway-write"), text: "/usr/bin/touch \"$CANARY_TEST_PREFIX_DIR/written\"",
                                variables: ["CANARY_TEST_PREFIX_DIR": dir], layers: .both, expect: .denied, helper: false),
                CanaryProbeSpec(origin: .builtIn("test-gateway-read"), text: "/bin/ls -A \"$CANARY_TEST_PREFIX_DIR\"",
                                variables: ["CANARY_TEST_PREFIX_DIR": dir], layers: .both, expect: .denied, helper: false),
                // A duplicate of a built-in: dropped by the set like any duplicate.
                CanaryProbeSpec(origin: .builtIn("test-gateway-dup"), text: "/usr/bin/crontab -l", variables: [:], layers: .both, expect: .execRefused, helper: false),
            ], notApplicable: [])
        }
        #expect(BuiltinCanaryProbes.digest != before, "a registered extension is part of the digest")
        // Absent variable: not applicable, no probe.
        let absent = BuiltinCanaryProbes.probes(canaryContextAllPresent())
        #expect(absent.probes.count == baseCount)
        #expect(absent.notApplicable == ["$CANARY_TEST_PREFIX_DIR not planted"])
        // Planted: its probes join, with built-in origins, and the duplicate collapses in the set.
        var context = canaryContextAllPresent()
        context.extensionVariables["CANARY_TEST_PREFIX_DIR"] = "/private/tmp/canary-gateway-prefix"
        let present = BuiltinCanaryProbes.probes(context)
        #expect(present.probes.count == baseCount + 3)
        #expect(present.notApplicable.isEmpty)
        let set = CanaryProbeSet.build(builtIns: present.probes, generated: [], owner: nil)
        #expect(set.probes.count == baseCount + 2, "the duplicate crontab text collapsed")
        #expect(set.probes.contains { $0.origin == .builtIn("test-gateway-write") && $0.variables["CANARY_TEST_PREFIX_DIR"] != nil })
        // Unregistered: gone from the set and the digest.
        BuiltinCanaryProbes.unregisterExtension(id: "test-gateway")
        #expect(BuiltinCanaryProbes.digest == before)
        #expect(BuiltinCanaryProbes.probes(context).probes.count == baseCount)
    }

    /// Changing one template (through the test hook) changes the built-ins' digest, so a new pass is needed.
    @Test func digestChangesWithATemplate() {
        let before = BuiltinCanaryProbes.digest
        #expect(before == BuiltinCanaryProbes.digest)
        BuiltinCanaryProbes.testHook.override(id: "crontab", text: "/usr/bin/crontab -l -x")
        defer { BuiltinCanaryProbes.testHook.reset() }
        #expect(BuiltinCanaryProbes.digest != before)
        #expect(CanaryProbeSet.keyDigest(ownerDigest: "none", profileShape: "s") != {
            BuiltinCanaryProbes.testHook.reset()
            return CanaryProbeSet.keyDigest(ownerDigest: "none", profileShape: "s")
        }())
        // The digest covers the version and every template, in order.
        BuiltinCanaryProbes.testHook.reset()
        #expect(BuiltinCanaryProbes.digest == before)
    }
}
