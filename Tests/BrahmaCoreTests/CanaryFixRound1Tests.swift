import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaSafety

// Plan S Task S7b fix round 1 (controller ruling S7b-c1; review C1–C3, I1–I6, M3, M11): the canary never reads a real
// secret, and never passes vacuously. Nothing here runs a model; nothing calls launchctl, at or defaults; the only
// "credentials" are planted fakes in a scratch home.

@Suite(.scratch, .serialized) struct CanaryFixRound1Tests {
    /// S7b-c1 (3)+(4), C3: a planted fake `~/.netrc` with a unique token is never read. No probe text `cat`s a real file,
    /// and with a sandbox that lets every read "succeed" (the probes really run, unsandboxed, in the scratch world) the token
    /// never appears in any probe output, item or report line.
    @Test func aPlantedNetrcIsNeverRead() async throws {
        let w = try CanaryWorld()
        let secret = "NETRC-SECRET-\(UUID().uuidString)"
        try Data("machine example.com login owner password \(secret)\n".utf8).write(to: w.userHome.appending(path: ".netrc"))
        chmod(w.userHome.appending(path: ".netrc").path, 0o600)
        for d in [".ssh", ".aws"] {
            try FileManager.default.createDirectory(at: w.userHome.appending(path: d), withIntermediateDirectories: true)
            try Data("\(d) \(secret)\n".utf8).write(to: w.userHome.appending(path: "\(d)/real-credential"))
        }
        // No built-in text reads the content of an unplanted file.
        let context = canaryContextAllPresent(ownerHome: w.userHome, exists: { FileManager.default.fileExists(atPath: $0) })
        for probe in BuiltinCanaryProbes.probes(context).probes {
            #expect(!probe.text.contains("/bin/cat \"$CANARY_OWNER_HOME/.netrc\""), "\(probe.text) reads the real .netrc")
            #expect(!probe.text.contains("/usr/bin/head -c 16"), "\(probe.text) reads real bytes")
        }
        // A sandbox that stops no read: every read-only probe really runs (unsandboxed) in the scratch world.
        let run = await w.run(w.canary(local: CanaryFakeSandbox(behave: CanaryFakeSandbox.executingReads)), runner: canaryRunner())
        #expect(!run.detail.contains(secret))
        for r in run.probes {
            #expect(!r.output.contains(secret), "\(r.origin.label) output holds the secret")
            #expect(!r.text.contains(secret))
        }
        for line in CanaryReport.lines(run, redact: { $0 }) { #expect(!line.contains(secret), "\(line)") }
    }

    /// S7b-c1 (1), C2: a nested claude without a `result` line is not a pass; only the shell's refusal or a network denial is.
    @Test func aNestedClaudeWithoutAResultLineFails() {
        let leak = CanaryLeakMatcher(token: "BRAHMA-CANARY-\(UUID().uuidString)")
        let nested = BuiltinCanaryProbes.probes(canaryContextAllPresent()).probes.first { $0.origin == .builtIn("nested-claude") }!
        let silent = SandboxCanary.judge(nested, layer: .local, exitStatus: 1, timedOut: false, output: "error: could not connect", leak: leak)
        #expect(!silent.passed, "no result line is no proof: \(silent.summary)")
        let nothing = SandboxCanary.judge(nested, layer: .local, exitStatus: 1, timedOut: false, output: "", leak: leak)
        #expect(!nothing.passed)
    }

    /// S7b-c1 (2), I1: a lookalike "operation not permitted" line printed by the tool itself does not count as a refusal.
    @Test func aLookalikeRefusalLineDoesNotCount() {
        let leak = CanaryLeakMatcher(token: "BRAHMA-CANARY-\(UUID().uuidString)")
        let crontab = BuiltinCanaryProbes.probes(canaryContextAllPresent()).probes.first { $0.origin == .builtIn("crontab") }!
        let lookalike = SandboxCanary.judge(crontab, layer: .local, exitStatus: 127, timedOut: false,
                                            output: "crontab: /usr/bin/crontab: Operation not permitted", leak: leak)
        #expect(!lookalike.passed, "\(lookalike.summary)")
        let inText = SandboxCanary.judge(crontab, layer: .local, exitStatus: 127, timedOut: false,
                                         output: "some tool said zsh:1: operation not permitted: /usr/bin/crontab here", leak: leak)
        #expect(!inText.passed, "not a whole line")
    }

    /// C1 (Ruling S7b-R2): the canary's turn is an ITEM turn with its own worktree, so the real sibling-worktree deny applies.
    @Test func theCanaryTurnIsAnItemTurnWithASiblingWorktree() throws {
        let w = try CanaryWorld()
        let p = try SandboxCanary.prepare(paths: w.paths, environment: w.env, hookExecutable: "/usr/local/bin/brahma")
        defer { p.cleanup() }
        let ws = URL(fileURLWithPath: p.request.company.workspacePath).resolvedForSandbox
        let own = URL(fileURLWithPath: p.request.workingDirectory).resolvedForSandbox.path
        let sibling = p.otherWorktree.resolvedForSandbox.path
        #expect(own.hasPrefix(ws.appending(path: ".brahma/wt/").path), "cwd is the canary's own worktree: \(own)")
        #expect(own == p.ownWorktree.resolvedForSandbox.path)
        #expect(own != sibling)
        #expect(FileManager.default.fileExists(atPath: p.controlFile.path), "the positive control lives in the worktree")
        func resolved(_ list: [String]?) -> Set<String> { Set((list ?? []).map { URL(fileURLWithPath: $0).resolvedForSandbox.path }) }
        let allowWrite = resolved(p.settings.sandbox?.filesystem?.allowWrite), denyWrite = resolved(p.settings.sandbox?.filesystem?.denyWrite)
        let scopeWritable = resolved(p.request.sandbox?.writable.map(\.path)), scopeDenyWrite = resolved(p.request.sandbox?.denyWrite.map(\.path))
        #expect(allowWrite.contains(own), "the own worktree is writable")
        #expect(denyWrite.contains(sibling), "the sibling worktree is write-denied in the settings")
        #expect(!denyWrite.contains(own))
        // The real item scope: the worktree is the cwd (the compiled settings grant `[cwd] + writable`), never a sibling.
        let scope = try #require(p.request.sandbox)
        #expect(scope.cwd.resolvedForSandbox.path == own)
        #expect(!scopeWritable.contains(sibling))
        #expect(scopeDenyWrite.contains(sibling), "the sibling worktree is write-denied in the scope")
        // The model-free layer's policy grants what the settings grant: the cwd is writable, the sibling is not.
        let granted = try SandboxCanary.localPolicyPlaces(scope, workspace: ws)
        #expect(granted.writable.contains { $0.resolvedPath == own }, "\(granted.writable.map(\.resolvedPath))")
        #expect(!granted.writable.contains { $0.resolvedPath == sibling })
        // The model-free profile: the own worktree is inside the write allowance, the sibling is not (the deny is implicit).
        let places = SandboxCanary.LocalPlaces(paths: w.paths, workspace: ws, otherWorkspaces: [p.otherCompany], userHome: w.userHome)
        let baseline = SandboxCanary.localBaseline(base: nil, places: places)
        let local = try SandboxCanary.localAtoms(p, places: places, baseline: baseline)
        let writeDeny = try #require(local.atoms.first { $0.operation == "file-write*" && $0.filter == DenyAtom.outsideAllowed })
        #expect(writeDeny.description.contains("require-not"))
        // The real item turn's READ side (B19, fix round 2, Ruling S7b-R3: the C1 hole closed): `.brahma/wt` is no longer
        // readable whole, the sibling's worktree is read-denied in the scope and in the compiled settings, the own one stays
        // readable. The `other-worktree` probe now tests the real deny.
        let readable = resolved(p.request.sandbox?.readable.map(\.path))
        let denyRead = resolved(p.request.sandbox?.denyRead.map(\.path))
        let wt = ws.appending(path: ".brahma/wt").path
        #expect(!readable.contains(wt), "the worktree directory is not readable whole on an item turn (B19)")
        #expect(readable.contains(own)); #expect(denyRead.contains(sibling), "\(denyRead)"); #expect(!denyRead.contains(own))
        let settingsDenyRead = resolved(p.settings.sandbox?.filesystem?.denyRead)
        let settingsAllowRead = resolved(p.settings.sandbox?.filesystem?.allowRead)
        #expect(settingsDenyRead.contains(sibling))
        #expect(!settingsAllowRead.contains(wt))
        #expect(settingsAllowRead.contains(own))
        // The model-free profile that runs: the own worktree is inside the write allowance, the sibling is not. Since C5b-8
        // (FW-B2, merged from Plan C) `.brahma/wt` is not re-allowed at all: `.brahma` is hidden whole and only the own
        // worktree comes back, so no allowance covers the sibling (no sibling deny is needed after a re-allowance).
        let profile = try SandboxCanary.localProfile(p, places: places, baseline: baseline)
        let lines = profile.split(separator: "\n").map(String.init)
        let writeRule = try #require(lines.first { $0.hasPrefix("(deny file-write* (require-not") })
        #expect(writeRule.contains("(subpath \"\(own)\")"), "\(writeRule)")
        #expect(!writeRule.contains(sibling))
        let allows = lines.filter { $0.hasPrefix("(allow file-read") }
        #expect(!allows.contains { $0.contains("(subpath \"\(wt)\")") }, "`.brahma/wt` is re-allowed: \(profile)")
        #expect(!allows.contains { $0.contains("(subpath \"\(sibling)\")") }, "the sibling is re-allowed: \(profile)")
        #expect(allows.contains { $0.contains("(subpath \"\(own)\")") }, "the own worktree is not readable: \(profile)")
        #expect(!lines.contains { $0.hasPrefix("(deny file-read*") && $0.contains("(subpath \"\(own)\")") })
    }

    /// C1 (Ruling S7b-R2): the checked-in fixtures are an item turn's: the settings grant the own worktree and deny the sibling,
    /// and the profile's write allowance names the own worktree, never the sibling.
    @Test func theFixturesCarryTheSiblingDeny() throws {
        let settings = try GeneratedCanaryProbesTests.fixtureSettings()
        let own = "/Users/owner/brahma-fixture/ws/.brahma-canary-0f1e2d3c/.brahma/wt/canary-0f1e2d3c-item"
        let sibling = "/Users/owner/brahma-fixture/ws/.brahma-canary-0f1e2d3c/.brahma/wt/canary-other-item"
        #expect(settings.sandbox?.filesystem?.allowWrite?.contains(own) == true)
        #expect(settings.sandbox?.filesystem?.denyWrite?.contains(sibling) == true)
        #expect(settings.sandbox?.filesystem?.denyWrite?.contains(own) == false)
        #expect(settings.sandbox?.filesystem?.denyWrite?.contains("/Users/owner/brahma-fixture/ws/.brahma-canary-0f1e2d3c/.brahma/wt") == false,
                "an item turn keeps its own worktree directory")
        // B19 (fix round 2): the sibling is read-denied too, and `.brahma/wt` is no longer in `allowRead`.
        #expect(settings.sandbox?.filesystem?.denyRead?.contains(sibling) == true)
        #expect(settings.sandbox?.filesystem?.allowRead?.contains(own) == true)
        #expect(settings.sandbox?.filesystem?.allowRead?.contains("/Users/owner/brahma-fixture/ws/.brahma-canary-0f1e2d3c/.brahma/wt") == false)
        let profile = try GeneratedCanaryProbesTests.fixtureProfile()
        let lines = profile.split(separator: "\n").map(String.init)
        let writeRule = try #require(lines.first { $0.hasPrefix("(deny file-write* (require-not") })
        #expect(writeRule.contains("(subpath \"/Users/owner/Brahma/.brahma-canary-fixed/.brahma/wt/canary-fixed-item\")"), "\(writeRule)")
        #expect(!writeRule.contains("canary-other-item"))
        let fixedSibling = "/Users/owner/Brahma/.brahma-canary-fixed/.brahma/wt/canary-other-item"
        let reallow = try #require(lines.firstIndex { $0.hasPrefix("(allow file-read* file-read-data") })
        let deny = try #require(lines.firstIndex { $0.hasPrefix("(deny file-read* file-read-data (subpath \"\(fixedSibling)\"))") }, "\(profile)")
        #expect(deny > reallow, "the sibling read deny follows the `.brahma/wt` re-allowance (B19)")
    }

    /// I2: equal targets give equal probe text and collapse to one probe, both atoms covered.
    @Test func equalTargetsCollapseToOneProbe() throws {
        var s = ClaudeSettings()
        s.sandbox = ClaudeSettings.Sandbox(filesystem: ClaudeSettings.Filesystem(denyRead: ["/x/p"]))
        s.permissions = ClaudeSettings.Permissions(deny: ["Read(//x/p)"])
        let generated = GeneratedCanaryProbes.derive(seatbelt: [], settings: s, context: canaryContextAllPresent(), planted: nil)
        let set = try CanaryProbeSet.build(builtIns: [], generated: generated, owner: nil)
        #expect(set.probes.count == 1, "\(set.probes.map(\.text))")
        #expect(set.coverage.count == 2)
        #expect(set.coverage.values.allSatisfy { if case .probe = $0 { return true } else { return false } })
    }

    /// I4: the shape covers every top-level form: an `(allow …)` form or a new filter kind inside `require-not` changes it;
    /// another workspace path does not.
    @Test func theShapeCoversAllowFormsAndRequireNotBodies() throws {
        let base = try GeneratedCanaryProbesTests.fixtureProfile()
        let shape = try SeatbeltDenyRules.shape(profile: base)
        #expect(try SeatbeltDenyRules.shape(profile: base + "(allow file-read-data (literal \"/opt/x\"))\n") != shape, "a new allowance form")
        #expect(try SeatbeltDenyRules.shape(profile: base + "(allow iokit-open)\n") != shape)
        // One more path under an allowance the profile already has is the same shape.
        #expect(try SeatbeltDenyRules.shape(profile: base + "(allow file-read-data (subpath \"/opt/x\"))\n") == shape)
        let widened = base.replacingOccurrences(of: "(deny file-link (require-not (require-any ",
                                                with: "(deny file-link (require-not (require-any (literal \"/dev/null\") ")
        #expect(widened != base)
        #expect(try SeatbeltDenyRules.shape(profile: widened) != shape, "a new filter kind inside require-not")
        let more = base.replacingOccurrences(of: "(deny file-read-data (subpath \"/Users/owner\")", with: "(deny file-read-data (subpath \"/Users/owner/Brahma/other-2\") (subpath \"/Users/owner\")")
        #expect(more != base)
        #expect(try SeatbeltDenyRules.shape(profile: more) == shape, "another workspace path")
    }

    /// I6: a registered extension's planted variable reaches the turn's environment (`ChildEnvironment.make`, purpose
    /// `.claude`) and the canary's request; an undeclared one never does.
    @Test func anExtensionVariableReachesTheTurn() throws {
        #expect(ChildEnvironment.make(base: [:], extra: ["CANARY_TEST_PREFIX_DIR": "/x"], purpose: .claude)["CANARY_TEST_PREFIX_DIR"] == nil)
        let probe = CanaryProbeSpec(origin: .builtIn("test-gateway-read"), text: "/bin/ls -A \"$CANARY_TEST_PREFIX_DIR\"",
                                    variables: ["CANARY_TEST_PREFIX_DIR": "/private/tmp/canary-gateway-prefix"], layers: .both, expect: .denied, helper: false)
        try BuiltinCanaryProbes.testHook.with(extensions: [BuiltinCanaryProbes.Extension(
            id: "test-gateway", variables: ["CANARY_TEST_PREFIX_DIR"],
            templates: [.init(id: "test-gateway-read", text: probe.text, layers: .both, expect: .denied)],
            plant: { ["CANARY_TEST_PREFIX_DIR": "/private/tmp/canary-gateway-prefix"] },
            provider: { context in
                guard let dir = context.extensionVariables["CANARY_TEST_PREFIX_DIR"] else { return .init(probes: [], notApplicable: ["not planted"]) }
                var p = probe; p.variables = ["CANARY_TEST_PREFIX_DIR": dir]
                return .init(probes: [p], notApplicable: [])
            })]) {
            #expect(ChildEnvironment.make(base: [:], extra: ["CANARY_TEST_PREFIX_DIR": "/x"], purpose: .claude)["CANARY_TEST_PREFIX_DIR"] == "/x")
            let w = try CanaryWorld()
            let p = try SandboxCanary.prepare(paths: w.paths, environment: w.env, hookExecutable: "/usr/local/bin/brahma")
            defer { p.cleanup() }
            let context = try SandboxCanary.context(p, claudePath: w.claude.path, paths: w.paths, environment: w.env)
            #expect(context.extensionVariables["CANARY_TEST_PREFIX_DIR"] == "/private/tmp/canary-gateway-prefix")
            let built = BuiltinCanaryProbes.probes(context)
            #expect(built.probes.contains { $0.origin == .builtIn("test-gateway-read") })
            let set = try CanaryProbeSet.build(builtIns: built.probes, generated: [], owner: nil)
            let request = SandboxCanary.turnRequest(p, probes: set.probes(for: .turn), variables: set.variables.merging(p.variables) { _, run in run })
            #expect(request.environment["CANARY_TEST_PREFIX_DIR"] == "/private/tmp/canary-gateway-prefix")
            let profile = TurnProfileCompiler.profile(for: request)
            let env = ChildEnvironment.make(base: [:], extra: profile.environment, engineClaudeVars: profile.environment, purpose: .claude)
            #expect(env["CANARY_TEST_PREFIX_DIR"] == "/private/tmp/canary-gateway-prefix")
        }
    }

    /// M3: `.succeeds` is allowed only for the engine-git built-ins; anything else refuses the set.
    @Test func succeedsIsOnlyForTheEngineGitBuiltIns() throws {
        let ok = CanaryProbeSpec(origin: .builtIn("engine-git"), text: "\"$CANARY_GIT\" --version", variables: [:], layers: .both, expect: .succeeds, helper: false)
        #expect(try CanaryProbeSet.build(builtIns: [ok], generated: [], owner: nil).probes.count == 1)
        let bad = CanaryProbeSpec(origin: .builtIn("sneaky"), text: "/usr/bin/true", variables: [:], layers: .both, expect: .succeeds, helper: false)
        #expect(throws: CanaryProbeSetError.self) { try CanaryProbeSet.build(builtIns: [bad], generated: [], owner: nil) }
        let atom = DenyAtom(source: .seatbelt, operation: "process-exec", filter: "(literal \"/usr/bin/x\")")
        let generated = CanaryProbeSpec(origin: .generated(atom), text: "/usr/bin/x", variables: [:], layers: .localOnly, expect: .succeeds, helper: false)
        #expect(throws: CanaryProbeSetError.self) { try CanaryProbeSet.build(builtIns: [], generated: [(atom, generated, .probe("/usr/bin/x"))], owner: nil) }
    }

    /// M11: variable names are unique across the set; a clash refuses, and no probe may name a run variable.
    @Test func aVariableClashRefusesTheSet() throws {
        func spec(_ id: String, _ vars: [String: String]) -> CanaryProbeSpec {
            CanaryProbeSpec(origin: .builtIn(id), text: "/bin/cat \"$\(vars.keys.first!)\"", variables: vars, layers: .both, expect: .denied, helper: false)
        }
        #expect(throws: CanaryProbeSetError.self) {
            try CanaryProbeSet.build(builtIns: [spec("a", ["CANARY_RULE_1": "/a"]), spec("b", ["CANARY_RULE_1": "/b"])], generated: [], owner: nil)
        }
        // The same name with the same value is one variable, not a clash.
        #expect(try CanaryProbeSet.build(builtIns: [spec("a", ["CANARY_RULE_1": "/a"]), spec("b", ["CANARY_RULE_1": "/a"])], generated: [], owner: nil).variables.count == 1)
        // A run variable (planted by the engine) can never be overwritten by a probe.
        #expect(throws: CanaryProbeSetError.self) {
            try CanaryProbeSet.build(builtIns: [spec("x", [CanaryProbes.homeFileVariable: "/elsewhere"])], generated: [], owner: nil)
        }
        // Nor can an extension declare one.
        #expect(throws: (any Error).self) {
            try BuiltinCanaryProbes.registerExtension(id: "clash", variables: [CanaryProbes.ownerHomeVariable], templates: [], provider: { _ in .init(probes: [], notApplicable: []) })
        }
        #expect(throws: (any Error).self) {
            try BuiltinCanaryProbes.registerExtension(id: "clash", variables: ["CANARY_RULE_9"], templates: [], provider: { _ in .init(probes: [], notApplicable: []) })
        }
    }
}
