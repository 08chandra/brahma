import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaSafety

/// `EngineUserHome` under the real sandbox: what a check can read, and that nothing runs while the account's home is unknown.
@Suite(.scratch, .serialized, .processTier, .enabled(if: Toolchain.seatbeltAvailable, "no /usr/bin/sandbox-exec"))
struct EngineUserHomeProcessTests {
    /// With the default data home and the variable pointing elsewhere, a check is refused a file planted in the account's home
    /// (a stand-in folder) and one in its `.ssh`. Two controls: with the home the variable would name the same check reads the
    /// first; with another data home it does too, but the `.ssh` stays protected.
    @Test func aCheckCannotReadTheAccountsHome() async throws {
        let h = try EngineUserHomeTests.Homes()
        let token = "PLANTED-" + UUID().uuidString, secret = "SECRET-" + UUID().uuidString
        let planted = h.account.resolvedForSandbox.appending(path: "planted.txt")
        let key = h.account.resolvedForSandbox.appending(path: ".ssh/planted")
        try FileManager.default.createDirectory(at: key.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(token.utf8).write(to: planted)
        try Data(secret.utf8).write(to: key)

        func output(_ baseline: @escaping @Sendable (Store) -> SandboxBaseline) async throws -> String {
            let store = try Store.inMemory()
            // The stand-ins lie in the per-user temp folder, which every profile hides whole: that rule is taken out, so what
            // refuses the file is the home's.
            let given: @Sendable () -> SandboxBaseline = { var b = baseline(store); b.darwinUserDir = nil; b.darwinUserTemp = nil; b.darwinUserCache = nil; return b }
            let checks = SandboxedCheckRunner(sandbox: SeatbeltRunner(baseline: given, proxies: EgressProxyPool()),
                                              route: Orchestrator.checkRoute(store: store, baseline: given))
            let s = try SandboxedCheckTests.S(store: store, checks: checks)
            let item = try s.submitted(command: "echo BEGIN; cat '\(planted.path)' '\(key.path)'; echo END")
            try await s.cycle()
            let tail = try s.latest(item).outputTail ?? ""
            #expect(tail.contains("BEGIN") && tail.contains("END"), "the check did not run: \(tail)")
            return tail
        }
        let decided = h.decided
        let standard = h.paths(h.dataHome), other = h.paths(h.root.appending(path: "data"))
        let refused = try await output { Orchestrator.checkBaseline(store: $0, paths: standard, home: decided) }
        #expect(!refused.contains(token) && !refused.contains(secret), "\(refused)")
        let control = try await output {
            var b = Orchestrator.checkBaseline(store: $0, paths: standard, home: decided)
            b.userHome = decided.named
            return b
        }
        #expect(control.contains(token), "the control reads it, so the home's rule is what refused it: \(control)")
        let elsewhere = try await output { Orchestrator.checkBaseline(store: $0, paths: other, home: decided) }
        #expect(elsewhere.contains(token) && !elsewhere.contains(secret), "\(elsewhere)")
    }

    /// The canary's model-free layer tries what the turn's settings deny of the other home, and the profile it runs under refuses
    /// it: the whole home and its protected places.
    @Test(arguments: [true, false]) func theModelFreeLayerRefusesTheOtherHome(standard: Bool) async throws {
        let h = try EngineUserHomeTests.Homes()
        let paths = h.paths(standard ? h.dataHome : h.root.appending(path: "data"))
        try FileManager.default.createDirectory(at: h.account.appending(path: ".ssh"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: h.named.appending(path: ".ssh"), withIntermediateDirectories: true)
        var env = SandboxEnvironment.engine(paths: paths, home: h.decided)
        env.darwinUserTemp = nil
        let other = try #require(env.otherHome)
        let p = try SandboxCanary.prepare(paths: paths, environment: env, hookExecutable: "/usr/local/bin/brahma")
        defer { p.cleanup() }
        let places = SandboxCanary.LocalPlaces(paths: paths, workspace: URL(fileURLWithPath: p.request.company.workspacePath),
                                               otherWorkspaces: [p.otherCompany], userHome: env.userHome, otherHome: other)
        let decided = h.decided
        // The per-user temp folder's own rule is taken out (the stand-ins lie in it), so what refuses is the homes'.
        let baseline: @Sendable () -> SandboxBaseline = {
            var b = decided.baseline(paths: paths); b.darwinUserDir = nil; b.darwinUserTemp = nil; b.darwinUserCache = nil; return b
        }
        // A second home leaves the profile's shape, so the key, as it is: the gate computes it without knowing of one.
        var alone = places
        alone.otherHome = nil
        #expect(try SandboxCanary.localAtoms(p, places: places, baseline: SandboxCanary.localBaseline(base: baseline(), places: places)).shape
            == SandboxCanary.localAtoms(p, places: alone, baseline: SandboxCanary.localBaseline(base: baseline(), places: alone)).shape)
        let context = try SandboxCanary.context(p, claudePath: "/usr/bin/true", paths: paths, environment: env)
        let generated = GeneratedCanaryProbes.derive(seatbelt: [], settings: p.settings, context: context, planted: p)
            .filter { probe in [other.path, other.appending(path: ".ssh").path].contains { probe.0.operation == "denyRead" && probe.0.filter == $0 } }
        let specs = generated.compactMap(\.1)
        #expect(specs.count == 2, "\(generated)")
        let set = try CanaryProbeSet.build(builtIns: [], generated: generated, owner: nil)
        var variables = set.variables
        variables.merge(p.variables) { _, run in run }
        let a = await SandboxCanary.localLayer(p, set: set, variables: variables, runner: SandboxCanary.platformLocalRunner(baseline: baseline, places: places),
                                               timeout: .seconds(20), engineSocketControl: { _ in nil })
        #expect(a.item.status == .pass, "\(a.item.detail)")
        for r in a.results { #expect(r.ran && r.denied && r.passed, "\(r.summary): \(r.output)") }
        #expect(a.results.count == 2)
    }

    /// While the account's home cannot be read nothing runs: checks, previews, releases and main smokes (the engine's own
    /// default runners), the helper and the canary's model-free layer. Each runs when it can be read.
    @Test func nothingRunsWhileTheAccountsHomeIsUnknown() async throws {
        let store = try Store.inMemory()
        let root = try tempDir().resolvedForSandbox
        let paths = BrahmaPaths(home: root.appending(path: "home"), workspaces: root.appending(path: "ws"))
        let dir = root.appending(path: "run")
        for d in [paths.home, paths.workspaces, dir] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        let known = EngineUserHome.live
        let unknown = EngineUserHome(account: nil, named: known.named)
        for (home, runs) in [(known, true), (unknown, false)] {
            let give: @Sendable () -> EngineUserHome = { home }
            func judge(_ what: String, _ outcome: CheckOutcome) {
                #expect((outcome.exitCode == 0) == runs, "\(what): \(outcome.tail)")
                if !runs { #expect(outcome.exitCode == nil && outcome.tail.contains("could not be read"), "\(what): \(outcome.tail)") }
            }
            let policy = ValidatedPolicy.fixture(writable: [dir])
            let runners: [(String, any SandboxedRunner)] = [
                ("release", Orchestrator.defaultReleaseDependencies(store: store, paths: paths, home: give).sandbox),
                ("main smoke", Orchestrator.defaultSmokeChecks(store: store, paths: paths, environment: [:], home: give).sandbox),
                ("preview", Orchestrator.defaultPreviewDependencies(store: store, paths: paths, helper: .unavailable("not used"), home: give).sandbox),
            ]
            for (what, runner) in runners {
                judge(what, await runner.run(command: "true", cwd: dir, environment: ["PATH": "/usr/bin:/bin"], timeout: .seconds(30),
                                             outputURL: root.appending(path: "out.log"), policy: policy))
                do {
                    let p = try runner.spawn(command: "true", cwd: dir, environment: ["PATH": "/usr/bin:/bin"], logURL: root.appending(path: "spawn.log"), policy: policy)
                    await p.terminate(grace: .seconds(1))
                    #expect(runs, "\(what) started a process")
                } catch { #expect(!runs && "\(error)".contains("could not be read"), "\(what): \(error)") }
            }
            // A submission's check, through the engine's route and runner.
            let checkStore = try Store.inMemory()
            let s = try SandboxedCheckTests.S(store: checkStore, checks: Orchestrator.defaultCheckRunner(store: checkStore, paths: paths, home: give))
            let item = try s.submitted(command: "echo RAN")
            try await s.cycle()
            let run = try s.latest(item)
            #expect((run.status == .passed) == runs, "check: \(run.status) \(run.outputTail ?? "")")
            #expect((run.outputTail ?? "").contains("RAN") == runs)
            // The canary's model-free layer.
            let places = SandboxCanary.LocalPlaces(paths: paths, workspace: root.appending(path: "company"), otherWorkspaces: [], userHome: known.named)
            let local = SandboxCanary.platformLocalRunner(baseline: { Orchestrator.checkBaseline(store: store, paths: paths, home: home) }, places: places)
            judge("model-free layer", await local.run(command: "true", cwd: dir, environment: ["PATH": "/usr/bin:/bin"], timeout: .seconds(30),
                                                       outputURL: root.appending(path: "local.log"), policy: policy))
        }
    }

    /// The helper likewise (under the owner's real home, as `HelperLiveTests`: its place must be one a helper may have).
    @Test(.enabled(if: LiveHelperPlace.outsideClaudeTemp, LiveHelperPlace.skip))
    func theHelperDoesNotRunWhileTheAccountsHomeIsUnknown() async throws {
        let dataHome = try Scratch.homeDir().resolvedForSandbox.appending(path: "home")
        try FileManager.default.createDirectory(at: dataHome, withIntermediateDirectories: true)
        let paths = BrahmaPaths(home: dataHome, workspaces: try tempDir())
        let store = try Store.inMemory()
        let known = EngineUserHome.live
        for (home, runs) in [(known, true), (EngineUserHome(account: nil, named: known.named), false)] {
            let client = HelperClient.live(binary: HelperBinary.verify(HelperLiveTests.helperURL(), forbiddenRoots: [dataHome]), tools: nil, home: dataHome,
                                           baseline: { Orchestrator.checkBaseline(store: store, paths: paths, home: home) }, groups: nil,
                                           gate: { _ in .allow((), because: "test") })
            do {
                let reply: HelperReply<SelftestResult> = try await client.run(.selftest, args: SelftestArgs(probes: [.read("out")]), principals: HelperLiveTests.engineSet,
                                                                               places: HelperTargets(), network: .none)
                reply.finish()
                #expect(runs, "the helper ran")
            } catch { #expect(!runs && "\(error)".contains("could not be read"), "\(error)") }
        }
    }
}
