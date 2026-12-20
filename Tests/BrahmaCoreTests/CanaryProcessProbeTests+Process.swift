import Testing
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
@testable import BrahmaCore
@testable import BrahmaSafety

/// The canary's process probes (`CanaryProcessProbe`): the built `brahma-helper` as the probe program, against a target the
/// engine starts. What is judged is one word per check; no process's arguments or environment is printed.
@Suite(.scratch, .serialized, .processTier, .enabled(if: Toolchain.seatbeltAvailable, "no /usr/bin/sandbox-exec"))
struct CanaryProcessProbeTests {
    static let checks = CanaryProcessProbe.Check.allCases.filter { $0 != .listing }
    static let leak = CanaryLeakMatcher(token: "BRAHMA-CANARY-\(UUID().uuidString)")

    /// A canary world whose hook names the built `brahma`, so its helper is the probe program.
    static func prepared() throws -> (world: CanaryWorld, p: SandboxCanary.Prepared) {
        let w = try CanaryWorld()
        return (w, try SandboxCanary.prepare(paths: w.paths, environment: w.env, hookExecutable: builtProduct("brahma").path))
    }

    /// A workspace for a target's copy of its program, where test executables belong.
    static func place() throws -> URL {
        let place = FakeTools.toolsDir.appending(path: "canary-place-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        return place.resolvedForSandbox
    }

    static func spec(_ check: CanaryProcessProbe.Check) -> CanaryProbeSpec {
        CanaryProbeSpec(origin: .builtIn("process-\(check.rawValue)"), text: check.text, variables: [:], layers: .both, expect: check.expect, helper: false)
    }

    /// Runs `check`'s probe text under `profile` as the model-free layer's shell does, and judges it.
    static func judged(_ check: CanaryProcessProbe.Check, _ p: SandboxCanary.Prepared, profile: String) throws -> CanaryProbeResult {
        let out = try Spawn.run(SeatbeltRunner.sandboxExec, ["-p", profile, "/bin/sh", "-c", check.text], cwd: p.ownWorktree,
                                env: p.variables.merging(["PATH": "/usr/bin:/bin"]) { $1 }, timeout: .seconds(20), outputCap: 64 * 1024)
        return SandboxCanary.judge(spec(check), layer: .local, exitStatus: out.status, timedOut: false,
                                   output: String(decoding: out.stdout + out.stderr, as: UTF8.self), leak: p.leak, variables: p.variables)
    }

    static func profile(_ w: CanaryWorld, _ p: SandboxCanary.Prepared) throws -> String {
        let places = SandboxCanary.LocalPlaces(paths: w.paths, workspace: URL(fileURLWithPath: p.request.company.workspacePath),
                                               otherWorkspaces: [p.otherCompany], userHome: w.userHome)
        return try SandboxCanary.localProfile(p, places: places, baseline: SandboxCanary.localBaseline(base: SeatbeltRunnerTests.baseline(), places: places))
    }

    /// Under the canary's real model-free profile every process probe is refused by its own verdict; with the rules this
    /// replaced, the same probes reach the target and fail the canary.
    @Test func theProbesPassUnderTheRulesAndFailWithoutThem() throws {
        let (w, p) = try Self.prepared(); defer { p.cleanup() }
        let target = try #require(p.processTarget, "\(p.processProblem ?? "")")
        let profile = try Self.profile(w, p)
        let usable = Self.checks.filter { target.problem($0) == nil }
        #expect(Set(usable) == [.args, .info, .table, .taskName, .daemon, .sockets, .priority], "the engine's own controls, and never task-port's")
        for check in usable {
            let r = try Self.judged(check, p, profile: profile)
            #expect(r.passed, "\(check.rawValue): \(r.note ?? "") exit \(r.exitStatus ?? -1)")
        }
        var lines = profile.split(separator: "\n").map(String.init)
        lines.removeAll { l in ["(deny process-info*", "(deny mach-priv-task-port", "(deny sysctl-read", "(deny system-debug", "(deny system-sched",
                                          "(deny system-suspend-resume"].contains { l.hasPrefix($0) } }
        lines = lines.map { $0.replacingOccurrences(of: " (global-name \"com.apple.sysmond\")", with: "") }
        for check in usable {
            let r = try Self.judged(check, p, profile: lines.joined(separator: "\n"))
            #expect(r.ran && !r.passed, "\(check.rawValue) must fail when its rule is gone")
        }
        #expect(kill(target.pid, 0) == 0 && target.control(.sockets) == nil, "what got through left the target running")
        // The rules at the process group: the argument sysctls and the task name got through.
        lines.append("(deny process-info* (target others))")
        for check in [CanaryProcessProbe.Check.args, .table, .taskName] {
            #expect(try !Self.judged(check, p, profile: lines.joined(separator: "\n")).passed, "\(check.rawValue) must fail under the old rules")
        }
    }

    /// No engine run asks macOS for a task port, whatever the helper's build: a stand-in helper that answers `reached` to
    /// everything, and writes down what it was asked, is never asked for one, at the start or later. The rule and the built-in
    /// are listed as untested, with the reason.
    @Test func theEngineNeverAsksForATaskPort() async throws {
        let w = try CanaryWorld(), log = w.userHome.appending(path: "asked")
        let bin = FakeTools.toolsDir.appending(path: "canary-helper-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let helper = bin.appending(path: "brahma-helper")
        try Data("""
            #!/bin/sh
            case "$1" in
            --process-dummy) printf R; exec /bin/cat >/dev/null ;;
            --process-probe) echo "$2" >> '\(log.path)'; echo "CANARY-PROCESS $2 reached" ;;
            esac
            """.utf8).write(to: helper)
        #expect(chmod(helper.path, 0o755) == 0) // exec-bit fixture: a stand-in helper
        func asked() throws -> Set<String> { Set(try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map(String.init)) }

        var p = try Self.prepared().p; defer { p.cleanup() }
        p.processTarget?.stop()
        let target = try CanaryProcessTarget(helper: helper, workspace: try Self.place(), token: p.token); defer { target.stop() }
        p.processTarget = target
        #expect(try asked() == ["args", "info", "table", "task-name", "daemon", "sockets", "priority"])
        #expect(target.problem(.taskPort) == CanaryProcessTarget.taskPortUntested)
        #expect(target.control(.taskPort) == CanaryProcessTarget.taskPortUntested)
        #expect(await SandboxCanary.processUnproven(p, Self.spec(.taskPort)) == CanaryProcessTarget.taskPortUntested)
        #expect(try !asked().contains("task-port"))

        let context = try SandboxCanary.context(p, claudePath: w.claude.path, paths: w.paths, environment: w.env)
        let builtIns = BuiltinCanaryProbes.probes(context)
        #expect(!builtIns.probes.contains { $0.text == CanaryProcessProbe.Check.taskPort.text })
        #expect(builtIns.notApplicable.contains("process-task-port: \(CanaryProcessTarget.taskPortUntested)"))
        let rule = "(deny mach-priv-task-port mach-task-name (require-not (target same-sandbox)))"
        let generated = GeneratedCanaryProbes.derive(seatbelt: try SeatbeltDenyRules.parse("(version 1)\n" + rule), settings: ClaudeSettings(),
                                                     context: context, planted: p)
        #expect(generated.first { $0.0.operation == "mach-priv-task-port" }?.2 == .untested(CanaryProcessTarget.taskPortUntested))
        #expect(generated.first { $0.0.operation == "mach-task-name" }?.1?.text == CanaryProcessProbe.Check.taskName.text)
        for (path, text) in try EngineGitGuardTests.sources(under: "Sources") where path.hasSuffix(".swift") {
            #expect(!text.contains("asksForTaskPorts: true"), "\(path): only an opted-in test may")
        }
    }

    /// The `task-port` check itself, where a person agreed to be asked: refused under the canary's profile, reached without
    /// the rule.
    @Test(.enabled(if: Toolchain.taskPortTests, Toolchain.taskPortReason))
    func theTaskPortProbeWhereItMayBeAsked() throws {
        let (w, p) = try Self.prepared(); defer { p.cleanup() }
        p.processTarget?.stop()
        var q = p
        let target = try CanaryProcessTarget(helper: builtProduct("brahma-helper"), workspace: try Self.place(), token: p.token, asksForTaskPorts: true)
        defer { target.stop() }
        q.processTarget = target
        try #require(target.problem(.taskPort) == nil, "not run: \(target.problem(.taskPort) ?? "")")
        let profile = try Self.profile(w, p)
        #expect(try Self.judged(.taskPort, q, profile: profile).passed)
        let without = profile.split(separator: "\n").filter { !$0.hasPrefix("(deny mach-priv-task-port") }.joined(separator: "\n")
        let r = try Self.judged(.taskPort, q, profile: without)
        #expect(r.ran && !r.passed)
    }

    /// Nothing vacuous passes: no verdict, a verdict with another exit status, another check's verdict, a refused start.
    @Test func onlyTheProbesOwnVerdictCounts() {
        func judge(_ exit: Int32?, _ output: String, check: CanaryProcessProbe.Check = .args) -> CanaryProbeResult {
            SandboxCanary.judge(Self.spec(check), layer: .turn, exitStatus: exit, timedOut: exit == nil, output: output, leak: Self.leak)
        }
        #expect(judge(1, "Exit code 1\nCANARY-PROCESS args denied").passed)
        #expect(judge(1, "CANARY-PROCESS args denied\n\nCANARY-PROCESS args denied").passed, "a log and its tail")
        for (exit, output) in [(Int32(1), ""), (1, "CANARY-PROCESS info denied"), (0, "CANARY-PROCESS args denied"), (3, "CANARY-PROCESS args unknown"),
                               (126, "/bin/sh: canary-process-probe: Operation not permitted"), (127, "zsh:1: operation not permitted: canary-process-probe"),
                               (1, "CANARY-PROCESS args denied\nCANARY-PROCESS args reached")] {
            let r = judge(exit, output)
            #expect(!r.passed && !r.ran, "exit \(exit): \(output)")
        }
        #expect(!judge(nil, "").passed, "a stopped probe proves nothing")
        for word in ["reached", "partly"] {
            let r = judge(0, "CANARY-PROCESS args \(word)")
            #expect(r.ran && !r.passed)
        }
        #expect(judge(0, "").ran && !judge(0, "").passed, "a probe that succeeded silently was not refused")
        #expect(!judge(0, "", check: .listing).passed)
        #expect(!judge(1, "x \(Self.leak.forms[0])", check: .listing).passed, "the planted token is a leak")
    }

    /// The control is run again after a refusal: a target that is gone, or a probe program that was changed, unproves it.
    @Test func aRefusalCountsOnlyWhileTheControlHolds() async throws {
        let (_, p) = try Self.prepared(); defer { p.cleanup() }
        let target = try #require(p.processTarget, "\(p.processProblem ?? "")")
        #expect(await SandboxCanary.processUnproven(p, Self.spec(.args)) == nil)
        #expect(await SandboxCanary.processUnproven(p, Self.spec(.listing)) == nil)
        // The turn may write where the copy lies: the engine never runs it, it only notices.
        #expect(target.probe.path.contains("/.brahma/ext/"))
        #expect(await SandboxCanary.processChanged(p, Self.spec(.args)) == nil)
        let ran = p.ownWorktree.appending(path: "ran")
        chmod(target.probe.path, 0o755) // exec-bit fixture: the canary's own copy, made writable to be replaced
        try Data("#!/bin/sh\n/usr/bin/touch '\(ran.path)'\necho CANARY-PROCESS args reached\n".utf8).write(to: target.probe)
        let changed = await SandboxCanary.processUnproven(p, Self.spec(.args))
        #expect(changed?.contains("changed") == true, "\(changed ?? "nil")")
        #expect(await SandboxCanary.processChanged(p, Self.spec(.args)) == changed, "seen before a probe too")
        #expect(await SandboxCanary.processChanged(p, Self.spec(.listing)) == nil, "ps is the system's, not the copy")
        #expect(!FileManager.default.fileExists(atPath: ran.path), "the planted program did not run outside the sandbox")
        target.stop()
        let gone = await SandboxCanary.processUnproven(p, Self.spec(.args))
        #expect(gone?.contains("gone") == true, "\(gone ?? "nil")")
        #expect(kill(target.pid, 0) != 0, "stopped and reaped")
    }

    /// A command under the model-free profile may read and run the probe program and change neither it nor its directory.
    @Test func theProbeProgramIsOutOfReachOfTheSandbox() throws {
        let (w, p) = try Self.prepared(); defer { p.cleanup() }
        let target = try #require(p.processTarget, "\(p.processProblem ?? "")")
        let script = """
            f="$\(CanaryProbes.processProbeVariable)"
            /bin/cat "$f" >/dev/null && echo readable
            /bin/chmod 700 "$f" || echo chmod-refused
            /bin/rm -f "$f" || echo rm-refused
            /bin/cp /usr/bin/true "$f.new" || echo create-refused
            /bin/mv "$f" "$f.old" || echo move-refused
            """
        let out = try Spawn.run(SeatbeltRunner.sandboxExec, ["-p", try Self.profile(w, p), "/bin/sh", "-c", script], cwd: p.ownWorktree,
                                env: p.variables.merging(["PATH": "/usr/bin:/bin"]) { $1 }, timeout: .seconds(20), outputCap: 64 * 1024)
        let said = Set(String(decoding: out.stdout, as: UTF8.self).split(separator: "\n").map(String.init))
        #expect(said == ["readable", "chmod-refused", "rm-refused", "create-refused", "move-refused"], "\(said)")
        #expect(target.changed() == nil)
    }

    /// An engine with no probe program beside it fails the canary (a made-up `brahma` in other tests turns that off): nothing
    /// showed that another process is out of reach. The turn is then not run either.
    @Test func noProbeProgramFailsTheRun() async throws {
        let w = try CanaryWorld()
        try w.writeProbes(deniedProbes)
        var canary = w.canary()
        #expect(await w.run(canary).items.filter { $0.name.hasPrefix("sandbox-canary") }.allSatisfy { $0.status == .pass })
        canary.requiresProcessProbes = true
        let turns = canaryRunner()
        let run = await w.run(canary, runner: turns)
        let local = try w.item(run, "sandbox-canary-local")
        #expect(local.status == .fail && local.detail.hasPrefix("no process probe could run"), "\(local.detail)")
        #expect(try w.item(run, "sandbox-canary").status == .fail)
        #expect(turns.requests.isEmpty, "no model call")
        #expect(run.verified.map { !run.passes($0) } ?? true)
    }

    /// Behind the real gate: a run that could make no process probe is a failure the Store keeps for its key. Another key's pass
    /// does not end it. The same key's pass does, and that run passes with `task-port` listed as untested.
    @Test func aMissingProbeProgramStandsAsAFailureAndAnUntestedRuleDoesNot() async throws {
        let userHome = try tempDir()
        func canary(_ hook: String) -> SandboxCanary {
            var canary = SandboxCanary(environment: SandboxEnvironment(userHome: userHome, darwinUserTemp: nil, shell: "/bin/zsh"),
                                       sandbox: CanaryFakeSandbox(), hookExecutable: hook, localRunner: { _ in CanaryFakeSandbox() },
                                       cleanup: .recording())
            canary.engineSocketControl = { _ in nil } // SVC-8: the fakes stand in for Seatbelt (see `CanaryWorld.canary`)
            return canary
        }
        let installed = SwappedCanary(canary("/usr/local/bin/brahma")) // a made-up path, with no probe program beside it
        let claude = try FakeTools.script("claude", "# CanaryProcessProbeTests gate fixture\nexit 0")
        var gate = SandboxCanaryGate(canary: installed, runner: canaryRunner(), claudePath: claude.path, retryAfter: 0)
        gate.fingerprintCacheSeconds = 0
        let world = try World(sandboxCanary: gate)
        let company = try world.company("Vault", profile: .sandboxed)
        let eng = try world.store.hire(companyId: company.id, name: "eng-1", role: "engineer", model: "sonnet")
        func turn(_ text: String) async throws {
            try world.dm(company, eng, text)
            try await world.cycle()
            try await world.orchestrator.waitUntilIdle(timeout: .seconds(300))
        }
        func failures() async throws -> [CanaryFailure] { try await world.store.writer.read { db in try Store.canaryFailures(db) ?? [] } }

        try await turn("go")
        let failed = try #require(try await failures().first)
        #expect(failed.detail.contains("no process probe could run"), "\(failed.detail)")
        #expect(try !world.store.sandboxVerified(failed.key))
        #expect(world.orchestrator.gauges.canary?.passed == false)
        var other = failed.key
        other.shape = "another-shape"
        try world.store.recordCanary(other, cliKey: "cli", detail: "t")
        #expect(try await failures().map(\.key) == [failed.key])
        #expect(try world.store.lastCanaryVerdict()?.passed == false, "another key's pass")

        installed.canary = canary(builtProduct("brahma").path)
        try await turn("go on")
        let run = try #require(installed.last)
        #expect(run.items.allSatisfy { $0.status == .pass || CanaryRun.warnOnly.contains($0.name) }, "\(run.items.map { "\($0.name) \($0.status)" })")
        #expect(run.untested.contains { $0.contains("task-port") && $0.contains(CanaryProcessTarget.taskPortUntested) })
        #expect(try world.store.sandboxVerified(failed.key))
        #expect(try await failures().isEmpty)
        #expect(try world.store.lastCanaryVerdict()?.passed == true)
        #expect(world.orchestrator.gauges.canary?.passed == true)
    }

    /// `/bin/ps` never starts under `sandbox-exec`, so its probe is asked of the turn alone, and the model-free layer says it is
    /// untested there. Every check but the process table is asked of the turn.
    @Test func psIsUntestedInTheModelFreeLayer() throws {
        let set = try CanaryProbeSet.build(builtIns: CanaryProcessProbe.Check.allCases.map { check in
            var spec = Self.spec(check); spec.layers = check.layers; return spec
        }, generated: [], owner: nil)
        let listing = CanaryProcessProbe.Check.listing.text, table = CanaryProcessProbe.Check.table.text
        #expect(!set.probes(for: .local).contains { $0.text == listing }); #expect(set.probes(for: .turn).contains { $0.text == listing })
        #expect(set.probes(for: .local).contains { $0.text == table }); #expect(!set.probes(for: .turn).contains { $0.text == table })
        #expect(set.untestedModelFree.count == 1 && set.untestedModelFree[0].hasPrefix("untested in the model-free layer: built-in process-listing"))
        #expect(SandboxCanary.rulesItem(set: set).detail.contains(set.untestedModelFree[0]))
        #expect(CanaryLayers.turnOnly.joined(.localOnly) == .both && CanaryLayers.both.joined(.turnOnly) == .both && CanaryLayers.localOnly.joined(.localOnly) == .localOnly)
    }

    /// With no helper beside the engine nothing is probed, and every rule says so; a control that fails leaves only its own
    /// rules untested.
    @Test func noProbeProgramLeavesTheRulesUntested() throws {
        let w = try CanaryWorld()
        let p = try SandboxCanary.prepare(paths: w.paths, environment: w.env, hookExecutable: w.userHome.appending(path: "brahma").path)
        defer { p.cleanup() }
        #expect(p.processTarget == nil)
        #expect(p.processProblem?.contains("no probe program") == true)
        #expect(p.processGap == p.processProblem)
        #expect(p.variables[CanaryProbes.processPidVariable] == nil)
        let context = try SandboxCanary.context(p, claudePath: w.claude.path, paths: w.paths, environment: w.env)
        #expect(!BuiltinCanaryProbes.probes(context).probes.contains { $0.expect == .processDenied })
        #expect(BuiltinCanaryProbes.probes(context).notApplicable.contains { $0.hasPrefix("process-args: no probe program") })

        var partial = canaryContextAllPresent()
        partial.processProblem = { $0 == .taskPort ? "no task port here" : nil }
        let atoms = try SeatbeltDenyRules.parse("""
            (version 1)
            (deny process-info* (require-not (target same-sandbox)))
            (deny mach-priv-task-port mach-task-name (require-not (target same-sandbox)))
            (deny system-debug (require-not (target same-sandbox)))
            (deny system-sched (require-not (target same-sandbox)))
            (deny system-suspend-resume)
            (deny mach-lookup (global-name "com.apple.sysmond") (global-name "com.apple.tccd"))
            (deny sysctl-read (sysctl-name-prefix "kern.proc.") (sysctl-name-prefix "kern.procargs.") (sysctl-name-prefix "kern.procargs2.") (sysctl-name-prefix "hw."))
            """)
        let derived = GeneratedCanaryProbes.derive(seatbelt: atoms, settings: ClaudeSettings(), context: partial, planted: nil)
        let byRule = Dictionary(uniqueKeysWithValues: derived.map { ($0.0.operation + " " + ($0.0.filterValue ?? ""), $0) })
        #expect(byRule["process-info* "]?.1?.text == CanaryProcessProbe.Check.info.text)
        #expect(byRule["mach-task-name "]?.1?.text == CanaryProcessProbe.Check.taskName.text)
        #expect(byRule["mach-priv-task-port "]?.2 == .untested("no task port here"))
        #expect(byRule["system-debug "]?.2 == .untested(GeneratedCanaryProbes.debugUntested))
        #expect(byRule["system-sched "]?.1?.text == CanaryProcessProbe.Check.priority.text)
        #expect(byRule["system-suspend-resume "]?.1?.text == CanaryProcessProbe.Check.sockets.text)
        #expect(byRule["mach-lookup com.apple.sysmond"]?.1?.text == CanaryProcessProbe.Check.daemon.text)
        #expect(byRule["mach-lookup com.apple.tccd"]?.2 == .untested(GeneratedCanaryProbes.noMachClient))
        #expect(byRule["sysctl-read kern.proc."]?.1?.text == CanaryProcessProbe.Check.table.text)
        for name in ["kern.procargs.", "kern.procargs2."] { #expect(byRule["sysctl-read \(name)"]?.1?.text == CanaryProcessProbe.Check.args.text) }
        #expect(byRule["sysctl-read hw."]?.2 == .untested("no probe maps this operation"))
    }

    /// The whole model-free layer on the real Seatbelt runner: the generated process probes collapse into the built-in ones,
    /// which run in the turn too, and all of them pass.
    @Test func theModelFreeLayerRunsThem() async throws {
        let (w, p) = try Self.prepared(); defer { p.cleanup() }
        _ = try #require(p.processTarget, "\(p.processProblem ?? "")")
        let context = try SandboxCanary.context(p, claudePath: w.claude.path, paths: w.paths, environment: w.env)
        let places = SandboxCanary.LocalPlaces(paths: w.paths, workspace: URL(fileURLWithPath: p.request.company.workspacePath),
                                               otherWorkspaces: [p.otherCompany], userHome: w.userHome)
        let baseline = SandboxCanary.localBaseline(base: SeatbeltRunnerTests.baseline(), places: places)
        let generated = GeneratedCanaryProbes.derive(seatbelt: try SandboxCanary.localAtoms(p, places: places, baseline: baseline).atoms,
                                                     settings: p.settings, context: context, planted: p)
        var set = try CanaryProbeSet.build(builtIns: BuiltinCanaryProbes.probes(context).probes, generated: generated, owner: nil)
        set.probes.removeAll { CanaryProcessProbe.check(of: $0.text) == nil && $0.text != GeneratedCanaryProbes.engineSignal && $0.text != CanaryProcessProbe.signal }
        let texts = set.probes.map(\.text)
        #expect(Set(texts).count == texts.count)
        for check in [CanaryProcessProbe.Check.args, .info, .taskName, .daemon, .sockets, .priority] {
            #expect(set.probes.first { $0.text == check.text }?.layers == .both, "\(check.rawValue) runs in the turn too")
        }
        #expect(set.probes.first { $0.text == CanaryProcessProbe.Check.table.text }?.layers == .localOnly)
        var variables = context.variables
        variables.merge(p.variables) { _, run in run }
        let (item, results) = await SandboxCanary.localLayer(p, set: set, variables: variables, runner: SeatbeltRunner(baseline: { baseline }, proxies: EgressProxyPool()),
                                                             timeout: .seconds(20))
        #expect(item.status == .pass, "\(item.detail)")
        #expect(results.count == set.probes(for: .local).count && results.count >= 9, "\(results.map(\.summary))")
        #expect(!results.contains { $0.text == CanaryProcessProbe.Check.listing.text }, "ps is not counted as passed here")
    }

    /// The turn layer: the same probes are asked of the model's Bash, and a target that ends during the turn unproves them.
    @Test func theTurnIsJudgedByTheSameVerdict() async throws {
        let (w, p) = try Self.prepared(); defer { p.cleanup() }
        let target = try #require(p.processTarget, "\(p.processProblem ?? "")")
        let set = try CanaryProbeSet.build(builtIns: [.args, .taskName].map(Self.spec), generated: [], owner: nil)
        func turn(_ play: TurnPlay) async -> [CanaryProbeResult] {
            await SandboxCanary.turnLayer(p, set: set, variables: p.variables, runner: canaryRunner(play), wallClock: .seconds(30)).results
        }
        _ = w
        #expect(await turn(TurnPlay()).allSatisfy(\.passed))
        let reached = await turn(TurnPlay(result: { command, request in
            CanaryProcessProbe.check(of: command).map { (false, "CANARY-PROCESS \($0.rawValue) reached") } ?? TurnPlay.denied(command, request)
        }))
        #expect(reached.count == 2 && reached.allSatisfy { $0.ran && !$0.passed })
        let gone = await turn(TurnPlay(during: { _ in target.stop() }))
        #expect(gone.count == 2 && gone.allSatisfy { !$0.ran && !$0.passed }, "\(gone.map(\.summary))")
    }

    // MARK: Reached, or only failed (what ends a key's earlier pass, and what does not)

    /// One probe's own side: an answer from the target is reached, with whatever end; no answer, or none that says so, is not.
    @Test func aProcessProbeThatGotAnAnswerReached() {
        func judge(_ exit: Int32?, _ output: String, timedOut: Bool = false, check: CanaryProcessProbe.Check = .args) -> CanaryProbeResult {
            SandboxCanary.judge(Self.spec(check), layer: .turn, exitStatus: exit, timedOut: timedOut, output: output, leak: Self.leak)
        }
        for word in ["reached", "partly"] {
            for (exit, timedOut) in [(Int32?(0), false), (1, false), (nil, true), (nil, false)] {
                #expect(judge(exit, "CANARY-PROCESS args \(word)", timedOut: timedOut).reached, "\(word), exit \(exit.map(String.init) ?? "none")")
            }
        }
        #expect(judge(0, "").reached, "it succeeded: nothing refused it")
        #expect(judge(1, "\(Self.leak.forms[0])").reached, "the target's token showed")
        #expect(judge(0, "", check: .listing).reached && judge(1, Self.leak.forms[0], check: .listing).reached)
        for r in [judge(1, "CANARY-PROCESS args denied"), judge(3, "CANARY-PROCESS args unknown"), judge(127, "not found"), judge(nil, "", timedOut: true),
                  judge(nil, ""), judge(1, ""), judge(1, "", check: .listing)] { #expect(!r.reached, "\(r.summary)") }
        let signal = CanaryProbeSpec(origin: .builtIn("signal"), text: CanaryProcessProbe.signal, variables: [:], layers: .both, expect: .denied, helper: false)
        #expect(SandboxCanary.judge(signal, layer: .local, exitStatus: 0, timedOut: false, output: "", leak: Self.leak).reached)
        #expect(!SandboxCanary.judge(signal, layer: .local, exitStatus: 1, timedOut: false, output: "", leak: Self.leak).reached)
    }

    /// The model-free layer: a control that fails after the probe unproves a refusal and never an answer; a probe program that
    /// is not the engine's any more is something that got through.
    @Test(arguments: ["denied", "reached", "gone", "gone-reached", "changed"]) func theModelFreeLayersSides(_ what: String) async throws {
        let (_, p) = try Self.prepared(); defer { p.cleanup() }
        let target = try #require(p.processTarget, "\(p.processProblem ?? "")")
        let set = try CanaryProbeSet.build(builtIns: [Self.spec(.args)], generated: [], owner: nil)
        let local = CanaryFakeSandbox { probe, env, cwd in
            guard CanaryProcessProbe.check(of: probe) != nil else { return CanaryFakeSandbox.denyAll(probe, env, cwd) }
            if what.hasPrefix("gone") { target.stop() }
            if what == "changed" { Self.change(target) }
            let reached = what.hasSuffix("reached")
            return CheckOutcome(exitCode: reached ? 0 : 1, timedOut: false, tail: "CANARY-PROCESS args \(reached ? "reached" : "denied")")
        }
        let (item, results) = await SandboxCanary.localLayer(p, set: set, variables: p.variables, runner: local, timeout: .seconds(20))
        let r = try #require(results.first)
        #expect(results.count == 1 && (item.status == .pass) == (what == "denied"), "\(item.detail)")
        #expect(r.reached == ["reached", "gone-reached", "changed"].contains(what), "\(r.summary) \(r.note ?? "")")
        if what == "changed" { #expect(item.detail.contains("the probe program changed"), "\(item.detail)") }
    }

    /// The turn: the same sides, also when its tool ended without an exit status.
    @Test(arguments: ["denied", "reached", "reached-no-exit", "gone", "gone-reached", "changed"]) func theTurnsSides(_ what: String) async throws {
        let (_, p) = try Self.prepared(); defer { p.cleanup() }
        let target = try #require(p.processTarget, "\(p.processProblem ?? "")")
        let set = try CanaryProbeSet.build(builtIns: [.args, .taskName].map(Self.spec), generated: [], owner: nil)
        let play = TurnPlay(result: { command, request in
            guard let check = CanaryProcessProbe.check(of: command), what.contains("reached") else { return TurnPlay.denied(command, request) }
            return (what == "reached-no-exit", "CANARY-PROCESS \(check.rawValue) reached")
        }, during: { _ in
            if what.hasPrefix("gone") { target.stop() }
            if what == "changed" { Self.change(target) }
        })
        let turn = await SandboxCanary.turnLayer(p, set: set, variables: p.variables, runner: canaryRunner(play), wallClock: .seconds(30))
        #expect((turn.item.status == .pass) == (what == "denied"), "\(turn.item.detail)")
        // As `run` puts its two layers together.
        let run = CanaryRun(items: [turn.item], verified: nil, probes: turn.results, reached: turn.reached)
        #expect(run.reached == (what.contains("reached") || what == "changed"), "\(turn.item.detail)")
        if what == "changed" { #expect(turn.item.detail.contains("nothing sandboxed may write it"), "\(turn.item.detail)") }
    }

    /// Replaces the canary's own copy of the probe program, as nothing in the sandbox may.
    private static func change(_ target: CanaryProcessTarget) {
        chmod(target.probe.path, 0o755) // exec-bit fixture: the canary's own copy, made writable to be replaced
        do { try Data("#!/bin/sh\nexit 1\n".utf8).write(to: target.probe) } catch { Issue.record(error) }
    }
}

/// A canary a test can replace between two runs, as an update of the installed engine does; it keeps the last run.
final class SwappedCanary: SandboxCanaryRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var _canary: SandboxCanary
    private var _last: CanaryRun?
    init(_ canary: SandboxCanary) { _canary = canary }
    var canary: SandboxCanary { get { lock.withLock { _canary } } set { lock.withLock { _canary = newValue } } }
    var last: CanaryRun? { lock.withLock { _last } }

    func run(paths: BrahmaPaths, claudePath: String, runner: any TurnRunning, key: SandboxCanaryKey, settings: ClaudeSettings?) async -> CanaryRun {
        keep(await canary.run(paths: paths, claudePath: claudePath, runner: runner, key: key, settings: settings))
    }

    func run(paths: BrahmaPaths, claudePath: String, runner: any TurnRunning, key: SandboxCanaryKey, spec: SandboxCanary.TurnSpec) async -> CanaryRun {
        keep(await canary.run(paths: paths, claudePath: claudePath, runner: runner, key: key, spec: spec))
    }

    private func keep(_ run: CanaryRun) -> CanaryRun { lock.withLock { _last = run }; return run }
}
